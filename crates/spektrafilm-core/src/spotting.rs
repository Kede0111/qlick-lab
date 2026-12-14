//! Qlick Lab: spotting, before the film.
//!
//! A darkroom printer spots the print with a fine brush and dye. The lab
//! does it earlier: on the scene's light, before the film is exposed, so the
//! film's grain, halation and diffusion are drawn over the repair as over
//! the rest of the photograph, and the repair disappears into them.
//!
//! A spot is a round place to mend, by hand: its pixels are taken from a
//! nearby place of the same size (its source, which the printer can move),
//! and blended into the light round it as the healing brush blends
//! (`heal::mend`). A line (a hair, a scratch) is a spot drawn along a
//! segment. Without a source, the place whose surroundings best match the
//! spot's is looked for nearby.
//!
//! Positions are fractions of the frame's width and height from its top
//! left, before the crop and the turns; radii fractions of its long side.

use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use spektrafilm_math::image::ImageBuf;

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
    /// Found by the dust search of earlier versions rather than placed by hand.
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
        // Mended as the healing brush mends: the place copied from its source, the difference
        // along its edge carried across it, so the copy keeps its grain and shows no edge.
        let points = match spot.end {
            Some(end) => vec![[spot.x, spot.y], end],
            None => vec![[spot.x, spot.y]],
        };
        let heal = crate::heal::Heal { points, radius: spot.radius.min(MAX_RADIUS), source_offset: Some([offset[0] / w, offset[1] / h]) };
        crate::heal::mend(image, &heal, heal.source_offset.unwrap_or_default());
    }
}

/// The photograph's light, as the log of its luminance, for comparing places.
pub struct Luma {
    pub(crate) width: usize,
    pub(crate) height: usize,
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
    pub(crate) fn mean(&self, x: f64, y: f64, half: f64) -> f64 {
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
        1.0 - crate::heal::bilinear_image(image, x, y)[1] as f64 / clean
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

}
