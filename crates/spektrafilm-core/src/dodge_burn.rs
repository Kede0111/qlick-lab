//! Qlick Lab: dodging and burning at the enlarger.
//!
//! In the darkroom the printer holds back light from part of the paper
//! (dodging) or gives part of it more (burning), with a card, a wand, a hand,
//! or the edges of the easel. Here each mask is a shape on the frame and an
//! exposure in stops: the paper's exposure is multiplied by `2^stops` where
//! the mask covers it, exactly where the enlarger's print exposure is
//! applied, so a burn rolls down the paper's curve to its black and a dodge
//! up to its white, as on real paper.
//!
//! A mask can also print through a harder or softer filter (`grade`), as a
//! printer burns a sky in at a high grade on variable-contrast paper: the
//! paper's exposure is raised to a power about the frame's mid grey, which
//! steepens or flattens the tones under the mask on the paper's own curve.
//!
//! The masks are rasterised once per render, here, on a small map of the
//! whole frame (its long side [`MAP_LONG_SIDE`] cells), sampled bilinearly at
//! every pixel. The same map serves the preview, the export and any size in
//! between, so they agree. Positions are fractions of the frame's width and
//! height from its top left, before the crop and the turns (the frame the
//! engine develops); sizes are fractions of its long side, so a circle stays
//! round whatever the frame's shape.

use serde::{Deserialize, Serialize};

/// The map's long side, in cells.
pub const MAP_LONG_SIDE: u32 = 1024;
/// The largest exposure change a mask makes, in stops either way.
pub const MAX_STOPS: f64 = 4.0;
/// The largest grade change a mask makes, in paper grades either way.
pub const MAX_GRADE: f64 = 3.0;
/// Paper grades that double the print's contrast: from grade 0 to grade 5 a
/// variable-contrast paper's exposure range shrinks about four times.
pub const GRADES_PER_DOUBLING: f64 = 2.5;
/// The softest edge, as a blur's sigma in fractions of the long side.
pub const MAX_HEIGHT: f64 = 0.25;

/// How a mask is shaped.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum MaskKind {
    /// A card cut to a shape: a smooth closed curve through `points`.
    #[default]
    Card,
    /// A wand's round head: an ellipse at `points[0]` with `radii`, turned by `angle`.
    Wand,
    /// A card moved steadily across: full at `points[0]`, nothing at `points[1]`.
    Gradient,
    /// The printer's hands: `strokes` of width `2 × radius`.
    Hand,
    /// The edges of the print: from the quadrilateral `points` (the print's
    /// corners), inwards over `radius`.
    Edges,
}

/// One dodge or burn.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct Mask {
    pub kind: MaskKind,
    /// Fractions of the frame's width and height, from its top left.
    pub points: Vec<[f64; 2]>,
    /// Hand: each stroke's points, as `points`.
    pub strokes: Vec<Vec<[f64; 2]>>,
    /// Hand: strokes rubbed out again, as `strokes`.
    pub erase: Vec<Vec<[f64; 2]>>,
    /// Hand: for each rubbed-out stroke, how many of `strokes` were painted
    /// before it; strokes painted after it cover again what it took away.
    /// Missing entries (older files): after all of them.
    pub erase_at: Vec<usize>,
    /// Half the rubbing brush's width, as `radius`; 0: the hand's own.
    /// Any shape but the Edges can be rubbed out by hand.
    pub erase_radius: f64,
    /// Hand: each stroke's own half width, as `radius`: the brush's size when it
    /// was painted. Missing or 0 (older files): `radius`.
    pub stroke_radii: Vec<f64>,
    /// Each rubbing out's own half width. Missing or 0: `erase_radius`, else `radius`.
    pub erase_radii: Vec<f64>,
    /// Hand: half the stroke's width; Edges: how far in the burn reaches.
    /// Fractions of the long side.
    pub radius: f64,
    /// Wand: the ellipse's two half-axes, fractions of the long side.
    pub radii: [f64; 2],
    /// Wand: the ellipse's turn, in degrees, clockwise on screen.
    pub angle: f64,
    /// The exposure under the mask, in stops: more is a burn (darker), less a dodge.
    pub stops: f64,
    /// The filter under the mask, in paper grades from the print's: more is
    /// harder (more contrast), less softer.
    pub grade: f64,
    /// How high the card is held over the paper: the softness of its edge,
    /// as a blur's sigma in fractions of the long side.
    pub height: f64,
    /// The mask works everywhere but where it is drawn.
    pub invert: bool,
    pub enabled: bool,
    /// Hand: the strokes keep to the tones they were painted over, as a printer's hand follows a roofline
    /// ([`EdgeGuide`]).
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    pub keep_to_edges: bool,
}

impl Default for Mask {
    fn default() -> Self {
        Self {
            kind: MaskKind::Card,
            points: Vec::new(),
            strokes: Vec::new(),
            erase: Vec::new(),
            erase_at: Vec::new(),
            erase_radius: 0.0,
            stroke_radii: Vec::new(),
            erase_radii: Vec::new(),
            radius: 0.02,
            radii: [0.1, 0.1],
            angle: 0.0,
            stops: 0.0,
            grade: 0.0,
            height: 0.01,
            invert: false,
            enabled: true,
            keep_to_edges: false,
        }
    }
}

/// Every dodge and burn of the print.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct DodgeBurnParams {
    pub masks: Vec<Mask>,
}

impl DodgeBurnParams {
    /// Nothing changes the print.
    pub fn is_identity(&self) -> bool {
        !self.masks.iter().any(Mask::acts)
    }

    /// A mask in use keeps to the photograph's edges, so the map needs the photograph ([`EdgeGuide`]).
    pub fn follows_edges(&self) -> bool {
        self.masks.iter().any(|m| m.acts() && m.follows_edges())
    }
}

impl Mask {
    fn follows_edges(&self) -> bool {
        self.keep_to_edges && self.kind == MaskKind::Hand
    }

