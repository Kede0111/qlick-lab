//! Qlick Lab: spotting, before the film.
//!
//! A darkroom printer spots the print with a fine brush and dye. The lab
//! does it earlier: on the scene's light, before the film is exposed, so the
//! film's grain, halation and diffusion are drawn over the repair as over
//! the rest of the photograph, and the repair disappears into them.
//!
//! A spot is a round place to mend: its pixels are taken from a nearby
//! place of the same size (its source), brought to the light around the
//! spot by a gentle plane fitted on the ring around both, and blended in
//! with a soft edge. A line (a hair, a scratch) is spots along a segment.
//! Without a source, the place whose surroundings best match the spot's is
//! looked for nearby.
//!
//! [`find_dust`] looks for sensor dust on a digital photograph: small soft
//! patches darker than what is round them, where what is round them is smooth.
//!
//! Positions are fractions of the frame's width and height from its top
//! left, before the crop and the turns; radii fractions of its long side.

use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use spektrafilm_math::image::ImageBuf;
use spektrafilm_math::precision::{from_f64, Scalar};

/// The largest spot, as a fraction of the long side.
pub const MAX_RADIUS: f64 = 0.1;

/// One place to mend.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Spot {
    /// The centre, as fractions of the frame's width and height.
    pub x: f64,
    pub y: f64,
    /// Fractions of the frame's long side.
    pub radius: f64,
    /// Where the repair is taken from: the centre of a place of the same
    /// size. `None`: looked for nearby.
    pub source: Option<[f64; 2]>,
    /// A line from the centre to here, mended along its length.
    pub end: Option<[f64; 2]>,
    /// Found by Find Dust rather than placed by hand.
    pub found: bool,
}

