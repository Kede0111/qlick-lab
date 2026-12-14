//! Qlick Lab: the healing brush, before the film.
//!
//! The printer paints over a defect (a speck, a hair, a wire, a stain) and it is gone, as
//! a darkroom spotter does it: the place is taken whole from a place beside it that looks
//! the same (its source, found by the lab and moved by hand if need be), and that copy is
//! brought to the light round the place. The difference along the place's edge, in log
//! light per colour, is carried smoothly across it: the membrane of a gradient-domain
//! (Poisson) blend (Pérez, Gangnet and Blake, 2003), so the copy keeps its own grain and
//! detail and meets its surroundings with no edge.
//!
//! A copy from one place keeps the photograph's structure whole: nothing is invented, so a
//! small dark hole in a light panel is never rebuilt from the darker things round it.
//!
//! Positions are fractions of the frame's width and height from its top left, before the
//! crop and the turns; the radius a fraction of its long side.

use crate::spotting::{reduce, Luma};
use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use spektrafilm_math::image::ImageBuf;
use spektrafilm_math::precision::from_f64;

/// The widest brush, as a fraction of the long side.
pub const MAX_RADIUS: f64 = 0.08;
/// The painted place grows by this many pixels, so its border is clean.
const GROW: f64 = 1.5;

/// One stroke of the healing brush.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Heal {
    /// The dabs' centres, as fractions of the frame's width and height.
    pub points: Vec<[f64; 2]>,
    /// The brush's radius, as a fraction of the long side.
    pub radius: f64,
    /// From the stroke to its source, as fractions of the frame's width and height.
    /// `None` (older files): looked for nearby.
    pub source_offset: Option<[f64; 2]>,
}

impl Default for Heal {
    fn default() -> Self {
        Self { points: Vec::new(), radius: 0.01, source_offset: None }
    }
}

impl Heal {
    pub fn valid(&self) -> bool {
        !self.points.is_empty()
            && self.points.iter().all(|p| p[0].is_finite() && p[1].is_finite())
            && self.radius.is_finite()
            && self.radius > 0.0
            && self.source_offset.is_none_or(|o| o[0].is_finite() && o[1].is_finite())
    }
}

fn distance(a: [f64; 2], b: [f64; 2]) -> f64 {
    ((a[0] - b[0]).powi(2) + (a[1] - b[1]).powi(2)).sqrt()
}

/// From `p` to the nearest point of the polyline (a dot when it has one point).
fn reach(line: &[[f64; 2]], p: [f64; 2]) -> f64 {
    if line.len() == 1 {
        return distance(line[0], p);
    }
    line.windows(2)
        .map(|s| {
            let (a, b) = (s[0], s[1]);
            let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
            let n = dx * dx + dy * dy;
            let t = if n > 0.0 { (((p[0] - a[0]) * dx + (p[1] - a[1]) * dy) / n).clamp(0.0, 1.0) } else { 0.0 };
            distance([a[0] + dx * t, a[1] + dy * t], p)
        })
        .fold(f64::INFINITY, f64::min)
}

/// The stroke in pixels of a `width` × `height` frame, its dabs at least a fifth of the brush apart.
fn line_of(heal: &Heal, width: f64, height: f64, r: f64) -> Vec<[f64; 2]> {
    let mut line: Vec<[f64; 2]> = Vec::new();
    for p in &heal.points {
        let p = [p[0] * width, p[1] * height];
        if line.last().is_none_or(|q| distance(*q, p) > r * 0.2) {
            line.push(p);
        }
    }
    if let (Some(last), Some(p)) = (line.last().copied(), heal.points.last()) {
        let p = [p[0] * width, p[1] * height];
        if distance(last, p) > 1e-6 {
            line.push(p);
        }
    }
    line
}

/// Points along the stroke about `step` apart, its ends included.
fn along(line: &[[f64; 2]], step: f64) -> Vec<[f64; 2]> {
    let mut out = vec![line[0]];
    for s in line.windows(2) {
        let n = (distance(s[0], s[1]) / step).ceil().max(1.0) as usize;
        for i in 1..=n {
            let t = i as f64 / n as f64;
            out.push([s[0][0] + (s[1][0] - s[0][0]) * t, s[0][1] + (s[1][1] - s[0][1]) * t]);
        }
    }
    out
}