    /// The mask changes the print.
    fn acts(&self) -> bool {
        let stops = self.stops.is_finite() && self.stops != 0.0;
        let grade = self.grade.is_finite() && self.grade != 0.0;
        self.enabled && (stops || grade) && self.drawn()
    }

    fn drawn(&self) -> bool {
        let finite = |p: &[f64; 2]| p[0].is_finite() && p[1].is_finite();
        match self.kind {
            MaskKind::Card => self.points.len() >= 3 && self.points.iter().all(finite),
            MaskKind::Wand => {
                !self.points.is_empty()
                    && finite(&self.points[0])
                    && self.radii.iter().all(|r| r.is_finite() && *r > 0.0)
            }
            MaskKind::Gradient => {
                self.points.len() >= 2
                    && finite(&self.points[0])
                    && finite(&self.points[1])
                    && self.points[0] != self.points[1]
            }
            MaskKind::Hand => {
                self.radius.is_finite()
                    && self.radius > 0.0
                    && self.strokes.iter().any(|s| !s.is_empty() && s.iter().all(finite))
            }
            MaskKind::Edges => {
                self.points.len() == 4 && self.points.iter().all(finite) && self.radius.is_finite() && self.radius > 0.0
            }
        }
    }
}

/// The paper's exposure multiplier over the whole frame, on a small grid.
#[derive(Debug, Clone, PartialEq)]
pub struct ExposureMap {
    pub width: u32,
    pub height: u32,
    /// Row by row from the top left: the multiplier at each cell's centre.
    pub gain: Vec<f32>,
    /// The power the exposure is raised to about mid grey, as `gain`; empty
    /// when no mask changes the grade.
    pub contrast: Vec<f32>,
}

impl ExposureMap {
    /// The map for a frame of `frame_width` × `frame_height` pixels, or
    /// none when no mask changes the print.
    pub fn build(params: &DodgeBurnParams, frame_width: u32, frame_height: u32) -> Option<Self> {
        Self::build_guided(params, frame_width, frame_height, None)
    }

    /// [`Self::build`], the masks that keep to edges following `guide`'s; without it they are drawn as painted.
    pub fn build_guided(params: &DodgeBurnParams, frame_width: u32, frame_height: u32, guide: Option<&EdgeGuide>) -> Option<Self> {
        if params.is_identity() || frame_width == 0 || frame_height == 0 {
            return None;
        }
        let (width, height) = map_size(frame_width, frame_height);
        let n = (width * height) as usize;
        let mut log2_gain = vec![0.0f32; n];
        let mut coverage = vec![0.0f32; n];
        let graded = params.masks.iter().any(|m| m.acts() && m.grade.is_finite() && m.grade != 0.0);
        let mut log2_contrast = if graded { vec![0.0f32; n] } else { Vec::new() };
        let grid = Grid { width: width as usize, height: height as usize };
        for mask in params.masks.iter().filter(|m| m.acts()) {
            coverage.iter_mut().for_each(|v| *v = 0.0);
            grid.rasterise(mask, &mut coverage, guide);
            let invert = mask.invert;
            coverage.iter_mut().for_each(|c| *c = (if invert { 1.0 - *c } else { *c }).clamp(0.0, 1.0));
            let stops = if mask.stops.is_finite() { mask.stops.clamp(-MAX_STOPS, MAX_STOPS) as f32 } else { 0.0 };
            for (out, &c) in log2_gain.iter_mut().zip(&coverage) {
                *out += stops * c;
            }
            if graded && mask.grade.is_finite() && mask.grade != 0.0 {
                let doublings = (mask.grade.clamp(-MAX_GRADE, MAX_GRADE) / GRADES_PER_DOUBLING) as f32;
                for (out, &c) in log2_contrast.iter_mut().zip(&coverage) {
                    *out += doublings * c;
                }
            }
        }
        Some(Self {
            width,
            height,
            gain: log2_gain.into_iter().map(f32::exp2).collect(),
            contrast: log2_contrast.into_iter().map(f32::exp2).collect(),
        })
    }

    /// The multiplier at a frame pixel's centre, of a frame of `frame` pixels.
    pub fn sample(&self, x: f64, y: f64, frame: (u32, u32)) -> f64 {
        let columns = self.axis(x, frame.0, self.width);
        let rows = self.axis(y, frame.1, self.height);
        self.at(&self.gain, columns, rows)
    }

    /// The grade's power at a frame pixel's centre, as [`Self::sample`]; 1 without grades.
    pub fn sample_contrast(&self, x: f64, y: f64, frame: (u32, u32)) -> f64 {
        if self.contrast.is_empty() {
            return 1.0;
        }
        let columns = self.axis(x, frame.0, self.width);
        let rows = self.axis(y, frame.1, self.height);
        self.at(&self.contrast, columns, rows)
    }

    /// Any mask changes the grade.
    pub fn graded(&self) -> bool {
        !self.contrast.is_empty()
    }

    /// The paper's exposure `raw` (mid grey at 1) at a frame pixel, through the
    /// masks: raised to the grade's power, then times the dodge or burn.
    pub fn expose(raw: f64, gain: f64, contrast: f64) -> f64 {
        if contrast == 1.0 { raw * gain } else { raw.max(0.0).powf(contrast) * gain }
    }

    /// Where a pixel's centre falls on the map along one axis: the cell
    /// before it and how far towards the next.
    fn axis(&self, pixel: f64, frame: u32, cells: u32) -> (usize, usize, f64) {
        let at = ((pixel + 0.5) / frame as f64 * cells as f64 - 0.5).clamp(0.0, (cells - 1) as f64);
        let low = at.floor() as usize;
        let high = (low + 1).min(cells as usize - 1);
        (low, high, at - low as f64)
    }

    fn at(&self, plane: &[f32], (x0, x1, fx): (usize, usize, f64), (y0, y1, fy): (usize, usize, f64)) -> f64 {
        let w = self.width as usize;
        let g = |x: usize, y: usize| plane[y * w + x] as f64;
        let top = g(x0, y0) + (g(x1, y0) - g(x0, y0)) * fx;
        let bottom = g(x0, y1) + (g(x1, y1) - g(x0, y1)) * fx;
        top + (bottom - top) * fy
    }