impl Default for Spot {
    fn default() -> Self {
        Self { x: 0.5, y: 0.5, radius: 0.01, source: None, end: None, found: false }
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct SpottingParams {
    pub spots: Vec<Spot>,
    /// The healing brush's strokes, healed before the spots.
    pub heals: Vec<crate::heal::Heal>,
}

impl SpottingParams {
    pub fn is_identity(&self) -> bool {
        !self.spots.iter().any(Spot::valid) && !self.heals.iter().any(crate::heal::Heal::valid)
    }
}

impl Spot {
    fn valid(&self) -> bool {
        let point = |p: [f64; 2]| p.iter().all(|v| v.is_finite());
        point([self.x, self.y])
            && self.radius.is_finite()
            && self.radius > 0.0
            && self.source.is_none_or(point)
            && self.end.is_none_or(point)
    }
}

/// Mends every spot of `params` in `image`, a linear RGB frame.
pub fn apply(image: &mut ImageBuf, params: &SpottingParams) {
    crate::heal::apply(image, &params.heals);
    let (w, h) = (image.width as f64, image.height as f64);
    if image.width < 8 || image.height < 8 {
        return;
    }
    let long = w.max(h);
    let mut luma: Option<Luma> = None;
    for spot in params.spots.iter().filter(|s| s.valid()) {
        let r = (spot.radius.min(MAX_RADIUS) * long).max(0.75);
        let start = [spot.x * w, spot.y * h];
        let offset = match spot.source {
            Some(source) => [source[0] * w - start[0], source[1] * h - start[1]],
            None => {
                let luma = luma.get_or_insert_with(|| Luma::of(image));
                let along = spot.end.map(|e| [e[0] * w, e[1] * h]);
                search_source(luma, start, along, r)
            }
        };
        match spot.end {
            Some(end) => {
                let end = [end[0] * w, end[1] * h];
                let length = ((end[0] - start[0]).powi(2) + (end[1] - start[1]).powi(2)).sqrt();
                let count = (length / (r * 0.5)).ceil().max(1.0) as usize;
                for i in 0..=count {
                    let t = i as f64 / count as f64;
                    let centre = [start[0] + (end[0] - start[0]) * t, start[1] + (end[1] - start[1]) * t];
                    mend(image, centre, offset, r);
                }
            }
            None => mend(image, start, offset, r),
        }
    }
}

/// The inner edge of the blend, and its outer one, in radii.
const CORE: f64 = 0.85;
const FEATHER: f64 = 1.35;
/// The ring the light is matched on, in radii.
const RING: (f64, f64) = (1.4, 2.0);

/// Takes the round place at `centre` from `centre + offset`, its light
/// matched to the ring round the place.
fn mend(image: &mut ImageBuf, centre: [f64; 2], offset: [f64; 2], r: f64) {
    let (w, h) = (image.width as i64, image.height as i64);
    let plane = fit_correction(image, centre, offset, r);
    let reach = (r * FEATHER).ceil() as i64 + 1;
    let (cx, cy) = (centre[0] - 0.5, centre[1] - 0.5);
    let x0 = ((cx - reach as f64).floor() as i64).max(0);
    let x1 = ((cx + reach as f64).ceil() as i64).min(w - 1);
    let y0 = ((cy - reach as f64).floor() as i64).max(0);
    let y1 = ((cy + reach as f64).ceil() as i64).min(h - 1);
    if x0 > x1 || y0 > y1 {
        return;
    }
    // Read first, written after: the source may overlap the place mended.
    let source = &*image;
    let width = image.width as usize;
    let rows: Vec<(usize, Vec<Scalar>)> = (y0..=y1)
        .into_par_iter()
        .map(|y| {
            let mut row = Vec::with_capacity(((x1 - x0 + 1) * 3) as usize);
            for x in x0..=x1 {
                let (dx, dy) = (x as f64 - cx, y as f64 - cy);
                let d = (dx * dx + dy * dy).sqrt() / r;
                let i = (y as usize * width + x as usize) * 3;
                if d >= FEATHER {
                    row.extend_from_slice(&source.data[i..i + 3]);
                    continue;
                }
                let weight = 1.0 - smoothstep((d - CORE) / (FEATHER - CORE));
                let taken = bilinear(&source, x as f64 + offset[0], y as f64 + offset[1]);
                for c in 0..3 {
                    let gain = (plane[c][0] + plane[c][1] * dx / r + plane[c][2] * dy / r).exp();
                    let original = source.data[i + c] as f64;
                    let mended = taken[c] * gain;
                    row.push(from_f64(original + (mended - original) * weight));
                }
            }
            (y as usize, row)
        })
        .collect();
    for (y, row) in rows {
        let i = (y * width + x0 as usize) * 3;
        for (dst, &v) in image.data[i..i + row.len()].iter_mut().zip(&row) {
            *dst = v;
        }
    }
}

/// Per channel, the plane `a + b·dx/r + c·dy/r` (natural log of a gain)
/// that brings the source's ring to the spot's, fitted by least squares.
fn fit_correction(image: &ImageBuf, centre: [f64; 2], offset: [f64; 2], r: f64) -> [[f64; 3]; 3] {
    let (cx, cy) = (centre[0] - 0.5, centre[1] - 0.5);
    let mut ata = [[0.0f64; 3]; 3];
    let mut atb = [[0.0f64; 3]; 3];
    let samples = ring_samples(r);
    for &(dx, dy) in &samples {
        let at = bilinear(image, cx + dx, cy + dy);
        let from = bilinear(image, cx + dx + offset[0], cy + dy + offset[1]);
        let basis = [1.0, dx / r, dy / r];
        for i in 0..3 {
            for j in 0..3 {
                ata[i][j] += basis[i] * basis[j];
            }
        }
        for c in 0..3 {
            let ratio = ((at[c].max(0.0) + 1e-6) / (from[c].max(0.0) + 1e-6)).ln().clamp(-1.5, 1.5);
            for i in 0..3 {
                atb[c][i] += basis[i] * ratio;
            }
        }
    }
    // A little pull towards a flat gain keeps a thin ring from tilting wildly.
    for (i, row) in ata.iter_mut().enumerate() {
        row[i] += if i == 0 { 1e-6 } else { samples.len() as f64 * 0.05 };
    }
    std::array::from_fn(|c| solve3(ata, atb[c]).unwrap_or([0.0; 3]))
}

fn ring_samples(r: f64) -> Vec<(f64, f64)> {
    let mut out = Vec::new();
    for (k, radius) in [RING.0, (RING.0 + RING.1) / 2.0, RING.1].into_iter().enumerate() {
        let count = 32;
        for i in 0..count {
            let a = (i as f64 + 0.5 * k as f64) / count as f64 * std::f64::consts::TAU;
            out.push((a.cos() * radius * r, a.sin() * radius * r));
        }
    }
    out
}

fn solve3(a: [[f64; 3]; 3], b: [f64; 3]) -> Option<[f64; 3]> {
    let det = |m: [[f64; 3]; 3]| {
        m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
            + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0])
    };
    let d = det(a);
    if d.abs() < 1e-12 {
        return None;
    }
    Some(std::array::from_fn(|k| {
        let mut m = a;
        for i in 0..3 {
            m[i][k] = b[i];
        }
        det(m) / d
    }))
}