/// The painted place in an image of `width` × `height`: the box it is worked in, and
/// each of its pixels' distance from the stroke.
struct Place {
    x0: usize,
    y0: usize,
    w: usize,
    h: usize,
    /// The brush's radius, in pixels.
    r: f64,
    near: Vec<f32>,
}

impl Place {
    fn of(heal: &Heal, width: usize, height: usize) -> Option<Self> {
        let (fw, fh) = (width as f64, height as f64);
        let r = (heal.radius.min(MAX_RADIUS) * fw.max(fh)).max(1.0);
        let line = line_of(heal, fw, fh, r);
        let pad = r + GROW + 6.0;
        let (mut a, mut b) = ([f64::INFINITY; 2], [f64::NEG_INFINITY; 2]);
        for p in &line {
            a = [a[0].min(p[0] - pad), a[1].min(p[1] - pad)];
            b = [b[0].max(p[0] + pad), b[1].max(p[1] + pad)];
        }
        let x0 = a[0].floor().max(0.0) as usize;
        let y0 = a[1].floor().max(0.0) as usize;
        let x1 = (b[0].ceil().max(0.0) as usize).min(width);
        let y1 = (b[1].ceil().max(0.0) as usize).min(height);
        if x1 <= x0 + 4 || y1 <= y0 + 4 {
            return None;
        }
        let (w, h) = (x1 - x0, y1 - y0);
        let near = (0..w * h)
            .into_par_iter()
            .map(|k| reach(&line, [(x0 + k % w) as f64 + 0.5, (y0 + k / w) as f64 + 0.5]) as f32)
            .collect();
        Some(Self { x0, y0, w, h, r, near })
    }
}

/// Heals every stroke in `image`, a linear RGB frame, one after the other.
pub fn apply(image: &mut ImageBuf, heals: &[Heal]) {
    if image.width < 16 || image.height < 16 {
        return;
    }
    for heal in heals.iter().filter(|h| h.valid()) {
        let offset = heal.source_offset.unwrap_or_else(|| find_source(image, heal, 0));
        mend(image, heal, offset);
    }
}

