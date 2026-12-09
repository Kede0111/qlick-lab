//! Qlick Lab: the healing brush, before the film.
//!
//! The printer paints over a defect (a speck, a hair, a wire, a stain) and it
//! is gone: no source to choose. What was painted is rebuilt from the
//! photograph round it, as an image completion does:
//!
//! 1. **The fill.** Every small square (7 × 7) touching the painted place is
//!    matched to the square of the photograph, outside the place and near
//!    it, that looks most like it: a nearest-neighbour field found by
//!    random search and propagation between neighbours (Barnes, Shechtman,
//!    Finkelstein and Goldman, *PatchMatch*, 2009). Each painted pixel is
//!    then the weighted mean of what the squares covering it bring, and the
//!    two steps alternate (Wexler, Shechtman and Irani, 2007), from a
//!    coarse copy of the place to the full one, so large shapes settle
//!    first and the grain and detail come last, from the photograph itself.
//! 2. **The light.** What the fill brings may not sit at the level round it
//!    (a sky lighter on one side). The difference along the place's edge,
//!    in log light per colour, is carried smoothly across it: the membrane
//!    of a gradient-domain (Poisson) blend (Pérez, Gangnet and Blake, 2003),
//!    so the repair keeps its own detail and meets its surroundings with no
//!    edge.
//!
//! The field found is kept for each stroke and size of image, so a stroke
//! is searched for once; afterwards each render only gathers and blends.
//!
//! Positions are fractions of the frame's width and height from its top
//! left, before the crop and the turns; the radius a fraction of its long side.

use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use spektrafilm_math::image::ImageBuf;
use spektrafilm_math::precision::from_f64;
use std::collections::HashMap;
use std::sync::{Arc, Mutex, OnceLock};

/// The widest brush, as a fraction of the long side.
pub const MAX_RADIUS: f64 = 0.08;
/// The squares compared: 7 × 7 pixels.
const P: i64 = 3;
/// The painted place grows by this many pixels, so its border is clean.
const GROW: f64 = 1.5;
/// How far round the place its squares are looked for, in radii (and at least `NEAR_MIN` pixels).
const NEAR: f64 = 6.0;
const NEAR_MIN: f64 = 40.0;

/// One stroke of the healing brush.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Heal {
    /// The dabs' centres, as fractions of the frame's width and height.
    pub points: Vec<[f64; 2]>,
    /// The brush's radius, as a fraction of the long side.
    pub radius: f64,
}

impl Default for Heal {
    fn default() -> Self {
        Self { points: Vec::new(), radius: 0.01 }
    }
}

impl Heal {
    pub fn valid(&self) -> bool {
        !self.points.is_empty()
            && self.points.iter().all(|p| p[0].is_finite() && p[1].is_finite())
            && self.radius.is_finite()
            && self.radius > 0.0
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
        let long = fw.max(fh);
        let r = (heal.radius.min(MAX_RADIUS) * long).max(1.0);
        let mut line: Vec<[f64; 2]> = Vec::new();
        for p in &heal.points {
            let p = [p[0] * fw, p[1] * fh];
            if line.last().is_none_or(|q| distance(*q, p) > r * 0.2) {
                line.push(p);
            }
        }
        if let (Some(last), Some(p)) = (line.last().copied(), heal.points.last()) {
            let p = [p[0] * fw, p[1] * fh];
            if distance(last, p) > 1e-6 {
                line.push(p);
            }
        }
        let pad = r + GROW + (NEAR * r).max(NEAR_MIN) + P as f64 + 2.0;
        let (mut a, mut b) = ([f64::INFINITY; 2], [f64::NEG_INFINITY; 2]);
        for p in &line {
            a = [a[0].min(p[0] - pad), a[1].min(p[1] - pad)];
            b = [b[0].max(p[0] + pad), b[1].max(p[1] + pad)];
        }
        let x0 = a[0].floor().max(0.0) as usize;
        let y0 = a[1].floor().max(0.0) as usize;
        let x1 = (b[0].ceil().max(0.0) as usize).min(width);
        let y1 = (b[1].ceil().max(0.0) as usize).min(height);
        if x1 <= x0 + 2 * P as usize + 4 || y1 <= y0 + 2 * P as usize + 4 {
            return None;
        }
        let (w, h) = (x1 - x0, y1 - y0);
        let near = (0..w * h)
            .into_par_iter()
            .map(|k| reach(&line, [(x0 + k % w) as f64 + 0.5, (y0 + k / w) as f64 + 0.5]) as f32)
            .collect();
        Some(Self { x0, y0, w, h, r, near })
    }
    /// What is rebuilt.
    fn hole(&self) -> Vec<bool> {
        let limit = (self.r + GROW) as f32;
        self.near.iter().map(|&d| d <= limit).collect()
    }
}

