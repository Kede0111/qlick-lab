//! The film's edges in a scan: where the photograph stops and the unexposed film, or the scanner's mask, begins.
//!
//! A lab's scan often shows more than the photograph: the light of the scanner past its mask, the black of the film
//! that was never exposed, sometimes the next frame. No average is taken of any of it. Each side is looked at on its
//! own for a **line**, at any small slope, along which the picture rises out of the film's black: every row votes for
//! the lines its own edge lies on, and a line only counts when what lies just outside it is film along its whole
//! length. The four sides lean together, as one frame does. A dark photograph votes with the few places where it has light, and a bright sky, a door or a horizon
//! inside the photograph can't pass for the edge, since there is no film outside them.
//!
//! 1. **The mask** ([`Kind::Mask`]): how far the scanner's own light comes in, row by row, then the line most rows
//!    agree on.
//! 2. **The film's black**, read from the darkest band that runs along a whole side, then row by row: flare lifts it.
//! 3. **The camera's gate** ([`Kind::Gate`]): the outermost line that rises from that black. One that few rows vote
//!    for, or that lies far in, must make a known format with the three others.
//! 4. **The format** ([`Kind::Format`]): a side the photograph is too dark to show is placed from the three others.
//!
//! The picture is RGB, rows from the top, and is best read at [`ANALYSIS_LONG`].

/// The long side the picture is best read at (the widths below are tuned for it).
pub const ANALYSIS_LONG: usize = 1536;

/// How far in from a side its edge is looked for, as a share of the picture.
const REACH: f64 = 0.15;
/// The steepest slope looked for (degrees).
const MAX_SLOPE: f64 = 2.0;
const SLOPE_STEP: f64 = 0.05;
/// Pixels averaged along a side: grain goes, the edge across stays sharp.
const ALONG: usize = 9;
/// The share of a side left out at each end, where the two neighbouring sides show.
const ENDS: f64 = 0.08;
/// A step this high above the film's black is a full vote.
const RISE: f32 = 14.0;
/// How far outside and inside a line the picture is read: the gate's shadow lies between.
const OUT: usize = 3;
const IN: usize = 4;
/// How far a side's slope may lie from the whole frame's, in steps.
const SLOPE_PLAY: usize = 6;
/// The share of a line that has film just outside it.
const OUTSIDE: f64 = 0.94;
/// The share of a line that shows the photograph rising just inside it.
const MIN_VOTE: f64 = 0.15;
/// The scanner's light: this bright, and no more coloured than the cream of its glow.
const LIGHT: f32 = 232.0;
const CREAM: f32 = 165.0;
/// How much further in than a mask's worn edge the photograph is safe, in pixels.
const WORN: f64 = 3.0;
/// How wide the light's glow is where the photograph is too pale to show it.
const GLOW: f64 = 6.0;
/// How far past its edge a notch of the mask lets light onto the film, in pixels.
const LEAK: usize = 32;
/// The opening some masks have in the middle of a frame's short side, which lets the scanner's light over the photograph: the share
/// of the side its end is straight over, and how far past the mask's line it goes at most (pixels).
const OPENING: std::ops::Range<f64> = 0.41..0.6;
const PAST: usize = 28;
/// That light is at least this bright, falls by this much where it ends, and does so in this share of the rows,
/// less those where it rises: what's in the photograph does both.
const SPILL: f32 = 90.0;
const FALL: f32 = 14.0;
const SPILT: f64 = 0.5;
/// Brighter than this on both sides, a row says nothing of where the light ends.
const WHITE: f32 = 243.0;
/// How much flare can lift the film's black along a side.
const FLARE: f32 = 25.0;
/// Film brighter than this isn't unexposed.
const MAX_BLACK: f32 = 80.0;
/// Under this lean the photograph isn't turned: it doesn't show, and the grain keeps its own pixels.
const LEVEL: f64 = 0.25;
/// The lean a frame usually has in its film, and the mask on the scanner (degrees): further takes better proof.
const USUAL_LEAN: f64 = 1.2;
const USUAL_MASK: f64 = 0.4;
/// A line that few rows vote for, and one further in than borders usually go, must agree with the film's format.
const SURE: f64 = 0.3;
const NEAR: f64 = 0.05;
const FAR: f64 = 0.08;
/// The formats of film, long side over short: 24 × 36 as a camera's gate really cuts it, 24 × 36 and 6 × 9, 6 × 4.5, 6 × 6,
/// 6 × 7, 4 × 5.
const FORMATS: [f64; 6] = [1.483, 1.5, 1.34, 1.0, 1.22, 1.25];