    /// The light a scan with no paper takes at every pixel of a `width` × `height` frame, row by row: a burn
    /// gives a print more exposure, so the scan less light; a grade has nothing to grade.
    pub fn light(&self, width: u32, height: u32) -> Vec<f32> {
        let sampler = self.sampler(0, 0, width, (width, height));
        let mut light = Vec::with_capacity(width as usize * height as usize);
        for y in 0..height as usize {
            for x in 0..width as usize {
                light.push((1.0 / sampler.gain(x, y).max(1e-6)) as f32);
            }
        }
        light
    }

    /// The multiplier at every pixel of a `width` × `height` image lying at
    /// (`left`, `top`) in a frame of `frame` pixels, row by row.
    pub fn sampler(&self, left: u32, top: u32, width: u32, frame: (u32, u32)) -> MapSampler<'_> {
        let columns = (0..width).map(|x| self.axis((left + x) as f64, frame.0, self.width)).collect();
        MapSampler { map: self, columns, top, frame_height: frame.1 }
    }
}

/// [`ExposureMap::sampler`]: the columns worked out once.
pub struct MapSampler<'a> {
    map: &'a ExposureMap,
    columns: Vec<(usize, usize, f64)>,
    top: u32,
    frame_height: u32,
}

impl MapSampler<'_> {
    /// The multiplier at the image's pixel (`x`, `y`).
    pub fn gain(&self, x: usize, y: usize) -> f64 {
        let rows = self.map.axis((self.top as usize + y) as f64, self.frame_height, self.map.height);
        self.map.at(&self.map.gain, self.columns[x], rows)
    }

    /// The multiplier and the grade's power at the image's pixel (`x`, `y`).
    pub fn local(&self, x: usize, y: usize) -> (f64, f64) {
        let rows = self.map.axis((self.top as usize + y) as f64, self.frame_height, self.map.height);
        let gain = self.map.at(&self.map.gain, self.columns[x], rows);
        let contrast = if self.map.contrast.is_empty() { 1.0 } else { self.map.at(&self.map.contrast, self.columns[x], rows) };
        (gain, contrast)
    }
}

/// What the masks cover, to be seen on the photograph: `only` one of them (with what it does
/// or not) or all those in use, each with its softness and turned inside out as it is, the
/// greatest where they meet. A `long_side` grid, the frame's shape, row by row from the top left.
pub fn coverage(masks: &[Mask], only: Option<usize>, frame_width: u32, frame_height: u32, long_side: u32) -> (u32, u32, Vec<f32>) {
    coverage_guided(masks, only, frame_width, frame_height, long_side, None)
}

/// [`coverage`], the masks that keep to edges following `guide`'s.
pub fn coverage_guided(masks: &[Mask], only: Option<usize>, frame_width: u32, frame_height: u32, long_side: u32, guide: Option<&EdgeGuide>) -> (u32, u32, Vec<f32>) {
    let long = frame_width.max(frame_height).max(1) as f64;
    let side = |v: u32| ((v as f64 * long_side as f64 / long).round() as u32).max(2);
    let (width, height) = (side(frame_width), side(frame_height));
    let grid = Grid { width: width as usize, height: height as usize };
    let n = (width * height) as usize;
    let mut out = vec![0.0f32; n];
    let mut one = vec![0.0f32; n];
    for (i, mask) in masks.iter().enumerate() {
        let shown = match only {
            Some(only) => only == i && mask.drawn(),
            None => mask.acts(),
        };
        if !shown {
            continue;
        }
        one.iter_mut().for_each(|v| *v = 0.0);
        grid.rasterise(mask, &mut one, guide);
        for (o, &c) in out.iter_mut().zip(&one) {
            let c = (if mask.invert { 1.0 - c } else { c }).clamp(0.0, 1.0);
            *o = o.max(c);
        }
    }
    (width, height, out)
}

/// The map's size for a frame: its long side [`MAP_LONG_SIDE`], its shape the frame's.
pub fn map_size(frame_width: u32, frame_height: u32) -> (u32, u32) {
    let long = frame_width.max(frame_height) as f64;
    let scale = MAP_LONG_SIDE as f64 / long;
    let side = |v: u32| ((v as f64 * scale).round() as u32).max(2);
    (side(frame_width), side(frame_height))
}

struct Grid {
    width: usize,
    height: usize,
}

/// Sub-samples per cell side, for the hard shape before its soft edge.
const SUB: usize = 3;

impl Grid {
    fn long(&self) -> f64 {
        self.width.max(self.height) as f64
    }

    /// A point of the frame in cells.
    fn cell(&self, p: [f64; 2]) -> [f64; 2] {
        [p[0] * self.width as f64, p[1] * self.height as f64]
    }

    fn rasterise(&self, mask: &Mask, out: &mut [f32], guide: Option<&EdgeGuide>) {
        self.shape(mask, out);
        if mask.follows_edges() && let Some(guide) = guide {
            self.keep_to_edges(mask, out, guide);
        }
        // A shape rubbed out by hand where the brush passed, its edge as soft as the shape's.
        if matches!(mask.kind, MaskKind::Card | MaskKind::Wand | MaskKind::Gradient) && mask.erase.iter().any(|s| !s.is_empty()) {
            let mut rubbed = vec![0.0f32; out.len()];
            for (k, stroke) in mask.erase.iter().enumerate() {
                self.paint(std::slice::from_ref(stroke), self.erase_width(mask, k), &mut rubbed);
            }
            let sigma = mask.height.clamp(0.0, MAX_HEIGHT) * self.long();
            blur(&mut rubbed, self.width, self.height, sigma.max(0.6));
            for (o, e) in out.iter_mut().zip(&rubbed) {
                *o *= 1.0 - e;
            }
        }
    }

