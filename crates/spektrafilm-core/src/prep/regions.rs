//! Qlick Lab: Highlights and Shadows, read by regions of the scene.
//!
//! Each control is a curve in stops about mid grey: Highlights acts above it,
//! Shadows below, and mid grey never moves. A pixel is not moved by its own
//! brightness but by its region's, so within a region every pixel gets the
//! same gain and the texture keeps its contrast (Durand and Dorsey 2002, as
//! darktable's tone equaliser does). The regions come from a bilateral grid
//! (Chen, Paris and Durand 2007): the frame's brightness gathered into 64
//! cells along its long side and quarter-stop steps, so a pixel only shares a
//! region with pixels near it both on the frame and in brightness, and no gain
//! leaks across an edge as a halo.
//!
//! Brightness is read with darktable's RGB power norm in Rec. 709 primaries,
//! which tracks a deep blue sky as bright as the clouds in it where luminance
//! would read it a stop darker.
//!
//! The method follows Negs 0.22's Highlights (GPL-3.0, Noah Haasis): a node
//! between two regions, holding few pixels of its own, takes the curve at its
//! own brightness instead of its neighbour's, and the curve at each place is
//! then made to rise (isotonic regression), so at any place a brighter pixel
//! always prints brighter. The lab adds the same reading below mid grey for
//! Shadows, so both controls behave alike.
//!
//! Zero on both is an exact bypass.

use rayon::prelude::*;

/// The scene's mid grey.
const MID_GREY: f64 = 0.18;
/// The darkest reading, in stops under mid grey: below any sensor's noise.
const FLOOR: f32 = -12.0;
/// The brightest reading the grid holds, in stops over mid grey.
const CEILING: f32 = 24.0;
/// How much of the slope over mid grey Highlights −100 takes away. What is
/// left keeps some contrast in the brightest regions for the film's shoulder.
const COMPRESSION: f64 = 0.85;
/// The most Highlights +100 lifts a bright region, in stops.
const HIGHLIGHT_LIFT: f64 = 1.5;
/// The most Shadows ±100 moves a deep region, in stops.
const SHADOW_STOPS: f64 = 2.0;
/// The stops from mid grey over which each curve comes in.
const HIGHLIGHT_SOFTNESS: f64 = 1.0;
const SHADOW_SOFTNESS: f64 = 1.5;

/// Grid cells along the frame's long side: the same for a preview and an export.
const CELLS: f64 = 64.0;
/// The grid's step in brightness, in stops.
const STEP: f32 = 0.25;
const BINS: usize = ((CEILING - FLOOR) / STEP) as usize + 2;
/// Passes of the blur along brightness that gives a node its region.
const REGION_PASSES: usize = 5;
/// A node's own pixels over its region's, from which it counts as part of the
/// region rather than as an edge between two.
const OWN: (f64, f64) = (0.6, 1.2);
/// A node's weight with no pixels, in cells of pixels: it reads as its own brightness.
const PRIOR: f64 = 0.01;
/// How firmly such a node holds when its place's curve is made to rise.
const HOLD: f64 = 0.001;
/// The least slope each place's curve keeps, as a share of the curve's least.
const RISE: f64 = 0.5;

/// What moves a region by its brightness, both in stops (or in whatever unit the
/// readings are).
pub(crate) trait Moves: Sync {
    /// The change of a region `g` from the middle; it must leave the output rising.
    fn stops(&self, g: f64) -> f64;
    /// The least slope of `g + stops(g)` anywhere.
    fn least_slope(&self) -> f64;
}

/// The two curves, for one setting of the sliders.
#[derive(Debug, Clone, Copy, PartialEq)]
pub(super) struct Curve {
    /// Above mid grey: the share of slope taken away (< 0 lifts instead, as stops).
    compress: f64,
    lift: f64,
    /// Below mid grey: stops at the deepest shadows, + lifts.
    shadows: f64,
}

impl Curve {
    /// `None` when neither control moves anything.
    pub(super) fn new(highlights: f32, shadows: f32) -> Option<Self> {
        if highlights == 0.0 && shadows == 0.0 {
            return None;
        }
        let h = (highlights as f64 / 100.0).clamp(-1.0, 1.0);
        Some(Self {
            compress: if h < 0.0 { -h * COMPRESSION } else { 0.0 },
            lift: if h > 0.0 { h * HIGHLIGHT_LIFT } else { 0.0 },
            shadows: (shadows as f64 / 100.0).clamp(-1.0, 1.0) * SHADOW_STOPS,
        })
    }

}