fn smoothstep(t: f64) -> f64 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

/// `image` at (`x`, `y`) in pixel coordinates (centres at whole numbers),
/// the edges held.
fn bilinear(image: &ImageBuf, x: f64, y: f64) -> [f64; 3] {
    let (w, h) = (image.width as i64, image.height as i64);
    let x = x.clamp(0.0, (w - 1) as f64);
    let y = y.clamp(0.0, (h - 1) as f64);
    let (x0, y0) = (x.floor() as i64, y.floor() as i64);
    let (x1, y1) = ((x0 + 1).min(w - 1), (y0 + 1).min(h - 1));
    let (fx, fy) = (x - x0 as f64, y - y0 as f64);
    let px = |x: i64, y: i64, c: usize| image.data[((y * w + x) * 3) as usize + c] as f64;
    std::array::from_fn(|c| {
        let top = px(x0, y0, c) + (px(x1, y0, c) - px(x0, y0, c)) * fx;
        let bottom = px(x0, y1, c) + (px(x1, y1, c) - px(x0, y1, c)) * fx;
        top + (bottom - top) * fy
    })
}

/// The photograph's light, as the log of its luminance, for comparing places.
pub struct Luma {
    width: usize,
    height: usize,
    data: Vec<f32>,
}

impl Luma {
    pub fn of(image: &ImageBuf) -> Self {
        let data = image
            .data
            .par_chunks_exact(3)
            .map(|p| ((0.2126 * p[0] as f64 + 0.7152 * p[1] as f64 + 0.0722 * p[2] as f64).max(0.0) + 1e-4).ln() as f32)
            .collect();
        Self { width: image.width as usize, height: image.height as usize, data }
    }

    pub(crate) fn at(&self, x: f64, y: f64) -> f64 {
        let x = x.clamp(0.0, (self.width - 1) as f64);
        let y = y.clamp(0.0, (self.height - 1) as f64);
        let (x0, y0) = (x.floor() as usize, y.floor() as usize);
        let (x1, y1) = ((x0 + 1).min(self.width - 1), (y0 + 1).min(self.height - 1));
        let (fx, fy) = (x - x0 as f64, y - y0 as f64);
        let p = |x: usize, y: usize| self.data[y * self.width + x] as f64;
        let top = p(x0, y0) + (p(x1, y0) - p(x0, y0)) * fx;
        let bottom = p(x0, y1) + (p(x1, y1) - p(x0, y1)) * fx;
        top + (bottom - top) * fy
    }

    /// The box mean round (`x`, `y`) out to `half` pixels, read on a few points.
    fn mean(&self, x: f64, y: f64, half: f64) -> f64 {
        let mut sum = 0.0;
        for j in -1..=1 {
            for i in -1..=1 {
                sum += self.at(x + i as f64 * half * 0.66, y + j as f64 * half * 0.66);
            }
        }
        sum / 9.0
    }
}