    fn shape(&self, mask: &Mask, out: &mut [f32]) {
        match mask.kind {
            MaskKind::Gradient => return self.gradient(mask, out),
            MaskKind::Edges => return self.edges(mask, out),
            MaskKind::Card => {
                let outline: Vec<[f64; 2]> = smooth_closed(&mask.points).into_iter().map(|p| self.cell(p)).collect();
                self.fill(out, |x, y| inside_polygon(&outline, x, y), bounds(&outline));
            }
            MaskKind::Wand => {
                let c = self.cell(mask.points[0]);
                let (rx, ry) = (mask.radii[0] * self.long(), mask.radii[1] * self.long());
                let (sin, cos) = mask.angle.to_radians().sin_cos();
                let reach = rx.max(ry);
                self.fill(
                    out,
                    |x, y| {
                        let (dx, dy) = (x - c[0], y - c[1]);
                        let u = (dx * cos + dy * sin) / rx;
                        let v = (-dx * sin + dy * cos) / ry;
                        u * u + v * v <= 1.0
                    },
                    [c[0] - reach, c[1] - reach, c[0] + reach, c[1] + reach],
                );
            }
            MaskKind::Hand => {
                // Each stroke at the width the brush had when it was painted.
                let strokes = |from: usize, to: usize, out: &mut [f32]| {
                    for j in from..to {
                        self.paint(std::slice::from_ref(&mask.strokes[j]), self.stroke_width(mask, j), out);
                    }
                };
                // In the order the hand made them: painted, rubbed out, painted again.
                let mut painted = 0;
                let mut rubbed = vec![0.0f32; out.len()];
                for (k, stroke) in mask.erase.iter().enumerate() {
                    let at = mask.erase_at.get(k).copied().unwrap_or(usize::MAX).min(mask.strokes.len()).max(painted);
                    strokes(painted, at, out);
                    painted = at;
                    if stroke.is_empty() {
                        continue;
                    }
                    rubbed.iter_mut().for_each(|v| *v = 0.0);
                    self.paint(std::slice::from_ref(stroke), self.erase_width(mask, k), &mut rubbed);
                    for (o, e) in out.iter_mut().zip(&rubbed) {
                        *o *= 1.0 - e;
                    }
                }
                strokes(painted, mask.strokes.len(), out);
            }
        }
        let sigma = mask.height.clamp(0.0, MAX_HEIGHT) * self.long();
        // Never quite hard: a card is never on the paper.
        blur(out, self.width, self.height, sigma.max(0.6));
    }

    /// Keeps the hand's strokes to the tones they were painted over. Along every stroke the photograph is read
    /// under the brush's middle (its tone, and a little of its colour); each cell the brush covers then keeps its
    /// cover by how near its own reading is to the reading of the stroke beside it. A roofline or a horizon the
    /// brush spilled over is a stop or more away from the sky it was painted on, and drops out; the sky's own
    /// clouds and texture are near it and stay.
    fn keep_to_edges(&self, mask: &Mask, out: &mut [f32], guide: &EdgeGuide) {
        let (w, h) = (self.width, self.height);
        let features = guide.resampled(w, h);
        let integral = Integral::new(&features, w, h);
        // The stroke's reading, spread over the brush's reach: a weighted sum and its weight per cell.
        let mut reference = vec![[0.0f32; 4]; w * h];
        for (j, stroke) in mask.strokes.iter().enumerate() {
            let r = self.stroke_width(mask, j).max(1.0);
            let points: Vec<[f64; 2]> = stroke.iter().map(|&p| self.cell(p)).collect();
            for p in along(&points, (r * 0.25).max(1.0)) {
                let Some(reading) = integral.mean(p, (r * 0.3).max(1.0)) else { continue };
                let reach = r * 1.25;
                let spread = 2.0 * (0.6 * r) * (0.6 * r);
                let (x0, x1) = (((p[0] - reach).floor().max(0.0)) as usize, ((p[0] + reach).ceil().max(0.0) as usize).min(w));
                let (y0, y1) = (((p[1] - reach).floor().max(0.0)) as usize, ((p[1] + reach).ceil().max(0.0) as usize).min(h));
                for y in y0..y1 {
                    for x in x0..x1 {
                        let (dx, dy) = (x as f64 + 0.5 - p[0], y as f64 + 0.5 - p[1]);
                        let d2 = dx * dx + dy * dy;
                        if d2 > reach * reach {
                            continue;
                        }
                        let weight = (-d2 / spread).exp() as f32;
                        let cell = &mut reference[y * w + x];
                        for c in 0..3 {
                            cell[c] += weight * reading[c];
                        }
                        cell[3] += weight;
                    }
                }
            }
        }
        for (i, cover) in out.iter_mut().enumerate() {
            let cell = reference[i];
            if *cover <= 0.0 || cell[3] <= 1e-6 {
                continue;
            }
            let mut d2 = 0.0f32;
            for c in 0..3 {
                let d = features[i][c] - cell[c] / cell[3];
                d2 += d * d;
            }
            *cover *= (-d2 / (2.0 * EDGE_TOLERANCE * EDGE_TOLERANCE)).exp();
        }
        // A cell's width of softness, so the edge the tones make isn't stepped.
        blur(out, w, h, 0.8);
    }

    /// Stroke `j`'s half width in cells: its own, else the hand's.
    fn stroke_width(&self, mask: &Mask, j: usize) -> f64 {
        let own = mask.stroke_radii.get(j).copied().filter(|r| r.is_finite() && *r > 0.0);
        own.unwrap_or(mask.radius) * self.long()
    }

    /// Rubbing out `k`'s half width in cells: its own, else the rubbing brush's, else the hand's.
    fn erase_width(&self, mask: &Mask, k: usize) -> f64 {
        let own = mask.erase_radii.get(k).copied().filter(|r| r.is_finite() && *r > 0.0);
        own.unwrap_or(if mask.erase_radius > 0.0 { mask.erase_radius } else { mask.radius }) * self.long()
    }