/// A level of the work: its size, its values (gamma-encoded, for comparing), what is rebuilt,
/// and the squares a fill may be taken from.
struct Level {
    w: usize,
    h: usize,
    val: Vec<[f32; 3]>,
    hole: Vec<bool>,
    /// Pixels whose square touches the hole: those given a match.
    active: Vec<u32>,
    /// Centres whose whole square is clean and inside: where matches come from.
    sources: Vec<u32>,
    usable: Vec<bool>,
}

impl Level {
    fn new(w: usize, h: usize, val: Vec<[f32; 3]>, hole: Vec<bool>) -> Self {
        // The hole grown by a square's half: a centre outside it has a clean square.
        let grown = dilate(&hole, w, h, P as usize);
        let p = P as usize;
        let mut usable = vec![false; w * h];
        let mut sources = Vec::new();
        let mut active = Vec::new();
        for y in 0..h {
            for x in 0..w {
                let k = y * w + x;
                if grown[k] {
                    active.push(k as u32);
                } else if x >= p && y >= p && x + p < w && y + p < h {
                    usable[k] = true;
                    sources.push(k as u32);
                }
            }
        }
        Self { w, h, val, hole, active, sources, usable }
    }

    /// The squares' difference at centres `a` and `b`, given up past `limit`.
    fn cost(&self, a: usize, b: usize, limit: f32) -> f32 {
        let (w, h) = (self.w as i64, self.h as i64);
        let (ax, ay) = ((a % self.w) as i64, (a / self.w) as i64);
        let (bx, by) = ((b % self.w) as i64, (b / self.w) as i64);
        let mut sum = 0.0f32;
        for dy in -P..=P {
            let (ty, sy) = (ay + dy, by + dy);
            if ty < 0 || ty >= h {
                continue;
            }
            for dx in -P..=P {
                let tx = ax + dx;
                if tx < 0 || tx >= w {
                    continue;
                }
                let t = self.val[(ty * w + tx) as usize];
                let s = self.val[(sy * w + bx + dx) as usize];
                sum += (t[0] - s[0]).powi(2) + (t[1] - s[1]).powi(2) + (t[2] - s[2]).powi(2);
            }
            if sum > limit {
                return sum;
            }
        }
        sum
    }
}

/// `mask` grown by `by` pixels (a square), in two passes.
fn dilate(mask: &[bool], w: usize, h: usize, by: usize) -> Vec<bool> {
    let mut across = vec![false; w * h];
    for y in 0..h {
        let row = &mask[y * w..(y + 1) * w];
        let mut last: Option<usize> = None;
        let mut next = vec![usize::MAX; w];
        for x in (0..w).rev() {
            if row[x] {
                last = Some(x);
            }
            next[x] = last.unwrap_or(usize::MAX);
        }
        let mut before: Option<usize> = None;
        for x in 0..w {
            if row[x] {
                before = Some(x);
            }
            let near_before = before.is_some_and(|b| x - b <= by);
            let near_after = next[x] != usize::MAX && next[x] - x <= by;
            across[y * w + x] = near_before || near_after;
        }
    }
    let mut out = vec![false; w * h];
    for x in 0..w {
        let mut before: Option<usize> = None;
        let mut next = vec![usize::MAX; h];
        let mut last: Option<usize> = None;
        for y in (0..h).rev() {
            if across[y * w + x] {
                last = Some(y);
            }
            next[y] = last.unwrap_or(usize::MAX);
        }
        for y in 0..h {
            if across[y * w + x] {
                before = Some(y);
            }
            out[y * w + x] = before.is_some_and(|b| y - b <= by) || (next[y] != usize::MAX && next[y] - y <= by);
        }
    }
    out
}

/// A small, steady random source.
struct Dice(u64);
impl Dice {
    fn next(&mut self) -> u64 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        self.0
    }
    fn below(&mut self, n: usize) -> usize {
        (self.next() % n.max(1) as u64) as usize
    }
    fn within(&mut self, radius: i64) -> i64 {
        (self.next() % (2 * radius as u64 + 1)) as i64 - radius
    }
}