/// The source for a spot of radius `r` at `centre` (pixels; a line runs on
/// to `along`): the offset to the nearby place whose surroundings and
/// inside look most like the spot's surroundings. Read on points spaced
/// with the radius, so a reduced frame chooses about as the full one.
pub fn search_source(luma: &Luma, centre: [f64; 2], along: Option<[f64; 2]>, r: f64) -> [f64; 2] {
    search_sources(luma, centre, along, r).first().copied().unwrap_or([r * 2.6, 0.0])
}

/// The good places to take a spot's light from, the best first, each in its
/// own direction: asking again for a spot gives the next.
pub fn search_sources(luma: &Luma, centre: [f64; 2], along: Option<[f64; 2]>, r: f64) -> Vec<[f64; 2]> {
    let (w, h) = (luma.width as f64, luma.height as f64);
    let (cx, cy) = (centre[0] - 0.5, centre[1] - 0.5);
    let blur = (r * 0.25).max(0.5);
    let ring: Vec<(f64, f64)> = (0..24)
        .flat_map(|i| {
            let a = i as f64 / 24.0 * std::f64::consts::TAU;
            [1.5, 2.1].map(|k| (a.cos() * k * r, a.sin() * k * r))
        })
        .collect();
    let inner: Vec<(f64, f64)> = (0..12)
        .map(|i| {
            let a = i as f64 / 12.0 * std::f64::consts::TAU;
            (a.cos() * 0.6 * r, a.sin() * 0.6 * r)
        })
        .chain(std::iter::once((0.0, 0.0)))
        .collect();
    let target: Vec<f64> = ring.iter().map(|&(dx, dy)| luma.mean(cx + dx, cy + dy, blur)).collect();
    let target_mean = target.iter().sum::<f64>() / target.len() as f64;
    // A line's source runs beside it, never along it.
    let across = along.map(|e| {
        let (dx, dy) = (e[0] - centre[0], e[1] - centre[1]);
        let n = (dx * dx + dy * dy).sqrt().max(1e-9);
        (dx / n, dy / n)
    });
    let mut candidates: Vec<([f64; 2], f64)> = Vec::new();
    for (k, distance) in [2.6, 3.4, 4.5, 6.0].into_iter().enumerate() {
        let count = 16;
        for i in 0..count {
            let a = (i as f64 + 0.5 * (k % 2) as f64) / count as f64 * std::f64::consts::TAU;
            let (ux, uy) = (a.cos(), a.sin());
            if let Some((lx, ly)) = across
                && (ux * lx + uy * ly).abs() > 0.5
            {
                continue;
            }
            let offset = [ux * distance * r, uy * distance * r];
            let (sx, sy) = (cx + offset[0], cy + offset[1]);
            let margin = r * 2.2;
            if sx < margin || sy < margin || sx > w - 1.0 - margin || sy > h - 1.0 - margin {
                continue;
            }
            let candidate: Vec<f64> = ring.iter().map(|&(dx, dy)| luma.mean(sx + dx, sy + dy, blur)).collect();
            let shift = target_mean - candidate.iter().sum::<f64>() / candidate.len() as f64;
            let ring_cost = target.iter().zip(&candidate).map(|(t, c)| (t - c - shift).powi(2)).sum::<f64>() / target.len() as f64;
            // The inside should be as calm as its own surroundings: no
            // second speck to copy over the first.
            let inside: Vec<f64> = inner.iter().map(|&(dx, dy)| luma.mean(sx + dx, sy + dy, blur)).collect();
            let candidate_mean = candidate.iter().sum::<f64>() / candidate.len() as f64;
            let inside_cost = inside.iter().map(|v| (v - candidate_mean).powi(2)).sum::<f64>() / inside.len() as f64;
            let cost = ring_cost + 0.6 * inside_cost + 0.02 * shift * shift + 0.0004 * distance;
            candidates.push((offset, cost));
        }
    }
    candidates.sort_by(|a, b| a.1.total_cmp(&b.1));
    // One per direction: the next choice is somewhere else, not a step beside the first.
    let mut chosen: Vec<[f64; 2]> = Vec::new();
    for (offset, _) in candidates {
        let a = offset[1].atan2(offset[0]);
        let apart = |o: &[f64; 2]| {
            let d = (o[1].atan2(o[0]) - a).rem_euclid(std::f64::consts::TAU);
            d.min(std::f64::consts::TAU - d) > 0.6
        };
        if chosen.iter().all(apart) {
            chosen.push(offset);
        }
        if chosen.len() >= 6 {
            break;
        }
    }
    chosen
}