    /// The hand's strokes, `r` cells either side of their lines.
    fn paint(&self, strokes: &[Vec<[f64; 2]>], r: f64, out: &mut [f32]) {
        {
            {
                for stroke in strokes {
                    let points: Vec<[f64; 2]> = stroke.iter().map(|&p| self.cell(p)).collect();
                    if points.is_empty() {
                        continue;
                    }
                    let segments: Vec<([f64; 2], [f64; 2])> = if points.len() == 1 {
                        vec![(points[0], points[0])]
                    } else {
                        points.windows(2).map(|w| (w[0], w[1])).collect()
                    };
                    for (a, b) in segments {
                        let area = [a[0].min(b[0]) - r, a[1].min(b[1]) - r, a[0].max(b[0]) + r, a[1].max(b[1]) + r];
                        self.fill(out, |x, y| segment_distance(a, b, x, y) <= r, area);
                    }
                }
            }
        }
    }

    /// Covers the cells of `area` (x0, y0, x1, y1 in cells) where `inside`
    /// holds, by the share of their sub-samples, keeping what is there.
    fn fill(&self, out: &mut [f32], inside: impl Fn(f64, f64) -> bool, area: [f64; 4]) {
        let x0 = (area[0].floor().max(0.0) as usize).min(self.width);
        let y0 = (area[1].floor().max(0.0) as usize).min(self.height);
        let x1 = ((area[2].ceil() + 1.0).max(0.0) as usize).min(self.width);
        let y1 = ((area[3].ceil() + 1.0).max(0.0) as usize).min(self.height);
        let step = 1.0 / SUB as f64;
        for y in y0..y1 {
            for x in x0..x1 {
                let mut hits = 0;
                for sy in 0..SUB {
                    for sx in 0..SUB {
                        let px = x as f64 + (sx as f64 + 0.5) * step;
                        let py = y as f64 + (sy as f64 + 0.5) * step;
                        if inside(px, py) {
                            hits += 1;
                        }
                    }
                }
                let cell = &mut out[y * self.width + x];
                *cell = cell.max(hits as f32 / (SUB * SUB) as f32);
            }
        }
    }

    fn gradient(&self, mask: &Mask, out: &mut [f32]) {
        let (a, b) = (self.cell(mask.points[0]), self.cell(mask.points[1]));
        let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
        let length2 = (dx * dx + dy * dy).max(1e-12);
        for y in 0..self.height {
            for x in 0..self.width {
                let (px, py) = (x as f64 + 0.5 - a[0], y as f64 + 0.5 - a[1]);
                let t = ((px * dx + py * dy) / length2).clamp(0.0, 1.0);
                out[y * self.width + x] = (1.0 - smoothstep(t)) as f32;
            }
        }
    }

    /// Full at the print's edges, nothing `radius` in from them, smoothly between.
    fn edges(&self, mask: &Mask, out: &mut [f32]) {
        let corners: Vec<[f64; 2]> = mask.points.iter().map(|&p| self.cell(p)).collect();
        let reach = mask.radius * self.long();
        for y in 0..self.height {
            for x in 0..self.width {
                let (px, py) = (x as f64 + 0.5, y as f64 + 0.5);
                let inside = inside_polygon(&corners, px, py);
                let distance = (0..4)
                    .map(|i| segment_distance(corners[i], corners[(i + 1) % 4], px, py))
                    .fold(f64::INFINITY, f64::min);
                let t = if inside { (distance / reach).min(1.0) } else { 0.0 };
                out[y * self.width + x] = (1.0 - smoothstep(t)) as f32;
            }
        }
    }
}

/// How far from the stroke's tone a cell may be and keep most of its cover, in stops.
const EDGE_TOLERANCE: f32 = 0.45;
/// How much a stop of colour difference counts against a stop of tone.
const EDGE_COLOUR: f32 = 0.6;

/// The photograph a mask that keeps to edges follows: its tone (log₂ luminance) and colour (log ratios of red
/// and blue to green), on a small grid of the whole frame, so a preview, a part of the frame and the export read
/// the same edges. Made from the photograph as it comes in, before Prep, so Prep and the film don't move them.
#[derive(Debug, Clone, PartialEq)]
pub struct EdgeGuide {
    pub width: usize,
    pub height: usize,
    features: Vec<[f32; 3]>,
}

impl EdgeGuide {
    /// The guide of a whole frame `image` (linear RGB), on the map's grid.
    pub fn of(image: &spektrafilm_math::image::ImageBuf) -> Option<Self> {
        Self::of_balanced(image, None)
    }

    /// [`Self::of`] for `image` taken through `matrix` first (a white balance), pixel by pixel as the frame
    /// developed would be: a part of the frame then follows the same edges as the whole.
    pub fn of_balanced(image: &spektrafilm_math::image::ImageBuf, matrix: Option<[[f64; 3]; 3]>) -> Option<Self> {
        use rayon::prelude::*;
        use spektrafilm_math::precision::to_f64;
        let (iw, ih) = (image.width as usize, image.height as usize);
        if iw == 0 || ih == 0 {
            return None;
        }
        let (w, h) = map_size(image.width, image.height);
        let (w, h) = (w as usize, h as usize);
        // Each cell the mean of the pixels it lies over; at least one, for a frame smaller than the grid.
        let span = |g: usize, n: usize, of: usize| {
            let from = (g * of / n).min(of - 1);
            (from, ((g + 1) * of / n).clamp(from + 1, of))
        };
        let mut sums = vec![[0.0f64; 4]; w * h];
        sums.par_chunks_mut(w).enumerate().for_each(|(gy, row)| {
            let (y0, y1) = span(gy, h, ih);
            for (gx, cell) in row.iter_mut().enumerate() {
                let (x0, x1) = span(gx, w, iw);
                for y in y0..y1 {
                    for x in x0..x1 {
                        let p = image.get(x as u32, y as u32);
                        let v = [0, 1, 2].map(|c| to_f64(p[c]));
                        let v = match matrix {
                            Some(m) => [0, 1, 2].map(|c| m[c][0] * v[0] + m[c][1] * v[1] + m[c][2] * v[2]),
                            None => v,
                        };
                        for c in 0..3 {
                            cell[c] += v[c].max(0.0);
                        }
                        cell[3] += 1.0;
                    }
                }
            }
        });
        let features = sums
            .iter()
            .map(|s| {
                let n = s[3].max(1.0);
                let (r, g, b) = (s[0] / n, s[1] / n, s[2] / n);
                let y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
                let e = 1e-4 + 0.02 * y;
                [
                    y.max(1e-5).log2() as f32,
                    (EDGE_COLOUR as f64 * ((r + e) / (g + e)).log2()) as f32,
                    (EDGE_COLOUR as f64 * ((b + e) / (g + e)).log2()) as f32,
                ]
            })
            .collect();
        Some(Self { width: w, height: h, features })
    }