/// What a side was placed by.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// The edge of the exposed frame, against the film's black.
    Gate,
    /// The scanner's mask, over the photograph.
    Mask,
    /// The film's format, from the other sides.
    Format,
    /// The picture's own edge: nothing to cut there.
    Open,
}

impl Kind {
    pub fn name(self) -> &'static str {
        match self {
            Kind::Gate => "gate",
            Kind::Mask => "mask",
            Kind::Format => "format",
            Kind::Open => "open",
        }
    }
}

/// A side's edge: its depth from the picture's side at the middle, in pixels, and how much deeper it gets per pixel
/// along (down for left and right, rightwards for top and bottom).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Edge {
    pub depth: f64,
    pub slope: f64,
    pub kind: Kind,
    /// The share of the side that voted for it.
    pub vote: f64,
}

/// The photograph inside its film: a crop as [`crate::crop::Crop`] has it, and the sides it came from (left, top,
/// right, bottom).
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Frame {
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    pub angle: f64,
    pub sides: [Edge; 4],
}

/// One side of the picture, `depth` pixels in by `along` pixels long.
struct Strip {
    along: usize,
    depth: usize,
    /// The brightest channel, averaged along the side.
    peak: Vec<f32>,
    /// The darkest one: the light over a blue sky still shows in it.
    dull: Vec<f32>,
    /// How deep the scanner's light and its glow come, per row; 0 without any.
    light: Vec<usize>,
    /// Where the scanner's light first changes, however little: a pale sky begins there.
    step: Vec<usize>,
    /// The film's black in each row, and how bright a row can be and still be that black.
    black: Vec<f32>,
    film: Vec<f32>,
}

impl Strip {
    fn read(rgb: &[u8], width: usize, height: usize, side: usize) -> Strip {
        let upright = side % 2 == 0;
        let (along, across) = if upright { (height, width) } else { (width, height) };
        let depth = ((across as f64 * REACH) as usize).max(8);
        let at = |s: usize, d: usize| {
            let (x, y) = match side {
                0 => (d, s),
                1 => (s, d),
                2 => (width - 1 - d, s),
                _ => (s, height - 1 - d),
            };
            (y * width + x) * 3
        };
        let mut peak = vec![0.0_f32; along * depth];
        let mut dull = vec![0.0_f32; along * depth];
        let half = ALONG / 2;
        for d in 0..depth {
            let mut sums = [vec![0u32; along + 1], vec![0u32; along + 1], vec![0u32; along + 1]];
            for s in 0..along {
                let i = at(s, d);
                for (c, sum) in sums.iter_mut().enumerate() {
                    sum[s + 1] = sum[s] + u32::from(rgb[i + c]);
                }
            }
            for s in 0..along {
                let (a, b) = (s.saturating_sub(half), (s + half + 1).min(along));
                let mean = |c: usize| (sums[c][b] - sums[c][a]) as f32 / (b - a) as f32;
                let (r, g, b) = (mean(0), mean(1), mean(2));
                peak[s * depth + d] = r.max(g).max(b);
                dull[s * depth + d] = r.min(g).min(b);
            }
        }
        let light = (0..along)
            .map(|s| {
                let row = &dull[s * depth..(s + 1) * depth];
                let bright = &peak[s * depth..(s + 1) * depth];
                let Some(end) = (0..depth).position(|d| bright[d] < LIGHT || row[d] < CREAM) else { return depth };
                if end == 0 {
                    return 0;
                }
                // The glow at the mask's edge falls away over a few pixels more.
                let mut d = end;
                while d + 1 < depth && d < end + 14 && row[d + 1] < row[d] - 2.5 {
                    d += 1;
                }
                d + 1
            })
            .collect();
        // The light's own value, over the rows that have it.
        let level = |plane: &[f32]| {
            let mut seen: Vec<f32> = (0..along).map(|s| plane[s * depth + 3]).filter(|&v| v >= LIGHT).collect();
            seen.sort_by(f32::total_cmp);
            seen.get(seen.len() / 2).copied()
        };
        let step = match (level(&peak), level(&dull)) {
            (Some(high), Some(low)) => (0..along)
                .map(|s| (1..depth).position(|d| peak[s * depth + d] < high - 2.5 || dull[s * depth + d] < low - 4.0).map_or(depth, |d| d + 1))
                .map(|d| if d < 4 { 0 } else { d })
                .collect(),
            _ => vec![0; along],
        };
        Strip { along, depth, peak, dull, light, step, black: vec![0.0; along], film: vec![0.0; along] }
    }