/// The source of a stroke, as the offset from it in fractions of the frame: the place beside
/// it whose surroundings look most like the stroke's, its inside calm (no second defect to
/// copy over the first), clear of the stroke. `variant` 1, 2… give the next, each elsewhere.
pub fn find_source(image: &ImageBuf, heal: &Heal, variant: usize) -> [f64; 2] {
    let long = image.width.max(image.height) as f64;
    let r_full = (heal.radius.min(MAX_RADIUS) * long).max(1.0);
    // Read on a frame where the brush is about six pixels across its radius: the same choice
    // at any size of the photograph.
    let factor = (r_full / 6.0).floor().max(1.0) as usize;
    let small = reduce(image, factor);
    let luma = Luma::of(&small);
    let (w, h) = (luma.width as f64, luma.height as f64);
    let r = r_full / factor as f64;
    let line = line_of(heal, w, h, r);
    if line.is_empty() {
        return [0.0, 0.0];
    }
    let samples = along(&line, r);
    let blur = (r * 0.25).max(0.5);
    // The stroke's surroundings, read on rings round its dabs where they are clear of it,
    // each point knowing its dab.
    let (ring, dab): (Vec<[f64; 2]>, Vec<usize>) = samples
        .iter()
        .enumerate()
        .flat_map(|(n, c)| {
            (0..24).flat_map(move |i| {
                let a = i as f64 / 24.0 * std::f64::consts::TAU;
                [1.25, 1.7].map(|k| ([c[0] + a.cos() * k * r, c[1] + a.sin() * k * r], n))
            })
        })
        .filter(|(p, _)| reach(&line, *p) >= 1.2 * r)
        .unzip();
    // The inside read sharp, on a fine lattice: a grille, a print or a second speck there
    // would be copied over the place.
    let lattice = (r / 1.5).ceil().max(2.0) as i64;
    let inner: Vec<[f64; 2]> = samples
        .iter()
        .flat_map(|c| {
            (-lattice..=lattice).flat_map(move |j| {
                (-lattice..=lattice).filter_map(move |i| {
                    let (dx, dy) = (i as f64 * r / lattice as f64, j as f64 * r / lattice as f64);
                    (dx.hypot(dy) <= r).then_some([c[0] + dx, c[1] + dy])
                })
            })
        })
        .collect();
    let read_at = |points: &[[f64; 2]], o: [f64; 2], blur: f64| -> Vec<f64> {
        points.iter().map(|p| luma.mean(p[0] + o[0] - 0.5, p[1] + o[1] - 0.5, blur)).collect()
    };
    let read = |points: &[[f64; 2]], o: [f64; 2]| read_at(points, o, blur);
    let target = read(&ring, [0.0, 0.0]);
    let mean = |v: &[f64]| v.iter().sum::<f64>() / v.len().max(1) as f64;
    let target_mean = mean(&target);
    let margin = r * 2.2;
    let mut candidates: Vec<([f64; 2], f64)> = Vec::new();
    for (k, distance_in_radii) in [2.6, 3.4, 4.5, 6.0, 8.0, 10.5].into_iter().enumerate() {
        for i in 0..24 {
            let a = (i as f64 + 0.5 * (k % 2) as f64) / 24.0 * std::f64::consts::TAU;
            let o = [a.cos() * distance_in_radii * r, a.sin() * distance_in_radii * r];
            // The copy clear of the stroke, and inside the frame.
            if samples.iter().any(|s| reach(&line, [s[0] + o[0], s[1] + o[1]]) < 2.2 * r) {
                continue;
            }
            if samples.iter().any(|s| {
                let (x, y) = (s[0] + o[0], s[1] + o[1]);
                x < margin || y < margin || x > w - margin || y > h - margin
            }) {
                continue;
            }
            let candidate = read(&ring, o);
            let shift = target_mean - mean(&candidate);
            // Along a stroke the copy must fit everywhere: where it crosses an edge as well as
            // where it lies on calm ground. The worst dab counts as much as all the others.
            let mut per_dab = vec![(0.0, 0usize); samples.len()];
            for ((t, c), &n) in target.iter().zip(&candidate).zip(&dab) {
                per_dab[n].0 += (t - c - shift).powi(2);
                per_dab[n].1 += 1;
            }
            let worst = per_dab.iter().filter(|d| d.1 > 0).map(|d| d.0 / d.1 as f64).fold(0.0, f64::max);
            let ring_cost = target.iter().zip(&candidate).map(|(t, c)| (t - c - shift).powi(2)).sum::<f64>() / target.len().max(1) as f64
                + if samples.len() > 1 { worst } else { 0.0 };
            let candidate_mean = mean(&candidate);
            let inside: Vec<f64> = inner.iter().map(|p| luma.at(p[0] + o[0] - 0.5, p[1] + o[1] - 0.5)).collect();
            let inside_cost = inside.iter().map(|v| (v - candidate_mean).powi(2)).sum::<f64>() / inside.len() as f64;
            let cost = ring_cost + 1.5 * inside_cost + 0.02 * shift * shift + 0.002 * distance_in_radii;
            candidates.push((o, cost));
        }
    }
    candidates.sort_by(|a, b| a.1.total_cmp(&b.1));
    let mut chosen: Vec<[f64; 2]> = Vec::new();
    for (o, _) in candidates {
        let a = o[1].atan2(o[0]);
        let apart = |c: &[f64; 2]| {
            let d = (c[1].atan2(c[0]) - a).rem_euclid(std::f64::consts::TAU);
            d.min(std::f64::consts::TAU - d) > 0.6
        };
        if chosen.iter().all(apart) {
            chosen.push(o);
        }
        if chosen.len() >= 6 {
            break;
        }
    }
    let o = if chosen.is_empty() { [2.6 * r, 0.0] } else { chosen[variant % chosen.len()] };
    [o[0] / w, o[1] / h]
}