    /// The guide on a `w × h` grid of the same frame, nearest cell.
    fn resampled(&self, w: usize, h: usize) -> Vec<[f32; 3]> {
        let mut out = Vec::with_capacity(w * h);
        for y in 0..h {
            let gy = ((y as f64 + 0.5) * self.height as f64 / h as f64) as usize;
            for x in 0..w {
                let gx = ((x as f64 + 0.5) * self.width as f64 / w as f64) as usize;
                out.push(self.features[gy.min(self.height - 1) * self.width + gx.min(self.width - 1)]);
            }
        }
        out
    }
}

/// Sums of the guide over rectangles, in constant time.
struct Integral {
    w: usize,
    h: usize,
    sums: Vec<[f64; 3]>,
}

impl Integral {
    fn new(features: &[[f32; 3]], w: usize, h: usize) -> Self {
        let mut sums = vec![[0.0f64; 3]; (w + 1) * (h + 1)];
        for y in 0..h {
            let mut row = [0.0f64; 3];
            for x in 0..w {
                for c in 0..3 {
                    row[c] += features[y * w + x][c] as f64;
                    sums[(y + 1) * (w + 1) + x + 1][c] = sums[y * (w + 1) + x + 1][c] + row[c];
                }
            }
        }
        Self { w, h, sums }
    }

    /// The mean over the square `r` cells either side of `p`, within the grid.
    fn mean(&self, p: [f64; 2], r: f64) -> Option<[f32; 3]> {
        let clamp = |v: f64, n: usize| (v.round().max(0.0) as usize).min(n);
        let (x0, x1) = (clamp(p[0] - r, self.w), clamp(p[0] + r, self.w));
        let (y0, y1) = (clamp(p[1] - r, self.h), clamp(p[1] + r, self.h));
        if x1 <= x0 || y1 <= y0 {
            return None;
        }
        let n = ((x1 - x0) * (y1 - y0)) as f64;
        let at = |x: usize, y: usize| self.sums[y * (self.w + 1) + x];
        let (a, b, c, d) = (at(x1, y1), at(x0, y1), at(x1, y0), at(x0, y0));
        Some(std::array::from_fn(|k| ((a[k] - b[k] - c[k] + d[k]) / n) as f32))
    }
}

/// Points along a stroke (in cells), `step` apart, its ends included.
fn along(points: &[[f64; 2]], step: f64) -> Vec<[f64; 2]> {
    let mut out = Vec::new();
    let Some(&first) = points.first() else { return out };
    out.push(first);
    for pair in points.windows(2) {
        let (a, b) = (pair[0], pair[1]);
        let length = ((b[0] - a[0]).powi(2) + (b[1] - a[1]).powi(2)).sqrt();
        let n = (length / step).ceil().max(1.0) as usize;
        for k in 1..=n {
            let t = k as f64 / n as f64;
            out.push([a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t]);
        }
    }
    out
}

fn smoothstep(t: f64) -> f64 {
    let t = t.clamp(0.0, 1.0);
    t * t * (3.0 - 2.0 * t)
}

fn bounds(points: &[[f64; 2]]) -> [f64; 4] {
    points.iter().fold([f64::INFINITY, f64::INFINITY, f64::NEG_INFINITY, f64::NEG_INFINITY], |b, p| {
        [b[0].min(p[0]), b[1].min(p[1]), b[2].max(p[0]), b[3].max(p[1])]
    })
}

/// The closed curve through `points`, as a dense polygon: each corner
/// rounded, as a card cut with scissors along a pencilled shape.
pub fn smooth_closed(points: &[[f64; 2]]) -> Vec<[f64; 2]> {
    const STEPS: usize = 12;
    let n = points.len();
    if n < 3 {
        return points.to_vec();
    }
    let mut out = Vec::with_capacity(n * STEPS);
    for i in 0..n {
        let p0 = points[(i + n - 1) % n];
        let p1 = points[i];
        let p2 = points[(i + 1) % n];
        let p3 = points[(i + 2) % n];
        for s in 0..STEPS {
            let t = s as f64 / STEPS as f64;
            let (t2, t3) = (t * t, t * t * t);
            let at = |k: usize| {
                0.5 * (2.0 * p1[k]
                    + (-p0[k] + p2[k]) * t
                    + (2.0 * p0[k] - 5.0 * p1[k] + 4.0 * p2[k] - p3[k]) * t2
                    + (-p0[k] + 3.0 * p1[k] - 3.0 * p2[k] + p3[k]) * t3)
            };
            out.push([at(0), at(1)]);
        }
    }
    out
}

/// Even-odd: inside a polygon, whichever way it turns.
fn inside_polygon(polygon: &[[f64; 2]], x: f64, y: f64) -> bool {
    let mut inside = false;
    let n = polygon.len();
    let mut j = n - 1;
    for i in 0..n {
        let (a, b) = (polygon[i], polygon[j]);
        if (a[1] > y) != (b[1] > y) && x < (b[0] - a[0]) * (y - a[1]) / (b[1] - a[1]) + a[0] {
            inside = !inside;
        }
        j = i;
    }
    inside
}

fn segment_distance(a: [f64; 2], b: [f64; 2], x: f64, y: f64) -> f64 {
    let (dx, dy) = (b[0] - a[0], b[1] - a[1]);
    let length2 = dx * dx + dy * dy;
    let t = if length2 > 0.0 { (((x - a[0]) * dx + (y - a[1]) * dy) / length2).clamp(0.0, 1.0) } else { 0.0 };
    let (px, py) = (a[0] + t * dx - x, a[1] + t * dy - y);
    (px * px + py * py).sqrt()
}