    /// Reads the film's black row by row, `mid` being the whole picture's and `spread` its grain: flare from a bright
    /// part of the photograph lifts it there. Whatever the mask lets through before the film begins goes with the light.
    fn develop(&mut self, mid: f32, spread: f32) {
        let floor: Vec<f32> = (0..self.along)
            .map(|s| (self.light[s].min(self.depth - 3)..self.depth - 2).map(|d| (self.at(s, d) + self.at(s, d + 1) + self.at(s, d + 2)) / 3.0).fold(f32::MAX, f32::min))
            .collect();
        let reach = 30;
        let mut near = Vec::with_capacity(2 * reach + 1);
        for s in 0..self.along {
            near.clear();
            near.extend_from_slice(&floor[s.saturating_sub(reach)..(s + reach + 1).min(self.along)]);
            near.sort_by(f32::total_cmp);
            let here = near[near.len() / 2];
            self.black[s] = if here < mid + FLARE { here.max(mid) } else { mid };
            self.film[s] = self.black[s] + (spread * 2.0).max(12.0);
        }
        for s in 0..self.along {
            let from = self.light[s];
            if let Some(d) = (from..(from + LEAK).min(self.depth)).find(|&d| self.at(s, d) <= self.film[s]) {
                self.light[s] = d;
            }
        }
    }

    fn at(&self, s: usize, d: usize) -> f32 {
        self.peak[s * self.depth + d]
    }

    /// The rows looked at: neither end, where the neighbouring sides show.
    fn rows(&self) -> std::ops::Range<usize> {
        let end = (self.along as f64 * ENDS) as usize;
        end..self.along - end
    }

    /// The line where the scanner's mask ends, if its light shows along this side, one of the `short` ones or not.
    fn mask(&self, short: bool) -> Option<Edge> {
        let mut line = self.ending(&self.light, WORN).or_else(|| self.ending(&self.step, WORN + GLOW))?;
        if short {
            line.depth = line.depth.max(self.spill(&line).unwrap_or(0.0));
        }
        Some(line)
    }

    /// How far in the scanner's light spills past its mask's `line`, through an opening in the middle of the side: the
    /// deepest line there along which the picture darkens in most rows, all lit up to it.
    fn spill(&self, line: &Edge) -> Option<f64> {
        let rows = (self.along as f64 * OPENING.start) as usize..(self.along as f64 * OPENING.end) as usize;
        let from = line.depth.max(3.0) as usize;
        let to = (from + PAST).min(self.depth.saturating_sub(4));
        // How far the picture falls from `a` to `b`, in the channel that shows it best.
        let fall = |s: usize, a: usize, b: usize| {
            let drop = |plane: &[f32]| plane[s * self.depth + a] - plane[s * self.depth + b];
            drop(&self.peak).max(drop(&self.dull))
        };
        let end = (from..to).rev().find(|&d| {
            let (mut telling, mut falling) = (0usize, 0i32);
            for s in rows.clone() {
                if self.dull[s * self.depth + d - 2] > WHITE && self.dull[s * self.depth + d + 3] > WHITE {
                    continue;
                }
                telling += 1;
                let lit = (2..d - 1).all(|d| self.at(s, d) >= SPILL);
                falling += i32::from(lit && (d - 1..=d + 1).any(|d| fall(s, d - 1, d + 2) >= FALL));
                falling -= i32::from((d - 1..=d + 1).any(|d| fall(s, d + 2, d - 1) >= FALL));
            }
            telling * 3 >= rows.len() && f64::from(falling) >= SPILT * telling as f64
        })?;
        Some(end as f64 + 2.0)
    }