/// Takes the stroke's place from its source, `offset` away, and blends it in.
pub(crate) fn mend(image: &mut ImageBuf, heal: &Heal, offset: [f64; 2]) {
    let (iw, ih) = (image.width as usize, image.height as usize);
    let Some(place) = Place::of(heal, iw, ih) else { return };
    let (w, h) = (place.w, place.h);
    let (ox, oy) = (offset[0] * iw as f64, offset[1] * ih as f64);
    let at = |k: usize| ((place.y0 + k / w) * iw + place.x0 + k % w) * 3;
    let linear: Vec<[f32; 3]> = (0..w * h)
        .map(|k| {
            let p = at(k);
            [image.data[p] as f32, image.data[p + 1] as f32, image.data[p + 2] as f32].map(|v| v.max(0.0))
        })
        .collect();
    let source: Vec<[f32; 3]> = (0..w * h)
        .map(|k| {
            let (x, y) = ((place.x0 + k % w) as f64 + ox, (place.y0 + k / w) as f64 + oy);
            bilinear_image(image, x, y)
        })
        .collect();
    let grow = (place.r + GROW) as f32;
    let ring_out = grow + 2.0;
    // Light: the log difference between photograph and copy on a ring just outside the place,
    // carried smoothly across it.
    let log = |v: f32| (v.max(0.0) + 1e-5).ln();
    let mut light = vec![[0.0f32; 3]; w * h];
    let mut known = vec![0.0f32; w * h];
    for k in 0..w * h {
        let d = place.near[k];
        if d > grow && d <= ring_out {
            for c in 0..3 {
                light[k][c] = log(linear[k][c]) - log(source[k][c]);
            }
            known[k] = 1.0;
        }
    }
    let ring: Vec<usize> = (0..w * h).filter(|&k| known[k] > 0.0).collect();
    if ring.is_empty() {
        return;
    }
    // A ring pixel far from the rest (the defect reaching past the brush) sets nothing.
    let mut middle = [0.0f32; 3];
    for c in 0..3 {
        let mut v: Vec<f32> = ring.iter().map(|&k| light[k][c]).collect();
        let m = v.len() / 2;
        middle[c] = *v.select_nth_unstable_by(m, f32::total_cmp).1;
    }
    let spread = {
        let mut v: Vec<f32> = ring.iter().map(|&k| (0..3).map(|c| (light[k][c] - middle[c]).abs()).fold(0.0, f32::max)).collect();
        let m = v.len() / 2;
        (*v.select_nth_unstable_by(m, f32::total_cmp).1 * 3.0).max(0.08)
    };
    for &k in &ring {
        if (0..3).any(|c| (light[k][c] - middle[c]).abs() > spread) {
            known[k] = 0.0;
        }
    }
    if known.iter().all(|&k| k == 0.0) {
        for &k in &ring {
            known[k] = 1.0;
            light[k] = middle;
        }
    }
    pull_push(&mut light, &known, w, h);
    relax(&mut light, &known, &place.near, ring_out, w, h);
    // In: the copy brought to the light round it; a pixel's width of soft edge.
    let inner = grow - 1.0;
    for k in 0..w * h {
        let d = place.near[k];
        if d > grow {
            continue;
        }
        let weight = if d <= inner { 1.0 } else { 1.0 - (d - inner) / (grow - inner) };
        let p = at(k);
        for c in 0..3 {
            let mended = source[k][c] * light[k][c].exp();
            let v = linear[k][c] + (mended - linear[k][c]) * weight;
            image.data[p + c] = from_f64(v as f64);
        }
    }
}

/// `image` at (`x`, `y`), pixel corners at whole numbers, the edges held.
pub(crate) fn bilinear_image(image: &ImageBuf, x: f64, y: f64) -> [f32; 3] {
    let (w, h) = (image.width as usize, image.height as usize);
    let x = (x - 0.5).clamp(0.0, (w - 1) as f64);
    let y = (y - 0.5).clamp(0.0, (h - 1) as f64);
    let (x0, y0) = (x.floor() as usize, y.floor() as usize);
    let (x1, y1) = ((x0 + 1).min(w - 1), (y0 + 1).min(h - 1));
    let (fx, fy) = ((x - x0 as f64) as f32, (y - y0 as f64) as f32);
    let p = |x: usize, y: usize, c: usize| (image.data[(y * w + x) * 3 + c] as f32).max(0.0);
    [0, 1, 2].map(|c| {
        let top = p(x0, y0, c) + (p(x1, y0, c) - p(x0, y0, c)) * fx;
        let bottom = p(x0, y1, c) + (p(x1, y1, c) - p(x0, y1, c)) * fx;
        top + (bottom - top) * fy
    })
}