/// A Gaussian blur of `sigma` cells, as three box blurs each way, the edges held.
fn blur(data: &mut [f32], width: usize, height: usize, sigma: f64) {
    for radius in box_radii(sigma) {
        if radius == 0 {
            continue;
        }
        let mut line = Vec::new();
        for y in 0..height {
            line.clear();
            line.extend_from_slice(&data[y * width..(y + 1) * width]);
            box_line(&line, &mut data[y * width..(y + 1) * width], radius);
        }
        let mut column = vec![0.0f32; height];
        let mut blurred = vec![0.0f32; height];
        for x in 0..width {
            for y in 0..height {
                column[y] = data[y * width + x];
            }
            box_line(&column, &mut blurred, radius);
            for y in 0..height {
                data[y * width + x] = blurred[y];
            }
        }
    }
}

/// The three box radii whose blurs in turn make a Gaussian of `sigma`.
fn box_radii(sigma: f64) -> [usize; 3] {
    let ideal = (12.0 * sigma * sigma / 3.0 + 1.0).sqrt();
    let mut low = ideal.floor() as i64;
    if low % 2 == 0 {
        low -= 1;
    }
    let low = low.max(1);
    let high = low + 2;
    let m = ((12.0 * sigma * sigma - 3.0 * (low * low) as f64 - 12.0 * low as f64 - 9.0) / (-4.0 * low as f64 - 4.0)).round() as i64;
    std::array::from_fn(|i| (if (i as i64) < m { low } else { high } as usize - 1) / 2)
}