impl Moves for Curve {
    /// The stops added to a region `g` stops from mid grey. Both curves start
    /// at mid grey with no change and no corner.
    fn stops(&self, g: f64) -> f64 {
        if g > 0.0 {
            let t = g / HIGHLIGHT_SOFTNESS;
            // A soft knee: the slope falls from 1 to 1 − compress.
            let shoulder = -self.compress * (g + HIGHLIGHT_SOFTNESS * (-t).exp_m1());
            // A bounded lift: never more than `lift`, the slope back to 1 for speculars.
            let lift = self.lift * (1.0 - (1.0 + t) * (-t).exp());
            shoulder + lift
        } else if g < 0.0 {
            let t = -g / SHADOW_SOFTNESS;
            self.shadows * (1.0 - (1.0 + t) * (-t).exp())
        } else {
            0.0
        }
    }

    fn least_slope(&self) -> f64 {
        // Lifted shadows flatten the curve most one softness under grey.
        let shadows = if self.shadows > 0.0 { 1.0 - self.shadows / (std::f64::consts::E * SHADOW_SOFTNESS) } else { 1.0 };
        (1.0 - self.compress).min(shadows)
    }
}

/// A pixel's reading: log₂ of its RGB power norm `(R³ + G³ + B³) / (R² + G² + B²)`
/// over mid grey, in stops, floored. `rgb` is linear Rec. 709. Negative
/// channels count as 0, so a gain `k` on all three adds exactly `log₂ k`.
pub(super) fn reading(rgb: [f32; 3]) -> f32 {
    let [r, g, b] = rgb.map(|v| (v as f64).max(0.0));
    if !(r.is_finite() && g.is_finite() && b.is_finite()) {
        return f32::NAN;
    }
    let m = r.max(g).max(b);
    if m <= 0.0 {
        return FLOOR;
    }
    let (r, g, b) = (r / m, g / m, b / m);
    let norm = m * (r * r * r + g * g * g + b * b * b) / (r * r + g * g + b * b);
    ((norm / MID_GREY).log2() as f32).max(FLOOR)
}

/// The change in stops at every place and brightness of one frame.
pub(crate) struct Guide {
    gw: usize,
    gh: usize,
    per_pixel: f64,
    stops: Vec<f32>,
}

fn grid(w: usize, h: usize) -> (usize, usize, f64) {
    let per_pixel = CELLS / w.max(h) as f64;
    let cells = |n: usize| ((n as f64 * per_pixel).ceil() as usize).max(1);
    (cells(w), cells(h), per_pixel)
}

fn cell(i: usize, per_pixel: f64, cells: usize) -> usize {
    (((i as f64 + 0.5) * per_pixel) as usize).min(cells - 1)
}

fn bin(reading: f32) -> f32 {
    (reading.clamp(FLOOR, CEILING) - FLOOR) / STEP
}

fn node_reading(k: usize) -> f64 {
    FLOOR as f64 + k as f64 * STEP as f64
}