/// The values where `known` is 0, within `limit` of the stroke, settled to the membrane
/// (Laplace's equation) held by the rest: the smooth part of a Poisson blend.
fn relax(light: &mut [[f32; 3]], known: &[f32], near: &[f32], limit: f32, w: usize, h: usize) {
    let inside: Vec<usize> = (0..w * h)
        .filter(|&k| known[k] == 0.0 && near[k] <= limit && k % w > 0 && k % w + 1 < w && k / w > 0 && k / w + 1 < h)
        .collect();
    // Over-relaxed Gauss-Seidel: from the smooth start it settles in a few hundred sweeps.
    for _ in 0..200 {
        for &k in &inside {
            for c in 0..3 {
                let mean = (light[k - 1][c] + light[k + 1][c] + light[k - w][c] + light[k + w][c]) * 0.25;
                light[k][c] += 1.85 * (mean - light[k][c]);
            }
        }
    }
}

/// Fills `values` where `known` is 0 from where it is 1, smoothly: each level
/// of a pyramid averages the one below, and each level's gaps are taken from
/// the one above.
fn pull_push(values: &mut [[f32; 3]], known: &[f32], width: usize, height: usize) {
    let mut levels: Vec<(Vec<[f32; 3]>, Vec<f32>, usize, usize)> = vec![(values.to_vec(), known.to_vec(), width, height)];
    while {
        let (_, _, w, h) = levels.last().unwrap();
        *w > 1 || *h > 1
    } {
        let (v, k, w, h) = levels.last().unwrap();
        let (w, h) = (*w, *h);
        let (cw, ch) = (w.div_ceil(2), h.div_ceil(2));
        let mut cv = vec![[0.0f32; 3]; cw * ch];
        let mut ck = vec![0.0f32; cw * ch];
        for y in 0..ch {
            for x in 0..cw {
                let (mut sum, mut weight) = ([0.0f32; 3], 0.0f32);
                for (i, j) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                    let (fx, fy) = (x * 2 + i, y * 2 + j);
                    if fx < w && fy < h {
                        let q = fy * w + fx;
                        for c in 0..3 {
                            sum[c] += v[q][c] * k[q];
                        }
                        weight += k[q];
                    }
                }
                if weight > 0.0 {
                    cv[y * cw + x] = sum.map(|s| s / weight);
                }
                ck[y * cw + x] = weight.min(1.0);
            }
        }
        levels.push((cv, ck, cw, ch));
    }
    for level in (0..levels.len() - 1).rev() {
        let (upper, rest) = levels.split_at_mut(level + 1);
        let (fine, coarse) = (&mut upper[level], &rest[0]);
        let (fw, fh) = (fine.2, fine.3);
        let (cw, ch) = (coarse.2, coarse.3);
        for y in 0..fh {
            for x in 0..fw {
                let q = y * fw + x;
                let k = fine.1[q];
                if k >= 1.0 {
                    continue;
                }
                let filled = bilinear(&coarse.0, cw, ch, (x as f32 + 0.5) / 2.0 - 0.5, (y as f32 + 0.5) / 2.0 - 0.5);
                for c in 0..3 {
                    fine.0[q][c] = fine.0[q][c] * k + filled[c] * (1.0 - k);
                }
                fine.1[q] = 1.0;
            }
        }
    }
    values.copy_from_slice(&levels[0].0);
}