    /// The line most rows of the light end on, `past` further in.
    fn ending(&self, ends: &[usize], past: f64) -> Option<Edge> {
        let rows: Vec<usize> = self.rows().filter(|&s| ends[s] > 0).collect();
        if rows.len() * 4 < self.rows().len() {
            return None;
        }
        let middle = self.along as f64 / 2.0;
        let mut best = (0usize, 0.0, 0.0, 0.0);
        for step in slopes() {
            let mut counts = vec![0usize; self.depth + 80];
            for &s in &rows {
                let d = ends[s] as f64 - step * (s as f64 - middle);
                if ends[s] < self.depth && d > -20.0 && d < self.depth as f64 + 50.0 {
                    counts[(d.round() + 20.0) as usize] += 1;
                }
            }
            for at in 2..counts.len() - 2 {
                let near: usize = counts[at - 2..=at + 2].iter().sum();
                let score = near as f64 * usual(step, USUAL_MASK);
                if score > best.3 {
                    best = (near, at as f64 - 20.0, step, score);
                }
            }
        }
        // The deepest of what agrees: the mask's edge is worn, not straight to the pixel.
        let mut near: Vec<f64> = rows
            .iter()
            .map(|&s| ends[s] as f64 - best.2 * (s as f64 - middle))
            .filter(|d| (d - best.1).abs() <= 3.0)
            .collect();
        // A sky as white as the scanner's light says nothing of where the mask ends.
        let telling = rows.iter().filter(|&&s| ends[s] < self.depth).count();
        if near.is_empty() || best.0 * 4 < telling || best.0 * 12 < rows.len() {
            return None;
        }
        near.sort_by(f64::total_cmp);
        let depth = near[(near.len() - 1) * 9 / 10] + past;
        Some(Edge { depth, slope: best.2, kind: Kind::Mask, vote: best.0 as f64 / self.rows().len() as f64 })
    }

    /// The darkest band along the whole side: its middle value, and the value nearly all of it stays under.
    fn black(&self) -> Option<(f32, f32)> {
        let mut best: Option<(f32, f32)> = None;
        let mut values = Vec::with_capacity(self.along);
        for d in 0..self.depth {
            values.clear();
            values.extend(self.rows().filter(|&s| d >= self.light[s] + 2).map(|s| self.at(s, d)));
            if values.len() * 10 < self.rows().len() * 4 {
                continue;
            }
            values.sort_by(f32::total_cmp);
            let (mid, high) = (values[values.len() / 2], values[values.len() * 9 / 10]);
            if best.is_none_or(|b| high < b.1) {
                best = Some((mid, high));
            }
        }
        best.filter(|b| b.1 < MAX_BLACK)
    }

    /// How much of the side votes for each line, by slope then depth; nothing where it hasn't film all along its outside.
    fn votes(&self) -> Vec<Vec<Option<f64>>> {
        let rows = self.rows();
        let (total, middle) = (rows.len(), self.along as f64 / 2.0);
        slopes()
            .map(|slope| {
                let offsets: Vec<f64> = rows.clone().map(|s| slope * (s as f64 - middle)).collect();
                (0..self.depth)
                    .map(|p| {
                        let (mut seen, mut outside, mut vote) = (0usize, 0usize, 0.0_f64);
                        for (s, offset) in rows.clone().zip(&offsets) {
                            let d = (p as f64 + offset).round();
                            if d < OUT as f64 || d + IN as f64 >= self.depth as f64 {
                                continue;
                            }
                            let d = d as usize;
                            if d < self.light[s] + OUT {
                                continue;
                            }
                            seen += 1;
                            let out = self.at(s, d - OUT);
                            if out <= self.film[s] {
                                outside += 1;
                                // Over the film's own black: a scanner's sharpening leaves a darker line beside its mask.
                                vote += f64::from(((self.at(s, d + IN) - out.max(self.black[s])) / RISE).clamp(0.0, 1.0));
                            }
                        }
                        (seen * 10 >= total * 3 && outside as f64 >= OUTSIDE * seen as f64).then(|| vote / seen as f64)
                    })
                    .collect()
            })
            .collect()
    }

    /// The outermost line near the slope the whole frame has that enough of the side votes for.
    fn gate(&self, votes: &[Vec<Option<f64>>], slope: usize) -> Option<Edge> {
        let near = slope.saturating_sub(SLOPE_PLAY)..(slope + SLOPE_PLAY + 1).min(votes.len());
        let best: Vec<(f64, usize)> = (0..self.depth)
            .map(|p| near.clone().map(|i| (votes[i][p].unwrap_or(0.0), i)).max_by(|a, b| a.0.total_cmp(&b.0)).unwrap_or((0.0, slope)))
            .collect();
        let top = best.iter().map(|b| b.0).fold(0.0, f64::max);
        let enough = MIN_VOTE.max(top * 0.55);
        let p = (0..self.depth).find(|&p| {
            best[p].0 >= enough && (p.saturating_sub(6)..(p + 7).min(self.depth)).all(|q| best[q].0 <= best[p].0)
        })?;
        Some(self.refine(p as f64, slopes().nth(best[p].1)?, best[p].0))
    }

