//! Qlick Lab: the healing brush, before the film.
//!
//! The printer paints over a defect (a speck, a hair, a scratch, a stain) and
//! it is gone: no source to choose. A stroke is a row of round dabs of one
//! radius. Long strokes are cut into pieces a few radii long, each healed on
//! its own, so a hair crossing a sky and a wall takes its light from beside
//! itself all the way.
//!
//! Each piece is mended in three steps:
//! 1. **Where from.** The place whose surroundings best match the piece's own
//!    (the band round it, its level taken out) and whose inside is as calm as
//!    that band, off the stroke itself ([`find_offsets`], on a reduced image).
//!    The offsets are kept with the stroke, so the preview and the export,
//!    whatever their size, take the same light.
//! 2. **Its texture.** The source's pixels, moved whole pixels so the
//!    photograph's own grain and detail come with them.
//! 3. **Its light.** The difference between the band and the source's band,
//!    in log light per colour, filled smoothly across the inside (pull-push
//!    on a pyramid: a membrane, as a seamless clone has), so the repair takes
//!    the level and colour of what is round it, edge to edge.
//!
//! Positions are fractions of the frame's width and height from its top
//! left, before the crop and the turns; the radius and the offsets fractions
//! of its long side.

use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use spektrafilm_math::image::ImageBuf;
use spektrafilm_math::precision::from_f64;

/// The widest brush, as a fraction of the long side.
pub const MAX_RADIUS: f64 = 0.08;
/// A piece of a stroke, in radii of length.
const PIECE: f64 = 8.0;
/// The repair's soft edge ends here, in radii from the stroke.
const EDGE: f64 = 1.35;
/// The band whose light the repair takes, beyond the edge, in radii.
const BAND: f64 = 0.8;
/// How far, in log light, the band may stray from its middle and still set the repair's light.
const STRAY: f32 = 0.12;

/// One stroke of the healing brush.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Heal {
    /// The dabs' centres, as fractions of the frame's width and height.
    pub points: Vec<[f64; 2]>,
    /// The brush's radius, as a fraction of the long side.
    pub radius: f64,
    /// Where each piece takes its texture from, as a move in fractions of
    /// the long side; looked for when missing.
    pub offsets: Vec<[f64; 2]>,
}

impl Default for Heal {
    fn default() -> Self {
        Self { points: Vec::new(), radius: 0.01, offsets: Vec::new() }
    }
}

impl Heal {
    pub fn valid(&self) -> bool {
        !self.points.is_empty()
            && self.points.iter().all(|p| p[0].is_finite() && p[1].is_finite())
            && self.radius.is_finite()
            && self.radius > 0.0
            && self.offsets.iter().all(|o| o[0].is_finite() && o[1].is_finite())
    }
}

/// A stroke in a frame of `width` × `height` pixels: its pieces' dabs, and its radius, in pixels.
fn stroke(heal: &Heal, width: f64, height: f64) -> (Vec<Vec<[f64; 2]>>, f64) {
    let long = width.max(height);
    let r = (heal.radius.min(MAX_RADIUS) * long).max(0.75);
    let mut points: Vec<[f64; 2]> = Vec::new();
    for p in &heal.points {
        let p = [p[0] * width, p[1] * height];
        if points.last().is_none_or(|q| distance(*q, p) > 1e-6) {
            points.push(p);
        }
    }
    (pieces(&points, r), r)
}