/// The matches: for each active pixel, the centre of the square it is taken from, and how far off it is.
struct Field {
    from: Vec<u32>,
    cost: Vec<f32>,
}

impl Field {
    fn random(level: &Level, dice: &mut Dice) -> Self {
        let n = level.w * level.h;
        let mut from = vec![0u32; n];
        let mut cost = vec![f32::INFINITY; n];
        for &a in &level.active {
            let b = level.sources[dice.below(level.sources.len())] as usize;
            from[a as usize] = b as u32;
            cost[a as usize] = level.cost(a as usize, b, f32::INFINITY);
        }
        Self { from, cost }
    }

    /// The coarser level's matches, doubled, as a start.
    fn finer(coarse: &Field, small: &Level, level: &Level, dice: &mut Dice) -> Self {
        let n = level.w * level.h;
        let mut from = vec![0u32; n];
        let mut cost = vec![f32::INFINITY; n];
        for &a in &level.active {
            let a = a as usize;
            let (x, y) = (a % level.w, a / level.w);
            let (px, py) = ((x / 2).min(small.w - 1), (y / 2).min(small.h - 1));
            let parent = py * small.w + px;
            let b = coarse.from[parent] as usize;
            let (bx, by) = ((b % small.w) * 2 + x % 2, (b / small.w) * 2 + y % 2);
            let guess = if bx < level.w && by < level.h { by * level.w + bx } else { usize::MAX };
            let b = if guess != usize::MAX && level.usable[guess] {
                guess
            } else {
                level.sources[dice.below(level.sources.len())] as usize
            };
            from[a] = b as u32;
            cost[a] = level.cost(a, b, f32::INFINITY);
        }
        Self { from, cost }
    }

    /// The costs again, the values having changed.
    fn refresh(&mut self, level: &Level) {
        let costs: Vec<(usize, f32)> = level
            .active
            .par_iter()
            .map(|&a| (a as usize, level.cost(a as usize, self.from[a as usize] as usize, f32::INFINITY)))
            .collect();
        for (a, c) in costs {
            self.cost[a] = c;
        }
    }

    /// One pass of propagation and random search, in bands of rows worked side by side;
    /// `forward` alternates the order so good matches spread both ways.
    fn improve(&mut self, level: &Level, forward: bool, seed: u64) {
        let w = level.w as i64;
        let reach = level.w.max(level.h) as i64;
        let band_rows = 8usize;
        let bands: Vec<Vec<u32>> = {
            let mut bands: Vec<Vec<u32>> = vec![Vec::new(); level.h.div_ceil(band_rows)];
            for &a in &level.active {
                bands[a as usize / level.w / band_rows].push(a);
            }
            bands
        };
        let before_from = &self.from;
        let before_cost = &self.cost;
        let found: Vec<Vec<(u32, u32, f32)>> = bands
            .par_iter()
            .enumerate()
            .map(|(i, band)| {
                let mut dice = Dice(seed ^ (i as u64 + 1).wrapping_mul(0x9E37_79B9_7F4A_7C15) | 1);
                let mut local: HashMap<u32, (u32, f32)> = HashMap::with_capacity(band.len());
                let order: Box<dyn Iterator<Item = &u32>> = if forward { Box::new(band.iter()) } else { Box::new(band.iter().rev()) };
                let step: i64 = if forward { -1 } else { 1 };
                for &a in order {
                    let ai = a as usize;
                    let (mut best, mut best_cost) = local.get(&a).copied().unwrap_or((before_from[ai], before_cost[ai]));
                    let (ax, ay) = (ai as i64 % w, ai as i64 / w);
                    let try_at = |b: i64, best: &mut u32, best_cost: &mut f32| {
                        if b < 0 || b as usize >= level.usable.len() || !level.usable[b as usize] || b as u32 == *best {
                            return;
                        }
                        let c = level.cost(ai, b as usize, *best_cost);
                        if c < *best_cost {
                            *best = b as u32;
                            *best_cost = c;
                        }
                    };
                    // Propagation: a neighbour's match, moved by as much.
                    for (nx, ny) in [(ax + step, ay), (ax, ay + step)] {
                        if nx < 0 || ny < 0 || nx >= w || ny >= level.h as i64 {
                            continue;
                        }
                        let n = (ny * w + nx) as u32;
                        let from = local.get(&n).map(|m| m.0).unwrap_or(before_from[n as usize]) as i64;
                        let (fx, fy) = (from % w - (nx - ax), from / w - (ny - ay));
                        if fx >= 0 && fx < w && fy >= 0 && fy < level.h as i64 {
                            try_at(fy * w + fx, &mut best, &mut best_cost);
                        }
                    }
                    // Random search round the best, each time half as far.
                    let mut radius = reach;
                    while radius >= 1 {
                        let (bx, by) = (best as i64 % w + dice.within(radius), best as i64 / w + dice.within(radius));
                        if bx >= 0 && bx < w && by >= 0 && by < level.h as i64 {
                            try_at(by * w + bx, &mut best, &mut best_cost);
                        }
                        radius /= 2;
                    }
                    local.insert(a, (best, best_cost));
                }
                local.into_iter().map(|(a, (b, c))| (a, b, c)).collect()
            })
            .collect();
        for band in found {
            for (a, b, c) in band {
                self.from[a as usize] = b;
                self.cost[a as usize] = c;
            }
        }
    }