    /// The line through each row's own crossing, between the pixels.
    fn refine(&self, depth: f64, slope: f64, vote: f64) -> Edge {
        let middle = self.along as f64 / 2.0;
        let mut points = Vec::new();
        for s in self.rows() {
            let d = (depth + slope * (s as f64 - middle)).round();
            if d < 6.0 || d + 8.0 > self.depth as f64 || (d as usize) < self.light[s] + 5 {
                continue;
            }
            let d = d as usize;
            let (out, inside) = (self.at(s, d - 5), self.at(s, d + 7));
            if out > self.film[s] || inside - out < RISE {
                continue;
            }
            // Where the photograph has nearly all its light: the gate's shadow is soft.
            let lit = out + (inside - out) * 0.85;
            if let Some(q) = (d - 5..d + 7).find(|&q| self.at(s, q) <= lit && self.at(s, q + 1) > lit) {
                let (a, b) = (self.at(s, q), self.at(s, q + 1));
                points.push((s as f64 - middle, q as f64 + f64::from((lit - a) / (b - a))));
            }
        }
        let mut line = (depth, slope);
        for reach in [5.0, 2.5, 2.0] {
            let near: Vec<_> = points.iter().filter(|(s, d)| (d - line.0 - line.1 * s).abs() <= reach).copied().collect();
            if near.len() < 30 {
                break;
            }
            let n = near.len() as f64;
            let (ms, md) = (near.iter().map(|p| p.0).sum::<f64>() / n, near.iter().map(|p| p.1).sum::<f64>() / n);
            let var: f64 = near.iter().map(|p| (p.0 - ms).powi(2)).sum();
            // Too short a stretch to say how it slopes.
            if var / n < (self.along as f64 * 0.08).powi(2) {
                break;
            }
            let fitted = near.iter().map(|p| (p.0 - ms) * (p.1 - md)).sum::<f64>() / var;
            if (fitted - slope).abs() > 0.3_f64.to_radians() {
                break;
            }
            line = (md - fitted * ms, fitted);
        }
        Edge { depth: line.0, slope: line.1, kind: Kind::Gate, vote }
    }
}

/// How likely a slope is, 1 when level.
fn usual(slope: f64, spread: f64) -> f64 {
    (-0.5 * (slope.atan().to_degrees() / spread).powi(2)).exp()
}

fn slopes() -> impl Iterator<Item = f64> {
    let steps = (MAX_SLOPE / SLOPE_STEP).round() as i32;
    (-steps..=steps).map(|i| (f64::from(i) * SLOPE_STEP).to_radians().tan())
}

/// The photograph inside the film's edges, `margin` (a share of the long side) further in; `None` when the picture
/// shows no film and no mask, or too little of them to be sure.
pub fn find(rgb: &[u8], width: usize, height: usize, margin: f64) -> Option<Frame> {
    if width < 200 || height < 200 || rgb.len() < width * height * 3 {
        return None;
    }
    let mut strips: Vec<Strip> = (0..4).map(|side| Strip::read(rgb, width, height, side)).collect();
    let masks: Vec<Option<Edge>> = strips.iter().map(|strip| strip.mask(strip.along == width.min(height))).collect();
    let black = strips.iter().filter_map(Strip::black).min_by(|a, b| a.1.total_cmp(&b.1));
    let gates: Vec<(Option<Edge>, bool)> = match black {
        Some((mid, high)) => {
            for strip in &mut strips {
                strip.develop(mid, high - mid);
            }
            let votes: Vec<_> = strips.iter().map(Strip::votes).collect();
            // The four sides lean together: the lean they give the most votes to, all four at once.
            let steps = votes[0].len();
            let on = |side: usize, lean: usize| if side == 0 || side == 3 { steps - 1 - lean } else { lean };
            let score = |lean: usize| -> f64 {
                let sum: f64 = (0..4).map(|side| votes[side][on(side, lean)].iter().flatten().fold(0.0, |a: f64, &v| a.max(v))).sum();
                sum * usual(slopes().nth(lean).unwrap_or(0.0), USUAL_LEAN)
            };
            let scores: Vec<f64> = (0..steps).map(score).collect();
            let lean = (0..steps).max_by(|&a, &b| scores[a].total_cmp(&scores[b]).then(b.abs_diff(steps / 2).cmp(&a.abs_diff(steps / 2)))).unwrap_or(steps / 2);
            (0..4)
                .map(|side| {
                    let banded = votes[side][on(side, lean)].iter().any(Option::is_some);
                    (strips[side].gate(&votes[side], on(side, lean)), banded)
                })
                .collect()
        }
        None => vec![(None, false); 4],
    };
    let gates = confirm(gates, width as f64, height as f64);
    if gates.iter().filter(|g| g.0.is_some()).count() + masks.iter().flatten().count() < 2 {
        return None;
    }
    place(&masks, &gates, width as f64, height as f64, margin)
}