/// Sensor dust found on a photograph, as spots with their sources.
/// `sensitivity` from 0 (only the plainest specks) to 100 (faint ones too).
pub fn find_dust(image: &ImageBuf, sensitivity: f64) -> Vec<Spot> {
    // Looked for on a frame about 2000 pixels long: dust is soft, and the
    // result must not hang on the size of the read.
    let long = image.width.max(image.height) as f64;
    let factor = (long / 2000.0).floor().max(1.0) as usize;
    let small = reduce(image, factor);
    let luma = Luma::of(&small);
    let (w, h) = (luma.width, luma.height);
    let small_long = w.max(h) as f64;
    let sensitivity = sensitivity.clamp(0.0, 100.0) / 100.0;
    // How much darker than its surroundings a speck must be, in units of
    // their own unevenness, and at least (a natural-log step: 0.03 is 3 %).
    let contrast = 6.0 - 3.5 * sensitivity;
    let floor = 0.06 - 0.04 * sensitivity;
    let texture_limit = 0.05 + 0.05 * sensitivity;
    let integral = Integral::of(&luma);
    let mut found: Vec<(f64, f64, f64, f64)> = Vec::new();
    for &core in &[2usize, 4, 7, 11] {
        let surround = core * 4;
        let mut depth = vec![0.0f32; w * h];
        let mut texture = vec![0.0f32; w * h];
        depth
            .par_chunks_mut(w)
            .zip(texture.par_chunks_mut(w))
            .enumerate()
            .for_each(|(y, (depth_row, texture_row))| {
                for x in 0..w {
                    let inner = integral.mean(x, y, core);
                    let (outer, deviation) = integral.ring(x, y, core * 2, surround);
                    depth_row[x] = (inner - outer) as f32;
                    texture_row[x] = deviation as f32;
                }
            });
        let margin = surround + 2;
        for y in margin..h.saturating_sub(margin) {
            for x in margin..w.saturating_sub(margin) {
                let d = depth[y * w + x] as f64;
                let t = texture[y * w + x] as f64;
                if d > -floor || t > texture_limit || -d < contrast * t.max(0.004) {
                    continue;
                }
                // Gravel, leaves and grass are full of small dark places: a place in a busy
                // stretch must stand out from the whole stretch, not only its own ring.
                let (_, wide) = integral.ring(x, y, surround, surround * 3);
                if wide > texture_limit * 1.5 || -d < contrast * 0.75 * wide {
                    continue;
                }
                // The darkest point of its neighbourhood only.
                let reach = core as i64 + 1;
                let mut lowest = true;
                'search: for j in -reach..=reach {
                    for i in -reach..=reach {
                        if (i, j) != (0, 0) && (depth[(y as i64 + j) as usize * w + (x as i64 + i) as usize] as f64) < d {
                            lowest = false;
                            break 'search;
                        }
                    }
                }
                // Dust on the sensor is a shadow: it darkens every colour alike. A pebble or a
                // seed has a colour of its own.
                if lowest && colourless(&small, x, y, core, surround) {
                    found.push((x as f64 + 0.5, y as f64 + 0.5, core as f64 * 1.8, d));
                }
            }
        }
    }
    // The strongest first; one spot per speck, whatever scale found it.
    found.sort_by(|a, b| a.3.total_cmp(&b.3));
    let mut kept: Vec<(f64, f64, f64, f64)> = Vec::new();
    for f in found {
        if kept.iter().any(|k| ((k.0 - f.0).powi(2) + (k.1 - f.1).powi(2)).sqrt() < (k.2 + f.2) * 1.2) {
            continue;
        }
        kept.push(f);
        if kept.len() >= 80 {
            break;
        }
    }
    kept.into_iter()
        .map(|(x, y, r, _)| {
            let offset = search_source(&luma, [x, y], None, r);
            Spot {
                x: x / w as f64,
                y: y / h as f64,
                radius: r / small_long,
                source: Some([(x + offset[0]) / w as f64, (y + offset[1]) / h as f64]),
                end: None,
                found: true,
            }
        })
        .collect()
}