    /// How much each square's say counts: the closer its match, the more.
    fn weights(&self, level: &Level) -> Vec<f32> {
        let mut costs: Vec<f32> = level.active.iter().map(|&a| self.cost[a as usize]).filter(|c| c.is_finite()).collect();
        let scale = if costs.is_empty() {
            1.0
        } else {
            let m = costs.len() * 3 / 4;
            costs.select_nth_unstable_by(m, f32::total_cmp).1.max(1e-6)
        };
        let mut out = vec![0.0f32; level.w * level.h];
        for &a in &level.active {
            out[a as usize] = (-self.cost[a as usize] / scale).exp().max(1e-4);
        }
        out
    }

    /// Each pixel of `targets` as the weighted mean of what the squares covering it bring from `values`.
    fn gather(&self, level: &Level, weights: &[f32], values: &[[f32; 3]], targets: &[u32]) -> Vec<(u32, [f32; 3])> {
        let (w, h) = (level.w as i64, level.h as i64);
        targets
            .par_iter()
            .filter_map(|&t| {
                let (tx, ty) = (t as i64 % w, t as i64 / w);
                let (mut sum, mut total) = ([0.0f32; 3], 0.0f32);
                for dy in -P..=P {
                    for dx in -P..=P {
                        let (ax, ay) = (tx + dx, ty + dy);
                        if ax < 0 || ay < 0 || ax >= w || ay >= h {
                            continue;
                        }
                        let a = (ay * w + ax) as usize;
                        let weight = weights[a];
                        if weight <= 0.0 {
                            continue;
                        }
                        let b = self.from[a] as i64;
                        let (sx, sy) = (b % w - dx, b / w - dy);
                        let s = values[(sy * w + sx) as usize];
                        for c in 0..3 {
                            sum[c] += s[c] * weight;
                        }
                        total += weight;
                    }
                }
                (total > 0.0).then(|| (t, sum.map(|v| v / total)))
            })
            .collect()
    }

    /// The hole's values from the matches.
    fn vote(&self, level: &mut Level) {
        let weights = self.weights(level);
        let holes: Vec<u32> = (0..level.w * level.h).filter(|&k| level.hole[k]).map(|k| k as u32).collect();
        for (t, v) in self.gather(level, &weights, &level.val, &holes) {
            level.val[t as usize] = v;
        }
    }
}

/// `level` halved: values the mean of the clean pixels below, a hole wherever one is.
fn halve(level: &Level) -> Level {
    let (w, h) = (level.w.div_ceil(2), level.h.div_ceil(2));
    let mut val = vec![[0.0f32; 3]; w * h];
    let mut hole = vec![false; w * h];
    for y in 0..h {
        for x in 0..w {
            let (mut sum, mut n) = ([0.0f32; 3], 0.0f32);
            for (i, j) in [(0, 0), (1, 0), (0, 1), (1, 1)] {
                let (fx, fy) = (x * 2 + i, y * 2 + j);
                if fx >= level.w || fy >= level.h {
                    continue;
                }
                let k = fy * level.w + fx;
                if level.hole[k] {
                    hole[y * w + x] = true;
                } else {
                    for c in 0..3 {
                        sum[c] += level.val[k][c];
                    }
                    n += 1.0;
                }
            }
            if n > 0.0 {
                val[y * w + x] = sum.map(|s| s / n);
            }
        }
    }
    Level::new(w, h, val, hole)
}

/// The hole's values at the coarsest level, before any match: filled smoothly from round it.
fn smooth_fill(level: &mut Level) {
    let mut known: Vec<f32> = level.hole.iter().map(|&h| if h { 0.0 } else { 1.0 }).collect();
    let mut values = level.val.clone();
    robust_fill(&mut values, &mut known, level.w, level.h, 2, &[0.3, 0.15]);
    level.val = values;
}