/// Drops the lines that could be something in the photograph: those few rows vote for or far in, unless the four sides
/// make a format with them.
fn confirm(mut gates: Vec<(Option<Edge>, bool)>, w: f64, h: f64) -> Vec<(Option<Edge>, bool)> {
    let four = gates.iter().all(|g| g.0.is_some());
    let depth = |side: usize| gates[side].0.map_or(0.0, |e| e.depth);
    let (across, down) = (w - depth(0) - depth(2), h - depth(1) - depth(3));
    let ratio = across.max(down) / across.min(down).max(1.0);
    if four && FORMATS.iter().any(|f| (ratio / f - 1.0).abs() < 0.015) {
        return gates;
    }
    for (side, gate) in gates.iter_mut().enumerate() {
        // Four edges that make no format: one of them is a post or a wall, the one far in.
        let limit = if gate.0.is_some_and(|e| e.vote < SURE) || (four && (ratio - FORMATS[0]).abs() > 0.04) { NEAR } else { FAR };
        if gate.0.is_some_and(|e| e.depth > limit * if side % 2 == 0 { w } else { h }) {
            *gate = (None, true);
        }
    }
    gates
}

/// The crop the four sides leave.
fn place(masks: &[Option<Edge>], gates: &[(Option<Edge>, bool)], w: f64, h: f64, margin: f64) -> Option<Frame> {
    // How the frame leans, clockwise: down its left side the edge goes left, along its top it goes down.
    let mut lean = (0.0, 0.0);
    for (side, gate) in gates.iter().enumerate() {
        if let Some(edge) = gate.0 {
            let turn = if side == 0 || side == 3 { -edge.slope } else { edge.slope };
            let weight = edge.vote * if side % 2 == 0 { h } else { w };
            lean = (lean.0 + turn * weight, lean.1 + weight);
        }
    }
    let lean = if lean.1 > 0.0 { (lean.0 / lean.1).atan().to_degrees() } else { 0.0 };
    let angle = if lean.abs() < LEVEL { 0.0 } else { (-lean * 10.0).round() / 10.0 };

    let mut sides: Vec<Edge> = (0..4)
        .map(|side| gates[side].0.or(masks[side]).unwrap_or(Edge { depth: 0.0, slope: 0.0, kind: Kind::Open, vote: 0.0 }))
        .collect();
    // A side with film along it and no light to show where it ends: from the opposite one and the format.
    let unseen: Vec<usize> = (0..4).filter(|&s| gates[s].0.is_none() && gates[s].1).collect();
    if let [side] = unseen[..] {
        let (opposite, a, b) = ((side + 2) % 4, (side + 1) % 4, (side + 3) % 4);
        if [opposite, a, b].iter().all(|&s| gates[s].0.is_some_and(|e| e.vote >= SURE)) {
            let ratio = FORMATS[0];
            let (across, along) = if side % 2 == 0 { (w, h) } else { (h, w) };
            let between = along - sides[a].depth - sides[b].depth;
            let long = (side % 2 == 0) == (w >= h);
            let size = if long { between * ratio } else { between / ratio };
            let depth = across - sides[opposite].depth - size;
            let least = masks[side].map_or(0.0, |m| m.depth);
            if depth > least && depth < across * REACH {
                sides[side] = Edge { depth, slope: -sides[opposite].slope, kind: Kind::Format, vote: 0.0 };
            }
        }
    }

    // Each side's lines, along the photograph, in the turned picture: the crop stays inside them all.
    let (sin, cos) = angle.to_radians().sin_cos();
    let turned = |x: f64, y: f64| {
        let (dx, dy) = (x - w / 2.0, y - h / 2.0);
        (w / 2.0 + dx * cos - dy * sin, h / 2.0 + dx * sin + dy * cos)
    };
    let inset = margin * w.max(h);
    let mut bounds = [0.0, 0.0, w, h];
    for side in 0..4 {
        let along = if side % 2 == 0 { h } else { w };
        let mut lines = vec![sides[side]];
        if let (Some(mask), true) = (masks[side], sides[side].kind != Kind::Mask) {
            lines.push(mask);
        }
        for line in lines {
            if line.kind == Kind::Open && angle == 0.0 {
                continue;
            }
            for t in [0.02, 0.98] {
                let s = along * t;
                let d = line.depth + line.slope * (s - along / 2.0) + if line.kind == Kind::Open { 0.0 } else { inset };
                let (x, y) = match side {
                    0 => turned(d, s),
                    1 => turned(s, d),
                    2 => turned(w - d, s),
                    _ => turned(s, h - d),
                };
                match side {
                    0 => bounds[0] = f64::max(bounds[0], x),
                    1 => bounds[1] = f64::max(bounds[1], y),
                    2 => bounds[2] = f64::min(bounds[2], x),
                    _ => bounds[3] = f64::min(bounds[3], y),
                }
            }
        }
    }
    let (width, height) = (bounds[2] - bounds[0], bounds[3] - bounds[1]);
    if width < w * 0.6 || height < h * 0.6 {
        return None;
    }
    Some(Frame {
        x: bounds[0] / w,
        y: bounds[1] / h,
        width: width / w,
        height: height / h,
        angle,
        sides: [sides[0], sides[1], sides[2], sides[3]],
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    const W: usize = 1536;
    const H: usize = 1040;

    /// A scan: the scanner's light `mask` pixels wide, then black film, then a photograph `inset` (left, top, right,
    /// bottom) from the sides and turned `lean` degrees clockwise, its light given by `scene` across and down (0–1).
    fn scan(mask: f64, inset: [f64; 4], lean: f64, scene: impl Fn(f64, f64) -> f64) -> Vec<u8> {
        let (w, h) = (W as f64, H as f64);
        let (sin, cos) = lean.to_radians().sin_cos();
        let mut seed = 7_u32;
        let mut rgb = Vec::with_capacity(W * H * 3);
        for y in 0..H {
            for x in 0..W {
                seed = seed.wrapping_mul(1_664_525).wrapping_add(1_013_904_223);
                let grain = f64::from(seed >> 24) / 255.0 * 6.0 - 3.0;
                let (px, py) = (x as f64 + 0.5, y as f64 + 0.5);
                let (dx, dy) = (px - w / 2.0, py - h / 2.0);
                let (u, v) = (w / 2.0 + dx * cos + dy * sin, h / 2.0 - dx * sin + dy * cos);
                let level = if px.min(py).min(w - px).min(h - py) < mask {
                    250.0
                } else if u > inset[0] && v > inset[1] && u < w - inset[2] && v < h - inset[3] {
                    18.0 + 200.0 * scene((u - inset[0]) / (w - inset[0] - inset[2]), (v - inset[1]) / (h - inset[1] - inset[3])) + grain
                } else {
                    16.0 + grain
                };
                rgb.extend([level.clamp(0.0, 255.0) as u8; 3]);
            }
        }
        rgb
    }

    fn near(frame: &Frame, inset: [f64; 4], by: f64) {
        let (w, h) = (W as f64, H as f64);
        let sides = [frame.x * w, frame.y * h, w - (frame.x + frame.width) * w, h - (frame.y + frame.height) * h];
        for (found, wanted) in sides.iter().zip(inset) {
            assert!((found - wanted).abs() <= by, "{sides:?} for {inset:?}");
        }
    }

    #[test]
    fn a_level_frame_is_cut_at_its_edges() {
        let inset = [60.0, 40.0, 56.0, 42.0];
        let frame = find(&scan(0.0, inset, 0.0, |x, y| 0.3 + 0.4 * x * y), W, H, 0.0).unwrap();
        assert_eq!(frame.angle, 0.0);
        assert!(frame.sides.iter().all(|s| s.kind == Kind::Gate));
        near(&frame, inset, 2.0);
    }

    #[test]
    fn a_leaning_frame_is_turned_back() {
        for lean in [-1.0, 0.7] {
            let inset = [60.0, 42.0, 56.0, 44.0];
            let frame = find(&scan(14.0, inset, lean, |x, _| 0.3 + 0.4 * x), W, H, 0.0).unwrap();
            assert!((frame.angle + lean).abs() <= 0.11, "{} for {lean}", frame.angle);
            near(&frame, inset, 5.0);
        }
    }

    /// Dark for most of its left side, with a door's bright edge further in: the door isn't the film's edge.
    #[test]
    fn what_is_in_the_photograph_is_not_its_edge() {
        let inset = [60.0, 40.0, 56.0, 42.0];
        let scene = |x: f64, y: f64| if x < 0.05 { if y > 0.7 { 0.3 } else { 0.0 } } else { 0.6 };
        near(&find(&scan(0.0, inset, 0.0, scene), W, H, 0.0).unwrap(), inset, 3.0);
    }

    /// Nothing shows where a night's right side ends: the format says it.
    #[test]
    fn an_unseen_side_comes_from_the_format() {
        let (height, left) = (H as f64 - 82.0, 60.0);
        let inset = [left, 40.0, W as f64 - left - height * FORMATS[0], 42.0];
        let scene = |x: f64, _: f64| if x > 0.85 { 0.0 } else { 0.5 };
        let frame = find(&scan(0.0, inset, 0.0, scene), W, H, 0.0).unwrap();
        assert_eq!(frame.sides[2].kind, Kind::Format);
        near(&frame, inset, 5.0);
    }

    #[test]
    fn only_a_mask_is_cut_as_well() {
        let frame = find(&scan(20.0, [0.0; 4], 0.0, |x, y| 0.2 + 0.5 * x * y), W, H, 0.0).unwrap();
        assert!(frame.sides.iter().all(|s| s.kind == Kind::Mask));
        near(&frame, [20.0 + WORN; 4], 3.0);
    }

    /// The mask opens in the middle of the right side, and its light goes further in there: the cut is past it, dark
    /// photograph or striped one. Stripes alone, without that light, move nothing.
    #[test]
    fn the_light_through_a_masks_opening_is_cut() {
        for scene in [|_: f64, _: f64| 0.2, |x: f64, y: f64| 0.1 + 0.3 * f64::from((y * 60.0) as u32 % 2) + 0.2 * x] {
            let mut picture = scan(6.0, [0.0; 4], 0.0, scene);
            let bare = find(&picture, W, H, 0.0).unwrap();
            assert!((1.0 - bare.x - bare.width) * (W as f64) < 12.0, "{bare:?}");
            for y in H * 3 / 10..H * 7 / 10 {
                for x in W - 24..W - 6 {
                    let at = (y * W + x) * 3;
                    for (value, light) in picture[at..at + 3].iter_mut().zip([150, 130, 80]) {
                        *value = value.saturating_add(light);
                    }
                }
            }
            let frame = find(&picture, W, H, 0.0).unwrap();
            let right = (1.0 - frame.x - frame.width) * W as f64;
            assert!((24.0..30.0).contains(&right), "{right}");
            assert_eq!((frame.x, frame.y), (bare.x, bare.y));
        }
    }

    #[test]
    fn a_photograph_without_borders_is_left_alone() {
        assert_eq!(find(&scan(0.0, [0.0; 4], 0.0, |x, y| 0.2 + 0.5 * x * y), W, H, 0.0), None);
        // Nor one with a wall across its side, darker than the rest.
        assert_eq!(find(&scan(0.0, [0.0; 4], 0.0, |x, _| if x < 0.05 { 0.15 } else { 0.6 }), W, H, 0.0), None);
        assert_eq!(find(&[0; 30], 5, 2, 0.0), None);
    }

    #[test]
    fn the_margin_goes_inwards() {
        let picture = scan(0.0, [60.0, 40.0, 56.0, 42.0], 0.0, |_, _| 0.5);
        let (bare, inside) = (find(&picture, W, H, 0.0).unwrap(), find(&picture, W, H, 0.01).unwrap());
        assert!((inside.x - bare.x - 0.01).abs() < 1e-9 && (bare.width - inside.width - 0.02).abs() < 1e-9);
    }
}