/// The place (`x`, `y`) is as much darker in red, green and blue than the ring
/// round it (between `core` × 2 and `surround`): a shadow, not a thing.
fn colourless(image: &ImageBuf, x: usize, y: usize, core: usize, surround: usize) -> bool {
    let (w, h) = (image.width as usize, image.height as usize);
    let mut inner = [0.0f64; 3];
    let mut outer = [0.0f64; 3];
    let (mut n_inner, mut n_outer) = (0.0, 0.0);
    let reach = surround as i64;
    for j in -reach..=reach {
        for i in -reach..=reach {
            let (px, py) = (x as i64 + i, y as i64 + j);
            if px < 0 || py < 0 || px >= w as i64 || py >= h as i64 {
                continue;
            }
            let near = i.abs().max(j.abs());
            let (sum, n) = if near <= core as i64 {
                (&mut inner, &mut n_inner)
            } else if near > core as i64 * 2 {
                (&mut outer, &mut n_outer)
            } else {
                continue;
            };
            let p = (py as usize * w + px as usize) * 3;
            for c in 0..3 {
                sum[c] += image.data[p + c] as f64;
            }
            *n += 1.0;
        }
    }
    if n_inner == 0.0 || n_outer == 0.0 {
        return false;
    }
    // Each colour's darkening, as a log ratio; a shadow darkens them within a
    // third of each other (lenses and sensors aren't quite neutral).
    let depth: Vec<f64> = (0..3)
        .map(|c| ((inner[c] / n_inner).max(1e-5) / (outer[c] / n_outer).max(1e-5)).ln())
        .collect();
    let mean = depth.iter().sum::<f64>() / 3.0;
    mean < 0.0 && depth.iter().all(|d| (d - mean).abs() <= 0.35 * mean.abs() + 0.01)
}

/// The source for one spot at (`x`, `y`) of `radius` (the spot's units),
/// as the frame's fractions: the best, or for `variant` 1, 2… the next ones.
pub fn find_source(image: &ImageBuf, x: f64, y: f64, radius: f64, end: Option<[f64; 2]>, variant: usize) -> [f64; 2] {
    let long = image.width.max(image.height) as f64;
    let r = (radius * long).max(1.0);
    let factor = (r / 6.0).floor().max(1.0) as usize;
    let small = reduce(image, factor);
    let luma = Luma::of(&small);
    let (w, h) = (luma.width as f64, luma.height as f64);
    let centre = [x * w, y * h];
    let r = r / factor as f64;
    let sources = search_sources(&luma, centre, end.map(|e| [e[0] * w, e[1] * h]), r);
    let offset = if sources.is_empty() { [r * 2.6, 0.0] } else { sources[variant % sources.len()] };
    [x + offset[0] / w, y + offset[1] / h]
}