/// Which pixels just outside the place (between `inner` and `outer` from the stroke) hold its
/// edge: those close to the median of the edge near them. Everything farther out holds too.
fn ring_keep(values: &[[f32; 3]], near: &[f32], inner: f32, outer: f32, w: usize, h: usize, cell: usize) -> Vec<f32> {
    let luma = |k: usize| (values[k][0] + values[k][1] + values[k][2]) / 3.0;
    let (cw, ch) = (w.div_ceil(cell), h.div_ceil(cell));
    let mut bins: Vec<Vec<f32>> = vec![Vec::new(); cw * ch];
    for k in 0..w * h {
        if near[k] > inner && near[k] <= outer {
            bins[(k / w / cell) * cw + (k % w) / cell].push(luma(k));
        }
    }
    let median = |v: &mut Vec<f32>| -> f32 {
        let m = v.len() / 2;
        *v.select_nth_unstable_by(m, f32::total_cmp).1
    };
    let mut middle = vec![(0.0f32, 0.0f32); cw * ch];
    for by in 0..ch {
        for bx in 0..cw {
            if bins[by * cw + bx].is_empty() {
                continue;
            }
            let mut v: Vec<f32> = Vec::new();
            for y in by.saturating_sub(1)..(by + 2).min(ch) {
                for x in bx.saturating_sub(1)..(bx + 2).min(cw) {
                    v.extend_from_slice(&bins[y * cw + x]);
                }
            }
            let m = median(&mut v);
            let mut spread: Vec<f32> = v.iter().map(|x| (x - m).abs()).collect();
            middle[by * cw + bx] = (m, median(&mut spread));
        }
    }
    (0..w * h)
        .map(|k| {
            if near[k] <= inner {
                0.0
            } else if near[k] > outer {
                1.0
            } else {
                let (m, spread) = middle[(k / w / cell) * cw + (k % w) / cell];
                if (luma(k) - m).abs() <= (3.0 * spread).max(0.03) { 1.0 } else { 0.0 }
            }
        })
        .collect()
}

/// Fills where `known` is 0 from where it is 1, leaving out, round after round, what stands
/// far from the smooth fill (a wire or a branch beside the place would darken it).
fn robust_fill(values: &mut [[f32; 3]], known: &mut [f32], w: usize, h: usize, scale: usize, limits: &[f32]) {
    let original = values.to_vec();
    for &limit in limits {
        let mut estimate = original.clone();
        pull_push(&mut estimate, known, w, h);
        let estimate = blur(&estimate, w, h, scale);
        for k in 0..w * h {
            if known[k] > 0.0 && (0..3).any(|c| (original[k][c] - estimate[k][c]).abs() > limit) {
                known[k] = 0.0;
            }
        }
    }
    values.copy_from_slice(&original);
    pull_push(values, known, w, h);
}

/// The field for a place: found coarse to fine.
fn complete(val: Vec<[f32; 3]>, hole: Vec<bool>, w: usize, h: usize, r: f64, seed: u64) -> Option<(Level, Field)> {
    let mut levels = vec![Level::new(w, h, val, hole)];
    // Down until the place is a few pixels across, while there is room for squares round it.
    let mut thickness = r + GROW;
    while thickness > 3.0 {
        let last = levels.last().unwrap();
        if last.w < 8 * P as usize || last.h < 8 * P as usize {
            break;
        }
        let next = halve(last);
        if next.sources.len() < 16 {
            break;
        }
        levels.push(next);
        thickness /= 2.0;
    }
    if levels.iter().any(|l| l.sources.is_empty()) {
        return None;
    }
    let mut dice = Dice(seed | 1);
    let top = levels.len() - 1;
    smooth_fill(&mut levels[top]);
    let mut field = Field::random(&levels[top], &mut dice);
    for l in (0..levels.len()).rev() {
        if l < top {
            let (below, above) = levels.split_at_mut(l + 1);
            field = Field::finer(&field, &above[0], &below[l], &mut dice);
            field.vote(&mut below[l]);
            field.refresh(&below[l]);
        }
        // More rounds where it is cheap, fewer at full size.
        let rounds = if l == 0 { 2 } else if l == top { 6 } else { 4 };
        let level = &mut levels[l];
        for round in 0..rounds {
            for pass in 0..2 {
                field.improve(level, (round + pass) % 2 == 0, dice.next());
            }
            field.vote(level);
            field.refresh(level);
        }
    }
    let finest = levels.swap_remove(0);
    Some((finest, field))
}