fn smoothstep((a, b): (f64, f64), x: f64) -> f64 {
    let t = ((x - a) / (b - a)).clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// One pass of a binomial [1 4 6 4 1]/16 along an axis of `len` nodes, `stride`
/// apart; nothing is counted past the ends.
fn blur(src: &[[f64; 2]], stride: usize, len: usize) -> Vec<[f64; 2]> {
    const TAPS: [f64; 5] = [1.0 / 16.0, 4.0 / 16.0, 6.0 / 16.0, 4.0 / 16.0, 1.0 / 16.0];
    let mut out = vec![[0.0; 2]; src.len()];
    out.par_iter_mut().enumerate().for_each(|(i, o)| {
        let at = (i / stride) % len;
        for (k, tap) in TAPS.iter().enumerate() {
            let p = at as isize + k as isize - 2;
            if (0..len as isize).contains(&p) {
                let j = (i as isize + (p - at as isize) * stride as isize) as usize;
                o[0] += tap * src[j][0];
                o[1] += tap * src[j][1];
            }
        }
    });
    out
}

/// The nearest non-decreasing sequence by weighted least squares (pool
/// adjacent violators), in place on `(value, weight)`.
fn make_rise(values: &mut [(f64, f64)]) {
    let mut pools: Vec<(f64, f64, usize)> = Vec::with_capacity(values.len());
    for &(v, w) in values.iter() {
        pools.push((v, w, 1));
        while pools.len() > 1 && pools[pools.len() - 2].0 > pools[pools.len() - 1].0 {
            let (v1, w1, n1) = pools.pop().unwrap();
            let (v0, w0, n0) = pools.pop().unwrap();
            pools.push(((v0 * w0 + v1 * w1) / (w0 + w1), w0 + w1, n0 + n1));
        }
    }
    let mut i = 0;
    for (v, _, n) in pools {
        values[i..i + n].iter_mut().for_each(|x| x.0 = v);
        i += n;
    }
}

impl Guide {
    /// The guide of a `w × h` frame from its readings, row by row.
    pub(crate) fn new(readings: &[f32], w: usize, h: usize, curve: impl Moves) -> Result<Self, String> {
        if w == 0 || h == 0 || readings.len() != w * h {
            return Err("Invalid Highlights and Shadows frame".into());
        }
        if readings.iter().any(|r| !r.is_finite()) {
            return Err("Non-finite Highlights and Shadows input".into());
        }
        let (gw, gh, per_pixel) = grid(w, h);
        // Splat: each pixel adds its reading and a weight of one to its cell,
        // shared between the two brightness steps either side of it.
        let mut sums = vec![[0.0f64; 2]; gw * gh * BINS];
        sums.par_chunks_mut(gw * BINS).enumerate().for_each(|(gy, row)| {
            for y in (0..h).filter(|&y| cell(y, per_pixel, gh) == gy) {
                for (x, &r) in readings[y * w..(y + 1) * w].iter().enumerate() {
                    let r = r.clamp(FLOOR, CEILING);
                    let at = bin(r);
                    let lo = at as usize;
                    let t = (at - lo as f32) as f64;
                    let i = cell(x, per_pixel, gw) * BINS + lo;
                    row[i][0] += (1.0 - t) * r as f64;
                    row[i][1] += 1.0 - t;
                    row[i + 1][0] += t * r as f64;
                    row[i + 1][1] += t;
                }
            }
        });
        // Blur on the frame (a node's place), then along brightness (its region).
        let mut own = sums;
        for (stride, len) in [(BINS, gw), (BINS * gw, gh)] {
            own = blur(&own, stride, len);
        }
        let mut region = own.clone();
        for _ in 0..REGION_PASSES {
            region = blur(&region, 1, BINS);
        }
        let per_cell = per_pixel * per_pixel;
        let keep = curve.least_slope() * RISE;
        let mut stops = vec![0.0f32; own.len()];
        stops
            .par_chunks_mut(BINS)
            .zip(own.par_chunks(BINS).zip(region.par_chunks(BINS)))
            .for_each(|(stops, (own, region))| {
                let mut line: Vec<(f64, f64)> = own
                    .iter()
                    .zip(region)
                    .enumerate()
                    .map(|(k, (&[os, ow], &[rs, rw]))| {
                        let r = node_reading(k);
                        let (ow, rw) = (ow * per_cell, rw * per_cell);
                        let at_own = curve.stops((os * per_cell + PRIOR * r) / (ow + PRIOR));
                        let at_region = curve.stops((rs * per_cell + PRIOR * r) / (rw + PRIOR));
                        let share = if rw > 0.0 { smoothstep(OWN, ow / rw) } else { 0.0 };
                        // The output reading less the slope it must keep: it must not fall.
                        (r + at_own + (at_region - at_own) * share - keep * r, ow + HOLD)
                    })
                    .collect();
                make_rise(&mut line);
                for (k, (s, &(z, _))) in stops.iter_mut().zip(&line).enumerate() {
                    let r = node_reading(k);
                    *s = (z + keep * r - r) as f32;
                }
            });
        Ok(Self { gw, gh, per_pixel, stops })
    }

    /// The stops to add at pixel (`x`, `y`) whose own reading is `own`.
    pub(crate) fn at(&self, x: usize, y: usize, own: f32) -> f32 {
        let axis = |i: usize, cells: usize| {
            let c = ((i as f64 + 0.5) * self.per_pixel - 0.5).clamp(0.0, (cells - 1) as f64);
            let lo = c as usize;
            (lo, (lo + 1).min(cells - 1), (c - lo as f64) as f32)
        };
        let (x0, x1, tx) = axis(x, self.gw);
        let (y0, y1, ty) = axis(y, self.gh);
        let at = bin(own).min((BINS - 1) as f32);
        let r0 = at as usize;
        let (r1, tr) = ((r0 + 1).min(BINS - 1), at - r0 as f32);
        let mut stops = 0.0;
        for (yi, wy) in [(y0, 1.0 - ty), (y1, ty)] {
            for (xi, wx) in [(x0, 1.0 - tx), (x1, tx)] {
                let node = (yi * self.gw + xi) * BINS;
                stops += wy * wx * ((1.0 - tr) * self.stops[node + r0] + tr * self.stops[node + r1]);
            }
        }
        stops
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn out(c: &Curve, g: f64) -> f64 {
        g + c.stops(g)
    }

    #[test]
    fn both_curves_rise_smoothly_and_leave_mid_grey() {
        for (h, s) in [(-100., 0.), (100., 0.), (0., 100.), (0., -100.), (-100., 100.), (-40., -60.)] {
            let c = Curve::new(h, s).unwrap();
            assert_eq!(c.stops(0.0), 0.0);
            let step = 1.0 / 256.0;
            let mut last = None;
            let mut g = -12.0;
            while g < 24.0 {
                let slope = (out(&c, g + step) - out(&c, g)) / step;
                assert!(slope >= c.least_slope() - 1e-6, "{h} {s}: slope {slope} at {g}");
                if let Some(last) = last {
                    assert!((slope - last as f64).abs() < 0.02, "{h} {s}: corner at {g}");
                }
                last = Some(slope);
                g += step;
            }
        }
        assert!(Curve::new(0., 0.).is_none());
    }

    #[test]
    fn a_hard_edge_keeps_each_side_its_own_change() {
        let (w, h) = (2048, 256);
        let readings: Vec<f32> = (0..w * h).map(|i| if i % w < w / 2 { -3.0 } else { 4.0 }).collect();
        let c = Curve::new(-100., 0.).unwrap();
        let guide = Guide::new(&readings, w, h, c).unwrap();
        assert!(guide.at(w / 2 - 1, h / 2, -3.0).abs() < 0.01);
        assert!((guide.at(w / 2, h / 2, 4.0) as f64 - c.stops(4.0)).abs() < 0.01);
        let c = Curve::new(0., 100.).unwrap();
        let guide = Guide::new(&readings, w, h, c).unwrap();
        assert!(guide.at(w / 2, h / 2, 4.0).abs() < 0.01);
        assert!((guide.at(w / 2 - 1, h / 2, -3.0) as f64 - c.stops(-3.0)).abs() < 0.01);
    }

    #[test]
    fn at_any_place_a_brighter_pixel_stays_brighter() {
        let (w, h) = (1500, 100);
        let mut seed = 0x9e37_79b9_7f4a_7c15u64;
        let readings: Vec<f32> = (0..w * h)
            .map(|i| {
                seed ^= seed << 13;
                seed ^= seed >> 7;
                seed ^= seed << 17;
                let noise = (seed >> 11) as f32 / (1u64 << 53) as f32 - 0.5;
                if (i % w / 7) % 5 == 0 { -4.0 + noise } else { 3.0 + 3.0 * noise }
            })
            .collect();
        for (hl, sh) in [(-100., 0.), (100., 0.), (0., 100.), (-100., 100.)] {
            let c = Curve::new(hl, sh).unwrap();
            let floor = RISE * c.least_slope();
            let guide = Guide::new(&readings, w, h, c).unwrap();
            for (x, y) in [(0, 0), (377, 50), (750, 13), (1499, 99)] {
                let o = |r: f32| r as f64 + guide.at(x, y, r) as f64;
                for i in 0..1700 {
                    let r = -12.0 + i as f32 * 0.02;
                    assert!((o(r + 0.02) - o(r)) / 0.02 >= floor - 1e-3, "{hl} {sh} at ({x},{y}) {r}");
                }
            }
        }
    }

    #[test]
    fn a_blue_sky_reads_as_bright_as_its_clouds() {
        let cloud = reading([1.2, 1.2, 1.2]);
        let sky = reading([0.18, 0.45, 1.35]);
        assert!((sky - cloud).abs() < 0.25, "cloud {cloud} sky {sky}");
        let k = reading([0.36, 0.9, 2.7]) - sky;
        assert!((k - 1.0).abs() < 1e-5);
        assert_eq!(reading([0.0, -0.2, 0.0]), FLOOR);
    }
}