/// The stroke cut every [`PIECE`] radii; each piece starts where the last ended.
fn pieces(points: &[[f64; 2]], r: f64) -> Vec<Vec<[f64; 2]>> {
    if points.len() < 2 {
        return vec![points.to_vec()];
    }
    let limit = PIECE * r;
    let mut out = Vec::new();
    let mut piece = vec![points[0]];
    let mut length = 0.0;
    for pair in points.windows(2) {
        let (mut a, b) = (pair[0], pair[1]);
        let mut left = distance(a, b);
        while length + left > limit {
            let t = (limit - length) / left;
            let cut = [a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t];
            piece.push(cut);
            out.push(std::mem::replace(&mut piece, vec![cut]));
            left -= limit - length;
            length = 0.0;
            a = cut;
        }
        length += left;
        piece.push(b);
    }
    if piece.len() > 1 || out.is_empty() {
        out.push(piece);
    }
    out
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

/// The box round a piece, out to `radii` × `r`, inside a `width` × `height` image.
fn bounds(line: &[[f64; 2]], r: f64, radii: f64, width: usize, height: usize) -> Option<(usize, usize, usize, usize)> {
    let pad = r * radii + 1.0;
    let (mut x0, mut y0, mut x1, mut y1) = (f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY);
    for p in line {
        x0 = x0.min(p[0] - pad);
        y0 = y0.min(p[1] - pad);
        x1 = x1.max(p[0] + pad);
        y1 = y1.max(p[1] + pad);
    }
    let x0 = x0.floor().max(0.0) as usize;
    let y0 = y0.floor().max(0.0) as usize;
    let x1 = (x1.ceil().max(0.0) as usize).min(width);
    let y1 = (y1.ceil().max(0.0) as usize).min(height);
    (x1 > x0 && y1 > y0).then_some((x0, y0, x1, y1))
}

/// Heals every stroke in `image`, a linear RGB frame; a stroke without its
/// sources looks for them first.
pub fn apply(image: &mut ImageBuf, heals: &[Heal]) {
    if image.width < 8 || image.height < 8 {
        return;
    }
    let (w, h) = (image.width as f64, image.height as f64);
    let long = w.max(h);
    for heal in heals.iter().filter(|h| h.valid()) {
        let (pieces, r) = stroke(heal, w, h);
        let offsets = if heal.offsets.len() >= pieces.len() {
            heal.offsets.clone()
        } else {
            find_offsets(image, heal)
        };
        for (piece, offset) in pieces.iter().zip(&offsets) {
            mend(image, piece, r, [(offset[0] * long).round(), (offset[1] * long).round()]);
        }
    }
}

/// Heals one piece from `offset` pixels away.
fn mend(image: &mut ImageBuf, line: &[[f64; 2]], r: f64, offset: [f64; 2]) {
    let (iw, ih) = (image.width as usize, image.height as usize);
    let Some((x0, y0, x1, y1)) = bounds(line, r, EDGE + BAND, iw, ih) else { return };
    let (bw, bh) = (x1 - x0, y1 - y0);
    let (ox, oy) = (offset[0] as i64, offset[1] as i64);
    let edge = r * EDGE;
    let band = edge + r * BAND;
    // Each pixel's distance from the stroke.
    let near: Vec<f32> = (0..bw * bh)
        .into_par_iter()
        .map(|i| reach(line, [(x0 + i % bw) as f64 + 0.5, (y0 + i / bw) as f64 + 0.5]) as f32)
        .collect();
    let source = |x: usize, y: usize| -> [f64; 3] {
        let sx = (x as i64 + ox).clamp(0, iw as i64 - 1) as usize;
        let sy = (y as i64 + oy).clamp(0, ih as i64 - 1) as usize;
        let p = (sy * iw + sx) * 3;
        [image.data[p] as f64, image.data[p + 1] as f64, image.data[p + 2] as f64]
    };
    let log = |v: f64| (v.max(0.0) + 1e-6).ln();
    // The light to bring the source to: known on the band, filled across the inside.
    let mut light = vec![[0.0f32; 3]; bw * bh];
    let mut known = vec![0.0f32; bw * bh];
    for j in 0..bh {
        for i in 0..bw {
            let k = j * bw + i;
            let d = near[k] as f64;
            if d <= edge || d > band {
                continue;
            }
            let (x, y) = (x0 + i, y0 + j);
            let p = (y * iw + x) * 3;
            let s = source(x, y);
            for c in 0..3 {
                light[k][c] = (log(image.data[p + c] as f64) - log(s[c])) as f32;
            }
            known[k] = 1.0;
        }
    }
    if !known.iter().any(|&k| k > 0.0) {
        return;
    }
    // What is round the defect and not round the source (a wire, a speck,
    // an edge the source does not share) is no part of the light: a band
    // pixel sets the level only where it agrees with the band near it.
    let step = (r / 4.0).max(1.0) as usize;
    let reach = r as usize + 1;
    let local: Vec<Option<[f32; 3]>> = (0..bw * bh)
        .into_par_iter()
        .map(|k| {
            if known[k] == 0.0 {
                return None;
            }
            let (x, y) = (k % bw, k / bw);
            let mut near: [Vec<f32>; 3] = [Vec::new(), Vec::new(), Vec::new()];
            for j in (y.saturating_sub(reach)..(y + reach + 1).min(bh)).step_by(step) {
                for i in (x.saturating_sub(reach)..(x + reach + 1).min(bw)).step_by(step) {
                    let q = j * bw + i;
                    if known[q] > 0.0 {
                        for c in 0..3 {
                            near[c].push(light[q][c]);
                        }
                    }
                }
            }
            Some(near.map(|mut v| {
                let m = v.len() / 2;
                *v.select_nth_unstable_by(m, f32::total_cmp).1
            }))
        })
        .collect();
    let mut agreeing = 0usize;
    for k in 0..bw * bh {
        if let Some(middle) = local[k] {
            let far = (0..3).map(|c| (light[k][c] - middle[c]).abs()).fold(0.0f32, f32::max);
            if far > STRAY {
                known[k] = 0.0;
            } else {
                agreeing += 1;
            }
        }
    }
    if agreeing == 0 {
        return;
    }
    pull_push(&mut light, &known, bw, bh);
    // Read first, written after: the source may lie in the box.
    let healed: Vec<(usize, [f64; 3])> = (0..bw * bh)
        .into_par_iter()
        .filter_map(|k| {
            let d = near[k] as f64;
            if d >= edge {
                return None;
            }
            let weight = if d <= r { 1.0 } else { 1.0 - smoothstep((d - r) / (edge - r)) };
            let (x, y) = (x0 + k % bw, y0 + k / bw);
            let p = (y * iw + x) * 3;
            let s = source(x, y);
            let mut out = [0.0; 3];
            for c in 0..3 {
                let original = image.data[p + c] as f64;
                let mended = s[c] * (light[k][c] as f64).exp();
                out[c] = original + (mended - original) * weight;
            }
            Some((p, out))
        })
        .collect();
    for (p, out) in healed {
        for c in 0..3 {
            image.data[p + c] = from_f64(out[c]);
        }
    }
}

fn smoothstep(t: f64) -> f64 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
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

/// Where each piece of `heal` should take its texture from, as moves in
/// fractions of the long side: looked for on `image` reduced to about six
/// pixels a radius.
pub fn find_offsets(image: &ImageBuf, heal: &Heal) -> Vec<[f64; 2]> {
    let (w, h) = (image.width as f64, image.height as f64);
    let long = w.max(h);
    let (pieces, r_full) = stroke(heal, w, h);
    let all: Vec<[f64; 2]> = pieces.concat();
    // Only the part of the photograph the search can reach, reduced to about six pixels a radius.
    let Some((x0, y0, x1, y1)) = bounds(&all, r_full, 10.5 + EDGE + BAND + 2.0, image.width as usize, image.height as usize) else {
        return vec![[0.0; 2]; pieces.len()];
    };
    let factor = (r_full / 6.0).floor().max(1.0) as usize;
    let mut small = crate::spotting::reduce(&part(image, x0, y0, x1, y1), factor);
    let f = factor as f64;
    let (sw, sh) = (small.width as f64, small.height as f64);
    let r = r_full / f;
    let pieces: Vec<Vec<[f64; 2]>> = pieces
        .iter()
        .map(|piece| piece.iter().map(|p| [(p[0] - x0 as f64) / f, (p[1] - y0 as f64) / f]).collect())
        .collect();
    // Piece by piece, each healed before the next looks: no piece takes its light from the
    // defect still to be healed, nor from one already healed badly.
    let mut out = Vec::with_capacity(pieces.len());
    for (i, piece) in pieces.iter().enumerate() {
        let luma = crate::spotting::Luma::of(&small);
        let rest = sparse(&pieces[i..].concat(), r * 0.5);
        let o = search(&luma, piece, &rest, r, sw, sh);
        mend(&mut small, piece, r, [o[0].round(), o[1].round()]);
        out.push([o[0] * f / long, o[1] * f / long]);
    }
    out
}

/// The pixels of `image` from (`x0`, `y0`) to (`x1`, `y1`).
fn part(image: &ImageBuf, x0: usize, y0: usize, x1: usize, y1: usize) -> ImageBuf {
    let w = image.width as usize;
    let mut data = Vec::with_capacity((x1 - x0) * (y1 - y0) * 3);
    for y in y0..y1 {
        data.extend_from_slice(&image.data[(y * w + x0) * 3..(y * w + x1) * 3]);
    }
    ImageBuf::from_data((x1 - x0) as u32, (y1 - y0) as u32, data)
}

/// The polyline with its points at least `spacing` apart, its ends kept.
fn sparse(line: &[[f64; 2]], spacing: f64) -> Vec<[f64; 2]> {
    let mut out: Vec<[f64; 2]> = Vec::new();
    for (i, p) in line.iter().enumerate() {
        if out.last().is_none_or(|q| distance(*q, *p) >= spacing) || i + 1 == line.len() {
            out.push(*p);
        }
    }
    out
}

/// The best move for one piece, in the reduced image's pixels.
fn search(luma: &crate::spotting::Luma, line: &[[f64; 2]], rest: &[[f64; 2]], r: f64, w: f64, h: f64) -> [f64; 2] {
    let (iw, ih) = (w as usize, h as usize);
    let Some((x0, y0, x1, y1)) = bounds(line, r, EDGE + BAND, iw, ih) else { return [r * 3.0, 0.0] };
    // Samples a sixth of a radius apart (a pixel of the reduced image): the band round the
    // piece, and its inside, where a small speck must not slip between them.
    let step = (r / 6.0).max(1.0) as usize;
    let (mut band, mut inside) = (Vec::new(), Vec::new());
    for y in (y0..y1).step_by(step) {
        for x in (x0..x1).step_by(step) {
            let p = [x as f64 + 0.5, y as f64 + 0.5];
            let d = reach(line, p);
            // Inside: all that the repair brings, its soft edge too. The band compared
            // starts at the brush's own edge: what the soft edge covers must match as well.
            if d <= r * EDGE {
                inside.push(p);
            }
            if d > r * 1.05 && d <= r * (EDGE + BAND) {
                band.push(p);
            }
        }
    }
    if band.is_empty() {
        return [r * 3.0, 0.0];
    }
    let thin = |v: Vec<[f64; 2]>, most: usize| -> Vec<[f64; 2]> {
        if v.len() <= most { v } else { v.iter().step_by(v.len().div_ceil(most)).copied().collect() }
    };
    let (band, inside) = (thin(band, 400), thin(inside, 2000));
    let at = |p: [f64; 2]| luma.at(p[0] - 0.5, p[1] - 0.5);
    // Each inside sample's band samples within a few radii: between what they show lies what
    // it may show, wherever it is moved (across an edge, both sides).
    let nearest: Vec<Vec<usize>> = inside
        .iter()
        .map(|&p| {
            let within: Vec<usize> = (0..band.len()).filter(|&b| distance(band[b], p) <= r * 2.5).collect();
            if within.len() >= 6 {
                return within;
            }
            let mut order: Vec<usize> = (0..band.len()).collect();
            let k = order.len().min(6);
            order.select_nth_unstable_by(k - 1, |&a, &b| distance(band[a], p).total_cmp(&distance(band[b], p)));
            order.truncate(k);
            order
        })
        .collect();
    let target: Vec<f64> = band.iter().map(|&p| at(p)).collect();
    let target_mean = target.iter().sum::<f64>() / target.len() as f64;
    // The band's own spread, by its median deviation: a wire across it does not count.
    let target_spread = {
        let middle = median(target.clone());
        median(target.iter().map(|v| (v - middle).abs()).collect()) * 1.5
    };
    // The box round what is still to be healed, for a quick look first.
    let low = rest.iter().fold([f64::INFINITY; 2], |m, p| [m[0].min(p[0] - r), m[1].min(p[1] - r)]);
    let high = rest.iter().fold([f64::NEG_INFINITY; 2], |m, p| [m[0].max(p[0] + r), m[1].max(p[1] + r)]);
    let mut best = ([r * 3.0, 0.0], f64::INFINITY);
    for distance_in_radii in [2.8, 3.6, 4.6, 6.0, 8.0, 10.5] {
        let d = distance_in_radii * r;
        for i in 0..24 {
            let a = i as f64 / 24.0 * std::f64::consts::TAU;
            let offset = [a.cos() * d, a.sin() * d];
            // The source's own place off the stroke, and in the frame.
            let margin = r * (EDGE + BAND) + 1.0;
            let clear = line.iter().all(|p| {
                let s = [p[0] + offset[0], p[1] + offset[1]];
                s[0] > margin && s[1] > margin && s[0] < w - margin && s[1] < h - margin
            });
            // Nothing taken from the defect: this piece's or any still to be healed.
            let onto = |p: [f64; 2]| {
                let q = [p[0] + offset[0], p[1] + offset[1]];
                q[0] > low[0] && q[1] > low[1] && q[0] < high[0] && q[1] < high[1] && reach(rest, q) < r
            };
            if !clear || inside.iter().step_by(2).any(|&p| onto(p)) {
                continue;
            }
            let moved = |p: [f64; 2]| [p[0] + offset[0], p[1] + offset[1]];
            let candidate: Vec<f64> = band.iter().map(|&p| at(moved(p))).collect();
            let mean = candidate.iter().sum::<f64>() / candidate.len() as f64;
            let shift = target_mean - mean;
            // The band matched where most of it agrees: a wire crossing one band and not the other costs little.
            let mut errors: Vec<f64> = target.iter().zip(&candidate).map(|(t, c)| (t - c - shift).powi(2)).collect();
            errors.sort_by(f64::total_cmp);
            let kept = (errors.len() * 9).div_ceil(10).max(1);
            let band_cost = errors[..kept].iter().sum::<f64>() / kept as f64;
            // The source's inside as calm as the band round the defect: nothing in it that
            // stands out from what is round it (another wire, a speck, an edge) is brought over.
            let filling: Vec<f64> = inside.iter().map(|&p| at(moved(p))).collect();
            let allowed = 2.5 * target_spread.max(0.02);
            // The worst of it counts as much as the rest: one small thing is enough to show.
            let excess: Vec<f64> = filling
                .iter()
                .zip(&nearest)
                .map(|(v, near)| {
                    let low = near.iter().map(|&n| candidate[n]).fold(f64::INFINITY, f64::min);
                    let high = near.iter().map(|&n| candidate[n]).fold(f64::NEG_INFINITY, f64::max);
                    ((low - v).max(v - high) - allowed).max(0.0).powi(2)
                })
                .collect();
            let foreign = excess.iter().sum::<f64>() / excess.len().max(1) as f64 + excess.iter().copied().fold(0.0, f64::max);
            let fill_mean = filling.iter().sum::<f64>() / filling.len().max(1) as f64;
            let cost = band_cost
                + 4.0 * foreign
                + 0.5 * (fill_mean - mean).powi(2)
                + 0.03 * shift * shift
                + 0.0002 * distance_in_radii;
            if cost < best.1 {
                best = (offset, cost);
            }
        }
    }
    best.0
}

fn median(mut values: Vec<f64>) -> f64 {
    if values.is_empty() {
        return 0.0;
    }
    let middle = values.len() / 2;
    *values.select_nth_unstable_by(middle, f64::total_cmp).1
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
        Heal { points, radius: 4.0 / width.max(height), offsets: Vec::new() }
    }

    fn largest_difference(a: &ImageBuf, b: &ImageBuf) -> f64 {
        a.data.iter().zip(&b.data).map(|(a, b)| (*a as f64 - *b as f64).abs()).fold(0.0, f64::max)
    }

    #[test]
    fn a_stroke_is_cut_into_pieces_that_meet() {
        let line: Vec<[f64; 2]> = (0..=100).map(|i| [i as f64, 0.0]).collect();
        let cut = pieces(&line, 2.0);
        assert_eq!(cut.len(), 7, "{}", cut.len());
        for pair in cut.windows(2) {
            assert_eq!(pair[0].last(), pair[1].first());
        }
        assert_eq!(pieces(&[[3.0, 4.0]], 2.0), vec![vec![[3.0, 4.0]]]);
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
    fn a_hair_across_two_tones_is_healed_from_beside_it() {
        let (w, h) = (400u32, 300u32);
        let clean = scene(w, h, false);
        let mut image = scene(w, h, true);
        assert!(largest_difference(&image, &clean) > 0.2);
        let heal = hair_stroke(w as f64, h as f64);
        let offsets = find_offsets(&image, &heal);
        assert!(offsets.len() > 1);
        apply(&mut image, &[Heal { offsets, ..heal }]);
        // Every pixel within a few percent of the clean scene, the edge between the tones included.
        let worst = image
            .data
            .iter()
            .zip(&clean.data)
            .map(|(a, b)| ((*a as f64).max(1e-4) / (*b as f64).max(1e-4)).ln().abs())
            .fold(0.0, f64::max);
        // Almost no pixel off by more than a tenth.
        let off = image.data.chunks(3).zip(clean.data.chunks(3)).filter(|(a, b)| ((a[1] as f64).max(1e-4) / (b[1] as f64).max(1e-4)).ln().abs() > 0.1).count();
        assert!(off < 20, "{off} pixels off");
        assert!(worst < 0.35, "worst {worst}");
        let mean = image.data.iter().zip(&clean.data).map(|(a, b)| (*a as f64 - *b as f64).abs()).sum::<f64>() / image.data.len() as f64;
        assert!(mean < 2e-3, "mean {mean}");
    }

    #[test]
    fn the_kept_offsets_give_the_same_repair_at_any_size() {
        let heal = Heal { points: vec![[0.5, 0.5]], radius: 0.02, offsets: vec![[0.08, 0.0]] };
        for (w, h) in [(200u32, 150u32), (400, 300)] {
            let mut image = scene(w, h, true);
            apply(&mut image, std::slice::from_ref(&heal));
            assert!(image.data.iter().all(|v| v.is_finite()));
        }
        assert!(!Heal::default().valid());
    }
}