/// What is kept of a stroke once searched: its place and its matches.
struct Found {
    place: Place,
    level: Level,
    field: Field,
    /// What the first render worked out, for each pixel mended. It holds in log light, so
    /// a new exposure or colour of the same photograph does not change it.
    plan: OnceLock<Vec<Step>>,
}

/// One pixel mended: where, from where (both in the place's box), the light it is brought
/// to (log, per colour), and how much of it replaces what was there.
struct Step {
    to: u32,
    from: u32,
    light: [f32; 3],
    weight: f32,
}

type Cache = Mutex<(HashMap<u64, Arc<Found>>, Vec<u64>)>;
fn cache() -> &'static Cache {
    static CACHE: OnceLock<Cache> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new((HashMap::new(), Vec::new())))
}
const KEPT: usize = 48;

fn gamma(v: f64) -> f32 {
    v.max(0.0).powf(1.0 / 2.2) as f32
}

/// The stroke, the image's size, and the lay of the light round the place (which of two
/// pixels is lighter, at fixed pairs): the same stroke on the same photograph at the same
/// size finds its matches again, whatever the exposure or the colour.
fn key(heal: &Heal, image: &ImageBuf, place: &Place) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    for p in &heal.points {
        p[0].to_bits().hash(&mut hasher);
        p[1].to_bits().hash(&mut hasher);
    }
    heal.radius.to_bits().hash(&mut hasher);
    (image.width, image.height).hash(&mut hasher);
    let iw = image.width as usize;
    let luma = |k: usize| {
        let (x, y) = (place.x0 + k % place.w, place.y0 + k / place.w);
        let p = (y * iw + x) * 3;
        0.3 * image.data[p] as f64 + 0.6 * image.data[p + 1] as f64 + 0.1 * image.data[p + 2] as f64
    };
    let n = place.w * place.h;
    let mut bits = 0u64;
    let mut dice = Dice(0x5EED_1AB5);
    for i in 0..64 {
        let (a, b) = (dice.below(n), dice.below(n));
        if luma(a) > luma(b) {
            bits |= 1 << i;
        }
    }
    bits.hash(&mut hasher);
    hasher.finish()
}

/// Heals every stroke in `image`, a linear RGB frame, one after the other.
pub fn apply(image: &mut ImageBuf, heals: &[Heal]) {
    if image.width < 16 || image.height < 16 {
        return;
    }
    for heal in heals.iter().filter(|h| h.valid()) {
        let Some(place) = Place::of(heal, image.width as usize, image.height as usize) else { continue };
        let id = key(heal, image, &place);
        let known = cache().lock().ok().and_then(|c| c.0.get(&id).cloned());
        let found = match known {
            Some(found) => found,
            None => {
                let Some(found) = search(image, heal, place) else { continue };
                let found = Arc::new(found);
                if let Ok(mut c) = cache().lock() {
                    c.0.insert(id, found.clone());
                    c.1.push(id);
                    if c.1.len() > KEPT {
                        let old = c.1.remove(0);
                        c.0.remove(&old);
                    }
                }
                found
            }
        };
        mend(image, &found);
    }
}

/// The matches for one stroke.
fn search(image: &ImageBuf, heal: &Heal, place: Place) -> Option<Found> {
    let iw = image.width as usize;
    let val: Vec<[f32; 3]> = (0..place.w * place.h)
        .map(|k| {
            let p = ((place.y0 + k / place.w) * iw + place.x0 + k % place.w) * 3;
            [gamma(image.data[p] as f64), gamma(image.data[p + 1] as f64), gamma(image.data[p + 2] as f64)]
        })
        .collect();
    let hole = place.hole();
    let seed = heal.points.iter().fold(0x51A7_u64, |s, p| s.rotate_left(7) ^ p[0].to_bits() ^ p[1].to_bits().rotate_left(29));
    let (level, field) = complete(val, hole, place.w, place.h, place.r, seed)?;
    Some(Found { place, level, field, plan: OnceLock::new() })
}