fn bilinear(v: &[[f32; 3]], w: usize, h: usize, x: f32, y: f32) -> [f32; 3] {
    let x = x.clamp(0.0, (w - 1) as f32);
    let y = y.clamp(0.0, (h - 1) as f32);
    let (x0, y0) = (x.floor() as usize, y.floor() as usize);
    let (x1, y1) = ((x0 + 1).min(w - 1), (y0 + 1).min(h - 1));
    let (fx, fy) = (x - x0 as f32, y - y0 as f32);
    let mut out = [0.0; 3];
    for c in 0..3 {
        let top = v[y0 * w + x0][c] + (v[y0 * w + x1][c] - v[y0 * w + x0][c]) * fx;
        let bottom = v[y1 * w + x0][c] + (v[y1 * w + x1][c] - v[y1 * w + x0][c]) * fx;
        out[c] = top + (bottom - top) * fy;
    }
    out
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A sky lighter to the top with a fine ripple, a darker band below, and a
    /// curved dark hair across both.
    fn scene(width: u32, height: u32, hair: bool) -> ImageBuf {
        let mut data = Vec::with_capacity((width * height * 3) as usize);
        for y in 0..height {
            for x in 0..width {
                let (fx, fy) = (x as f64 / width as f64, y as f64 / height as f64);
                let base = if fy < 0.6 { 0.5 + 0.15 * (1.0 - fy) } else { 0.2 };
                let ripple = 1.0 + 0.03 * ((x as f64 * 0.9).sin() * (y as f64 * 0.7).cos());
                let mut v = base * ripple;
                if hair {
                    let curve = 0.2 + 0.6 * fx + 0.1 * (fx * 6.0).sin();
                    if (fy - curve).abs() * height as f64 <= 1.6 && (0.15..0.85).contains(&fx) {
                        v *= 0.35;
                    }
                }
                data.extend_from_slice(&[(v * 0.95) as f32, v as f32, (v * 1.08) as f32].map(|v| v as _));
            }
        }
        ImageBuf::from_data(width, height, data)
    }

    fn hair_stroke(width: f64, height: f64) -> Heal {
        let points = (0..=70)
            .map(|i| {
                let fx = 0.15 + 0.7 * i as f64 / 70.0;
                [fx, 0.2 + 0.6 * fx + 0.1 * (fx * 6.0).sin()]
            })
            .collect();
        Heal { points, radius: 4.0 / width.max(height), ..Heal::default() }
    }

    fn log_error(a: &ImageBuf, b: &ImageBuf) -> Vec<f64> {
        a.data.chunks(3).zip(b.data.chunks(3)).map(|(a, b)| ((a[1] as f64).max(1e-4) / (b[1] as f64).max(1e-4)).ln().abs()).collect()
    }

    #[test]
    fn pull_push_fills_between_what_is_known() {
        let (w, h) = (9, 5);
        let mut values = vec![[0.0f32; 3]; w * h];
        let mut known = vec![0.0f32; w * h];
        for y in 0..h {
            values[y * w] = [1.0; 3];
            known[y * w] = 1.0;
            values[y * w + w - 1] = [3.0; 3];
            known[y * w + w - 1] = 1.0;
        }
        pull_push(&mut values, &known, w, h);
        let middle = values[2 * w + 4][0];
        assert!(middle > 1.2 && middle < 2.8, "{middle}");
        assert_eq!(values[0][0], 1.0);
    }

    #[test]
    fn a_hair_across_two_tones_is_healed_from_round_it() {
        let (w, h) = (400u32, 300u32);
        let clean = scene(w, h, false);
        let mut image = scene(w, h, true);
        assert!(log_error(&image, &clean).iter().any(|&e| e > 0.5));
        apply(&mut image, &[hair_stroke(w as f64, h as f64)]);
        let error = log_error(&image, &clean);
        // The hair is gone. Where it crosses the edge between the tones, the copy cannot bring
        // that edge from elsewhere: the light carried across leaves it soft there, and only there.
        let crossing = |k: usize| ((k % 400) as f64 - 328.0).hypot((k / 400) as f64 - 178.0) < 24.0;
        let away = error.iter().enumerate().filter(|&(k, &e)| e > 0.2 && !crossing(k)).count();
        let mean = error.iter().sum::<f64>() / error.len() as f64;
        assert!(away == 0 && mean < 2e-3, "{away} pixels off away from the crossing, mean {mean}");
    }

    #[test]
    fn a_texture_is_carried_into_the_hole() {
        // Stripes: a hole in them is filled with stripes, not a flat grey.
        let (w, h) = (240u32, 160u32);
        let stripes = |x: u32, y: u32| if ((x + y / 2) / 6) % 2 == 0 { 0.6f32 } else { 0.15f32 };
        let mut data = Vec::new();
        for y in 0..h {
            for x in 0..w {
                let v = stripes(x, y);
                data.extend_from_slice(&[v as _, v as _, v as _]);
            }
        }
        let clean = ImageBuf::from_data(w, h, data);
        let mut image = clean.clone();
        let heal = Heal { points: vec![[0.5, 0.5]], radius: 12.0 / w as f64, ..Heal::default() };
        for y in 0..h {
            for x in 0..w {
                if ((x as f64 - 120.0).powi(2) + (y as f64 - 80.0).powi(2)).sqrt() < 11.0 {
                    let p = ((y * w + x) * 3) as usize;
                    for c in 0..3 {
                        image.data[p + c] = 0.9 as _;
                    }
                }
            }
        }
        apply(&mut image, &[heal]);
        // Inside, the contrast of the stripes remains.
        let inside: Vec<f32> = (70..90).flat_map(|y| (110..130).map(move |x| (y, x))).map(|(y, x)| image.data[((y * w + x) * 3) as usize] as f32).collect();
        let (low, high) = inside.iter().fold((f32::INFINITY, 0.0f32), |(l, hi), &v| (l.min(v), hi.max(v)));
        assert!(low < 0.25 && high > 0.5, "{low} {high}");
        assert!(inside.iter().all(|&v| v < 0.8));
    }

    /// A TV's narrow light panel: a dark screen on its left, a dark side on its right, a dark
    /// knob above, a grille of dark holes below, and two dark holes between. The brush, larger
    /// than the hole, reaches the knob and the grille: the hole takes the panel's light, never
    /// the dark round it (rebuilt from the textures round it, it became a darker blotch).
    fn panel_with_hole(hole: bool) -> ImageBuf {
        let (w, h) = (300u32, 200u32);
        let mut data = Vec::with_capacity((w * h * 3) as usize);
        for y in 0..h {
            for x in 0..w {
                let (fx, fy) = (x as f64 + 0.5, y as f64 + 0.5);
                let grain = 1.0 + 0.04 * (((x * 7919 + y * 104729) % 101) as f64 / 101.0 - 0.5);
                let mut v = if (84.0..140.0).contains(&fx) { 0.55 } else { 0.1 };
                if (fx - 112.0).hypot(fy - 70.0) < 14.0 {
                    v = 0.06;
                }
                if (84.0..140.0).contains(&fx) && fy > 112.0 && ((fx - 84.0) % 6.0 - 3.0).hypot((fy % 6.0) - 3.0) < 1.6 {
                    v = 0.05;
                }
                if (fx - 126.0).hypot(fy - 100.0) < 4.0 || (hole && (fx - 98.0).hypot(fy - 100.0) < 4.0) {
                    v = 0.03;
                }
                let v = v * grain;
                data.extend_from_slice(&[(v * 0.97) as _, v as _, (v * 1.03) as _]);
            }
        }
        ImageBuf::from_data(w, h, data)
    }

    #[test]
    fn a_dark_hole_on_a_panel_is_healed_to_the_panel() {
        let mut image = panel_with_hole(true);
        let heal = Heal { points: vec![[98.0 / 300.0, 100.0 / 200.0]], radius: 13.0 / 300.0, ..Heal::default() };
        apply(&mut image, &[heal]);
        let inside: Vec<f64> = (0..200 * 300)
            .filter(|k| ((k % 300) as f64 + 0.5 - 98.0).hypot((k / 300) as f64 + 0.5 - 100.0) < 5.0)
            .map(|k| image.data[k * 3 + 1] as f64)
            .collect();
        let mean = inside.iter().sum::<f64>() / inside.len() as f64;
        let darkest = inside.iter().copied().fold(f64::INFINITY, f64::min);
        assert!((mean - 0.55).abs() < 0.05 && darkest > 0.4, "mean {mean}, darkest {darkest}");
    }

    #[test]
    fn a_stroke_heals_the_same_each_time_and_keeps_its_source() {
        let (w, h) = (200u32, 150u32);
        let heal = Heal { points: vec![[0.4, 0.4], [0.6, 0.5]], radius: 0.02, ..Heal::default() };
        let mut first = scene(w, h, true);
        apply(&mut first, std::slice::from_ref(&heal));
        let mut second = scene(w, h, true);
        apply(&mut second, std::slice::from_ref(&heal));
        assert_eq!(first.data, second.data);
        assert!(!Heal::default().valid());
        // The source it was given is the one used: at the same offset as found, the same repair.
        let found = find_source(&scene(w, h, true), &heal, 0);
        let mut given = scene(w, h, true);
        apply(&mut given, &[Heal { source_offset: Some(found), ..heal }]);
        assert_eq!(given.data, first.data);
    }
}