fn box_line(src: &[f32], dst: &mut [f32], radius: usize) {
    let n = src.len();
    let at = |i: i64| src[i.clamp(0, n as i64 - 1) as usize] as f64;
    let r = radius as i64;
    let scale = 1.0 / (2 * r + 1) as f64;
    let mut sum: f64 = (-r..=r).map(at).sum();
    for i in 0..n as i64 {
        dst[i as usize] = (sum * scale) as f32;
        sum += at(i + r + 1) - at(i - r);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_stroke_that_keeps_to_edges_stops_at_the_horizon() {
        use spektrafilm_math::{image::ImageBuf, precision::from_f64};
        // A bright sky over dark ground, the horizon halfway down; a stroke along the sky spilling over it.
        let (w, h) = (300u32, 200u32);
        let data = (0..w * h).flat_map(|i| {
            let v = if i / w < h / 2 { 0.8 } else { 0.05 };
            [v, v, v].map(from_f64)
        });
        let image = ImageBuf::from_data(w, h, data.collect());
        let guide = EdgeGuide::of(&image).unwrap();
        let mut mask = Mask {
            kind: MaskKind::Hand,
            strokes: vec![vec![[0.2, 0.42], [0.8, 0.42]]],
            radius: 0.12,
            stops: 1.0,
            height: 0.002,
            ..Mask::default()
        };
        let at = |cover: &(u32, u32, Vec<f32>), v: f64| cover.2[((v * cover.1 as f64) as usize) * cover.0 as usize + cover.0 as usize / 2];
        let plain = coverage(std::slice::from_ref(&mask), None, w, h, 300);
        assert!(at(&plain, 0.55) > 0.9, "the brush reaches over the horizon");
        mask.keep_to_edges = true;
        let kept = coverage_guided(std::slice::from_ref(&mask), None, w, h, 300, Some(&guide));
        assert!(at(&kept, 0.42) > 0.9, "the sky keeps its burn: {}", at(&kept, 0.42));
        assert!(at(&kept, 0.55) < 0.05, "the ground is left alone: {}", at(&kept, 0.55));
        // Without the photograph the stroke is drawn as painted.
        assert_eq!(coverage_guided(std::slice::from_ref(&mask), None, w, h, 300, None), plain);
    }

    fn wand(stops: f64) -> Mask {
        Mask { kind: MaskKind::Wand, points: vec![[0.5, 0.5]], radii: [0.1, 0.1], stops, height: 0.005, ..Mask::default() }
    }

    #[test]
    fn a_hand_rubbed_out_and_painted_again_covers_again() {
        let line = vec![[0.2, 0.5], [0.8, 0.5]];
        let hand = |erase_at: Vec<usize>, strokes: usize| Mask {
            kind: MaskKind::Hand,
            strokes: vec![line.clone(); strokes],
            erase: vec![vec![[0.4, 0.5], [0.6, 0.5]]],
            erase_at,
            radius: 0.05,
            height: 0.0,
            stops: 1.0,
            ..Mask::default()
        };
        let at = |mask: Mask| ExposureMap::build(&DodgeBurnParams { masks: vec![mask] }, 1000, 1000).unwrap().sample(500.0, 500.0, (1000, 1000));
        // Rubbed out after the only stroke: uncovered.
        assert!((at(hand(vec![1], 1)) - 1.0).abs() < 1e-3);
        // A wand rubbed out in its middle.
        let wand_rubbed = Mask { erase: vec![vec![[0.5, 0.5]]], erase_radius: 0.08, ..wand(1.0) };
        let map = ExposureMap::build(&DodgeBurnParams { masks: vec![wand_rubbed] }, 1000, 1000).unwrap();
        assert!(map.sample(500.0, 500.0, (1000, 1000)) < 1.2);
        // Painted over again after: covered.
        assert!((at(hand(vec![1], 2)) - 2.0).abs() < 1e-3);
        // An older file, no order: the rubbing out comes last.
        assert!((at(hand(vec![], 2)) - 1.0).abs() < 1e-3);
    }

    #[test]
    fn no_masks_make_no_map() {
        assert!(ExposureMap::build(&DodgeBurnParams::default(), 600, 400).is_none());
        let off = DodgeBurnParams { masks: vec![Mask { enabled: false, ..wand(1.0) }, wand(0.0)] };
        assert!(ExposureMap::build(&off, 600, 400).is_none());
    }

    #[test]
    fn a_wand_burns_its_middle_and_leaves_the_rest() {
        let map = ExposureMap::build(&DodgeBurnParams { masks: vec![wand(1.0)] }, 3000, 2000).unwrap();
        assert_eq!((map.width, map.height), (1024, 683));
        assert!((map.sample(1500.0, 1000.0, (3000, 2000)) - 2.0).abs() < 1e-3);
        assert!((map.sample(100.0, 100.0, (3000, 2000)) - 1.0).abs() < 1e-6);
        let inverted = DodgeBurnParams { masks: vec![Mask { invert: true, ..wand(-1.0) }] };
        let map = ExposureMap::build(&inverted, 3000, 2000).unwrap();
        assert!((map.sample(1500.0, 1000.0, (3000, 2000)) - 1.0).abs() < 1e-3);
        assert!((map.sample(100.0, 100.0, (3000, 2000)) - 0.5).abs() < 1e-3);
    }

    #[test]
    fn the_map_is_the_same_at_every_size() {
        let params = DodgeBurnParams {
            masks: vec![Mask {
                kind: MaskKind::Card,
                points: vec![[0.2, 0.2], [0.7, 0.25], [0.6, 0.8], [0.25, 0.7]],
                stops: -0.5,
                height: 0.02,
                ..Mask::default()
            }],
        };
        let big = ExposureMap::build(&params, 6000, 4000).unwrap();
        let small = ExposureMap::build(&params, 600, 400).unwrap();
        for &(fx, fy) in &[(0.3, 0.3), (0.21, 0.5), (0.9, 0.9), (0.45, 0.5)] {
            let a = big.sample(fx * 6000.0 - 0.5, fy * 4000.0 - 0.5, (6000, 4000));
            let b = small.sample(fx * 600.0 - 0.5, fy * 400.0 - 0.5, (600, 400));
            assert!((a - b).abs() < 0.01, "{fx},{fy}: {a} {b}");
        }
    }

    #[test]
    fn a_gradient_fades_from_its_start_to_its_end() {
        let params = DodgeBurnParams {
            masks: vec![Mask { kind: MaskKind::Gradient, points: vec![[0.5, 0.0], [0.5, 0.5]], stops: 1.0, ..Mask::default() }],
        };
        let map = ExposureMap::build(&params, 1000, 1000).unwrap();
        let top = map.sample(500.0, 2.0, (1000, 1000));
        let middle = map.sample(500.0, 250.0, (1000, 1000));
        let bottom = map.sample(500.0, 900.0, (1000, 1000));
        assert!(top > 1.95 && (middle - 2f64.sqrt()).abs() < 0.05 && (bottom - 1.0).abs() < 1e-6, "{top} {middle} {bottom}");
    }

    #[test]
    fn edges_burn_the_border_of_the_print_only() {
        let params = DodgeBurnParams {
            masks: vec![Mask {
                kind: MaskKind::Edges,
                points: vec![[0.1, 0.1], [0.9, 0.1], [0.9, 0.9], [0.1, 0.9]],
                radius: 0.1,
                stops: 1.0,
                ..Mask::default()
            }],
        };
        let map = ExposureMap::build(&params, 1000, 1000).unwrap();
        assert!(map.sample(102.0, 500.0, (1000, 1000)) > 1.9);
        assert!((map.sample(500.0, 500.0, (1000, 1000)) - 1.0).abs() < 1e-6);
    }

    #[test]
    fn a_hand_stroke_covers_its_path() {
        let params = DodgeBurnParams {
            masks: vec![Mask {
                kind: MaskKind::Hand,
                strokes: vec![vec![[0.2, 0.5], [0.8, 0.5]]],
                radius: 0.05,
                stops: 1.0,
                height: 0.0,
                ..Mask::default()
            }],
        };
        let map = ExposureMap::build(&params, 1000, 1000).unwrap();
        assert!((map.sample(500.0, 500.0, (1000, 1000)) - 2.0).abs() < 1e-3);
        assert!((map.sample(500.0, 700.0, (1000, 1000)) - 1.0).abs() < 1e-6);
    }

    #[test]
    fn each_stroke_keeps_the_width_it_was_painted_at() {
        // A narrow stroke at y = 0.3, a wide one at y = 0.7: the brush grew between them.
        let mask = Mask {
            kind: MaskKind::Hand,
            strokes: vec![vec![[0.2, 0.3], [0.8, 0.3]], vec![[0.2, 0.7], [0.8, 0.7]]],
            stroke_radii: vec![0.02, 0.1],
            radius: 0.05,
            stops: 1.0,
            height: 0.0,
            ..Mask::default()
        };
        let map = ExposureMap::build(&DodgeBurnParams { masks: vec![mask.clone()] }, 1000, 1000).unwrap();
        let at = |y: f64| map.sample(500.0, y, (1000, 1000));
        // 0.05 off the narrow stroke: outside it; 0.08 off the wide one: inside.
        assert!((at(350.0) - 1.0).abs() < 1e-3);
        assert!((at(780.0) - 2.0).abs() < 1e-3);
        // An older file, no widths: both at the hand's.
        let old = Mask { stroke_radii: Vec::new(), ..mask };
        let map = ExposureMap::build(&DodgeBurnParams { masks: vec![old] }, 1000, 1000).unwrap();
        assert!((map.sample(500.0, 340.0, (1000, 1000)) - 2.0).abs() < 1e-3);
        assert!((map.sample(500.0, 780.0, (1000, 1000)) - 1.0).abs() < 1e-3);
    }

    #[test]
    fn old_params_read_with_no_masks() {
        let params: DodgeBurnParams = serde_json::from_str("{}").unwrap();
        assert!(params.is_identity());
        let mask: Mask = serde_json::from_str(r#"{"kind":"wand","points":[[0.5,0.5]],"stops":0.5}"#).unwrap();
        assert!(mask.enabled && mask.acts());
    }
}