/// Rebuilds the place from its matches on the image as it is now, and blends it in.
fn mend(image: &mut ImageBuf, found: &Found) {
    let place = &found.place;
    let plan = found.plan.get_or_init(|| plan(image, found));
    let iw = image.width as usize;
    let at = |k: usize| ((place.y0 + k / place.w) * iw + place.x0 + k % place.w) * 3;
    let fills: Vec<[f32; 3]> = plan
        .iter()
        .map(|step| {
            let (p, q) = (at(step.to as usize), at(step.from as usize));
            [0, 1, 2].map(|c| {
                let original = (image.data[p + c] as f32).max(0.0);
                let mended = (image.data[q + c] as f32).max(0.0) * step.light[c].exp();
                original + (mended - original) * step.weight
            })
        })
        .collect();
    for (step, fill) in plan.iter().zip(fills) {
        let p = at(step.to as usize);
        for c in 0..3 {
            image.data[p + c] = from_f64(fill[c] as f64);
        }
    }
}

/// Works out how each pixel of the place is mended, on the image as it is at the first render.
fn plan(image: &ImageBuf, found: &Found) -> Vec<Step> {
    let Found { place, level, field, .. } = found;
    let iw = image.width as usize;
    let (w, h) = (place.w, place.h);
    let at = |k: usize| ((place.y0 + k / w) * iw + place.x0 + k % w) * 3;
    // The linear light of the box, now (the exposure may have changed since the search).
    let linear: Vec<[f32; 3]> = (0..w * h)
        .map(|k| {
            let p = at(k);
            [image.data[p] as f32, image.data[p + 1] as f32, image.data[p + 2] as f32].map(|v| v.max(0.0))
        })
        .collect();
    // The fill, and a ring just outside the place where fill and photograph are compared.
    let grow = (place.r + GROW) as f32;
    let ring_out = grow + 2.0;
    let targets: Vec<u32> = (0..w * h).filter(|&k| place.near[k] <= ring_out).map(|k| k as u32).collect();
    // Each pixel from its own match, not a mean of the squares over it: a mean would smooth
    // away the grain and fine detail the photograph has round the place.
    let mut active = vec![false; w * h];
    for &a in &level.active {
        active[a as usize] = true;
    }
    let filled: HashMap<u32, [f32; 3]> = targets
        .iter()
        .filter(|&&t| active[t as usize])
        .map(|&t| (t, linear[field.from[t as usize] as usize]))
        .collect();
    // Light: the log difference on the ring, carried smoothly across the place.
    let log = |v: f32| (v.max(0.0) + 1e-5).ln();
    let mut light = vec![[0.0f32; 3]; w * h];
    let mut known = vec![0.0f32; w * h];
    for (&t, f) in &filled {
        let k = t as usize;
        let d = place.near[k];
        if d > grow && d <= ring_out {
            for c in 0..3 {
                light[k][c] = log(linear[k][c]) - log(f[c]);
            }
            known[k] = 1.0;
        }
    }
    // A ring pixel far from its neighbours (the defect reaching past the brush) sets nothing.
    let ring: Vec<usize> = (0..w * h).filter(|&k| known[k] > 0.0).collect();
    if ring.is_empty() {
        return Vec::new();
    }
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
    // The fill's broad light and colour drift where it came from (a sky bluer here, paler there):
    // below the brush's scale the place takes them from round it, smoothly, and keeps only
    // the fill's detail; never by more than a little, so an edge crossing the place stays put.
    let mut composite: Vec<[f32; 3]> = linear.iter().map(|v| v.map(log)).collect();
    let around = composite.clone();
    for (&t, f) in &filled {
        let k = t as usize;
        if place.near[k] <= grow {
            composite[k] = [0, 1, 2].map(|c| log(f[c]) + light[k][c]);
        }
    }
    let scale = (place.r * 0.75).max(2.0) as usize;
    // Across the place, the light round it as a membrane held at its edge, leaving out what
    // stands out of the edge (a wire running on past the brush, a branch beside it).
    let edge = grow + 3.0;
    let held = ring_keep(&around, &place.near, grow, edge, w, h, (place.r as usize).max(6));
    let mut broad_round = around;
    pull_push(&mut broad_round, &held, w, h);
    relax(&mut broad_round, &held, &place.near, edge, w, h);
    let outside: Vec<f32> = (0..w * h).map(|k| if place.near[k] <= grow { 0.0 } else { 1.0 }).collect();
    // The fill's broad light from the fill alone, so what is round it does not water it down.
    let inside: Vec<[f32; 3]> = outside.iter().map(|&o| [1.0 - o; 3]).collect();
    let masked: Vec<[f32; 3]> = composite.iter().zip(&inside).map(|(v, m)| [v[0] * m[0], v[1] * m[0], v[2] * m[0]]).collect();
    let (sum, count) = (blur(&masked, w, h, scale), blur(&inside, w, h, scale));
    let broad_fill: Vec<[f32; 3]> = sum.iter().zip(&count).map(|(s, n)| s.map(|v| v / n[0].max(1e-6))).collect();
    // In: the fill brought to the light round it; a pixel's width of soft edge.
    let inner = (place.r + GROW - 1.0) as f32;
    let mut steps: Vec<Step> = filled
        .keys()
        .filter(|&&t| place.near[t as usize] <= grow)
        .map(|&t| {
            let k = t as usize;
            let d = place.near[k];
            Step {
                to: t,
                from: field.from[k],
                light: [0, 1, 2].map(|c| light[k][c] + drift(broad_round[k][c] - broad_fill[k][c])),
                weight: if d <= inner { 1.0 } else { 1.0 - (d - inner) / (grow - inner) },
            }
        })
        .collect();
    steps.sort_by_key(|s| s.to);
    steps
}