/// `image` reduced `factor` times by box means.
pub(crate) fn reduce(image: &ImageBuf, factor: usize) -> ImageBuf {
    if factor <= 1 {
        return image.clone();
    }
    let (w, h) = (image.width as usize / factor, image.height as usize / factor);
    let (w, h) = (w.max(1), h.max(1));
    let src_w = image.width as usize;
    let data: Vec<f32> = (0..h)
        .into_par_iter()
        .flat_map_iter(|y| {
            (0..w).flat_map(move |x| {
                let mut sum = [0.0f64; 3];
                for j in 0..factor {
                    for i in 0..factor {
                        let p = ((y * factor + j).min(image.height as usize - 1) * src_w + (x * factor + i).min(src_w - 1)) * 3;
                        for c in 0..3 {
                            sum[c] += image.data[p + c] as f64;
                        }
                    }
                }
                let n = (factor * factor) as f64;
                sum.map(|s| (s / n) as f32)
            })
        })
        .collect();
    ImageBuf::from_data(w as u32, h as u32, data.into_iter().map(|v| v as _).collect())
}

/// Summed tables of the light and its square, for box means at any size.
struct Integral {
    width: usize,
    height: usize,
    sum: Vec<f64>,
    square: Vec<f64>,
}

impl Integral {
    fn of(luma: &Luma) -> Self {
        let (w, h) = (luma.width, luma.height);
        let mut sum = vec![0.0f64; (w + 1) * (h + 1)];
        let mut square = vec![0.0f64; (w + 1) * (h + 1)];
        for y in 0..h {
            let (mut row, mut row2) = (0.0, 0.0);
            for x in 0..w {
                let v = luma.data[y * w + x] as f64;
                row += v;
                row2 += v * v;
                sum[(y + 1) * (w + 1) + x + 1] = sum[y * (w + 1) + x + 1] + row;
                square[(y + 1) * (w + 1) + x + 1] = square[y * (w + 1) + x + 1] + row2;
            }
        }
        Self { width: w, height: h, sum, square }
    }

    fn area(&self, table: &[f64], x: usize, y: usize, half: usize) -> (f64, f64) {
        let x0 = x.saturating_sub(half);
        let y0 = y.saturating_sub(half);
        let x1 = (x + half + 1).min(self.width);
        let y1 = (y + half + 1).min(self.height);
        let w = self.width + 1;
        let total = table[y1 * w + x1] - table[y0 * w + x1] - table[y1 * w + x0] + table[y0 * w + x0];
        (total, ((x1 - x0) * (y1 - y0)) as f64)
    }

    fn mean(&self, x: usize, y: usize, half: usize) -> f64 {
        let (total, n) = self.area(&self.sum, x, y, half);
        total / n
    }