/// The most the place's broad light is moved toward what is round it, in log light.
const DRIFT: f32 = 0.12;

/// How much of a broad difference is drift: all of a small one; none of a large one, which is
/// the shape of the photograph (an edge crossing the place), not its light.
fn drift(difference: f32) -> f32 {
    difference * (2.0 - difference.abs() / DRIFT).clamp(0.0, 1.0)
}

/// `values` blurred by a box of `radius` twice (near a Gaussian).
fn blur(values: &[[f32; 3]], w: usize, h: usize, radius: usize) -> Vec<[f32; 3]> {
    let pass = |src: &[[f32; 3]], horizontal: bool| -> Vec<[f32; 3]> {
        let (outer, inner) = if horizontal { (h, w) } else { (w, h) };
        let index = |o: usize, i: usize| if horizontal { o * w + i } else { i * w + o };
        let mut out = vec![[0.0f32; 3]; w * h];
        for o in 0..outer {
            let mut prefix = vec![[0.0f64; 3]; inner + 1];
            for i in 0..inner {
                for c in 0..3 {
                    prefix[i + 1][c] = prefix[i][c] + src[index(o, i)][c] as f64;
                }
            }
            for i in 0..inner {
                let (a, b) = (i.saturating_sub(radius), (i + radius + 1).min(inner));
                for c in 0..3 {
                    out[index(o, i)][c] = ((prefix[b][c] - prefix[a][c]) / (b - a) as f64) as f32;
                }
            }
        }
        out
    };
    let mut v = values.to_vec();
    for _ in 0..2 {
        v = pass(&v, true);
        v = pass(&v, false);
    }
    v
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
        Heal { points, radius: 4.0 / width.max(height) }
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
    fn dilate_grows_a_square() {
        let (w, h) = (9, 9);
        let mut mask = vec![false; w * h];
        mask[4 * w + 4] = true;
        let grown = dilate(&mask, w, h, 2);
        assert_eq!(grown.iter().filter(|&&g| g).count(), 25);
        assert!(grown[2 * w + 2] && !grown[w + 1]);
    }

    #[test]
    fn a_hair_across_two_tones_is_healed_from_round_it() {
        let (w, h) = (400u32, 300u32);
        let clean = scene(w, h, false);
        let mut image = scene(w, h, true);
        assert!(log_error(&image, &clean).iter().any(|&e| e > 0.5));
        apply(&mut image, &[hair_stroke(w as f64, h as f64)]);
        let error = log_error(&image, &clean);
        let off = error.iter().filter(|&&e| e > 0.2).count();
        // Where the hair crosses the edge between the tones, the edge may be rebuilt a pixel off.
        let mean = error.iter().sum::<f64>() / error.len() as f64;
        assert!(off < 40 && mean < 1e-3, "{off} pixels off, mean {mean}");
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
        let heal = Heal { points: vec![[0.5, 0.5]], radius: 12.0 / w as f64 };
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

    #[test]
    fn a_stroke_is_searched_once() {
        let (w, h) = (200u32, 150u32);
        let heal = Heal { points: vec![[0.4, 0.4], [0.6, 0.5]], radius: 0.02 };
        let mut first = scene(w, h, true);
        apply(&mut first, std::slice::from_ref(&heal));
        let mut second = scene(w, h, true);
        apply(&mut second, std::slice::from_ref(&heal));
        assert_eq!(first.data, second.data);
        assert!(!Heal::default().valid());
    }
}