    /// The mean and deviation between two boxes: what is round a place, without it.
    fn ring(&self, x: usize, y: usize, inner: usize, outer: usize) -> (f64, f64) {
        let (total, n) = self.area(&self.sum, x, y, outer);
        let (total2, _) = self.area(&self.square, x, y, outer);
        let (hole, m) = self.area(&self.sum, x, y, inner);
        let (hole2, _) = self.area(&self.square, x, y, inner);
        let count = (n - m).max(1.0);
        let mean = (total - hole) / count;
        (mean, ((total2 - hole2) / count - mean * mean).max(0.0).sqrt())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A smooth sky, lighter towards the top, with a dark soft speck.
    fn sky_with_speck(width: u32, height: u32, speck: (f64, f64), radius: f64) -> ImageBuf {
        let mut data = Vec::with_capacity((width * height * 3) as usize);
        for y in 0..height {
            for x in 0..width {
                let base = 0.4 + 0.2 * (1.0 - y as f64 / height as f64);
                let (dx, dy) = (x as f64 + 0.5 - speck.0, y as f64 + 0.5 - speck.1);
                let d = (dx * dx + dy * dy).sqrt() / radius;
                let dark = 1.0 - 0.35 * (-d * d * 2.0).exp();
                let v = base * dark;
                data.extend_from_slice(&[v as f32 * 0.9, v as f32, v as f32 * 1.1].map(|v| v as _));
            }
        }
        ImageBuf::from_data(width, height, data)
    }

    fn darkness(image: &ImageBuf, x: f64, y: f64) -> f64 {
        let clean = 0.4 + 0.2 * (1.0 - (y - 0.5) / image.height as f64);
        1.0 - bilinear(image, x - 0.5, y - 0.5)[1] / clean
    }

    #[test]
    fn no_spots_change_nothing() {
        let image = sky_with_speck(200, 150, (100.0, 75.0), 5.0);
        let mut same = image.clone();
        apply(&mut same, &SpottingParams::default());
        assert_eq!(same.data, image.data);
        assert!(SpottingParams::default().is_identity());
        let old: SpottingParams = serde_json::from_str("{}").unwrap();
        assert!(old.spots.is_empty());
    }

    #[test]
    fn a_spot_takes_the_speck_away() {
        let mut image = sky_with_speck(400, 300, (210.0, 140.0), 6.0);
        assert!(darkness(&image, 210.0, 140.0) > 0.3);
        let spot = Spot { x: 210.0 / 400.0, y: 140.0 / 300.0, radius: 14.0 / 400.0, ..Spot::default() };
        apply(&mut image, &SpottingParams { spots: vec![spot], ..Default::default() });
        for (x, y) in [(210.0, 140.0), (214.0, 137.0), (205.0, 143.0)] {
            assert!(darkness(&image, x, y).abs() < 0.02, "{x},{y}: {}", darkness(&image, x, y));
        }
        // Away from it, nothing moved.
        assert!(darkness(&image, 50.0, 50.0).abs() < 1e-6);
    }

    #[test]
    fn a_given_source_is_matched_to_the_light_round_the_spot() {
        // The source is from lower down the sky, darker: the plane brings it up.
        let mut image = sky_with_speck(400, 300, (200.0, 100.0), 5.0);
        let spot = Spot { x: 0.5, y: 100.0 / 300.0, radius: 0.03, source: Some([0.5, 0.6]), ..Spot::default() };
        apply(&mut image, &SpottingParams { spots: vec![spot], ..Default::default() });
        assert!(darkness(&image, 200.0, 100.0).abs() < 0.02, "{}", darkness(&image, 200.0, 100.0));
    }

    #[test]
    fn find_dust_finds_the_speck_and_not_the_sky() {
        let image = sky_with_speck(1200, 800, (700.0, 300.0), 6.0);
        let spots = find_dust(&image, 50.0);
        assert_eq!(spots.len(), 1, "{spots:?}");
        let s = &spots[0];
        assert!((s.x * 1200.0 - 700.0).abs() < 4.0 && (s.y * 800.0 - 300.0).abs() < 4.0, "{s:?}");
        assert!(s.found && s.source.is_some());
        let clean = sky_with_speck(1200, 800, (-100.0, -100.0), 6.0);
        assert!(find_dust(&clean, 100.0).is_empty());
    }

    /// A thing with a colour of its own (a red berry on the sky) isn't dust, and
    /// neither are the dark places of a stretch of gravel.
    #[test]
    fn find_dust_passes_over_coloured_things_and_gravel() {
        let mut image = sky_with_speck(1200, 800, (-100.0, -100.0), 6.0);
        let w = 1200usize;
        for y in 0..800usize {
            for x in 0..w {
                let p = (y * w + x) * 3;
                let (dx, dy) = (x as f64 + 0.5 - 300.0, y as f64 + 0.5 - 300.0);
                // The berry: green and blue taken away, red kept.
                let berry = (-(dx * dx + dy * dy) / 40.0).exp();
                image.data[p + 1] = (image.data[p + 1] as f64 * (1.0 - 0.6 * berry)) as _;
                image.data[p + 2] = (image.data[p + 2] as f64 * (1.0 - 0.6 * berry)) as _;
                // The gravel: the bottom third, dark and light grains everywhere.
                if y > 540 {
                    let grain = ((x * 7919 + y * 104729) % 97) as f64 / 97.0;
                    let k = 0.55 + 0.9 * grain * grain;
                    for c in 0..3 {
                        image.data[p + c] = (image.data[p + c] as f64 * k) as _;
                    }
                }
            }
        }
        let spots = find_dust(&image, 70.0);
        assert!(spots.is_empty(), "{spots:?}");
    }
}
