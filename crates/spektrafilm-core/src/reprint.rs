//! Qlick Lab: a lab's finished scan (a TIFF or a JPEG of a negative the lab
//! has already scanned, inverted and graded), taken as a print to be made
//! again: a little warmer, a little denser, less hard. No film, no paper, no
//! grain: the picture has had its own.
//!
//! Everything works between the picture's own white and black, as an
//! enlarger's filters do on a paper that has both: a value `v` (sRGB
//! encoded, 0 to 1) becomes `k·v / (1 + (k − 1)·v)`, which moves it by `ln k`
//! along the paper's S-curve. The paper's white and the film's black hold
//! where a plain gain, right for a scene's light, would tint and grey them.
//!
//! In order: the spots mended, black and white, the black and white points,
//! Exposure and the operator's keys with Warmth and Tint (and the dodges and
//! burns), Highlights and Shadows by regions, the curves, then
//! Prep's colour (Color Boost, Saturation, the mixer) and Post's tones.
//!
//! Zero everywhere gives the file back as it is.

use rayon::prelude::*;
use serde::{Deserialize, Serialize};
use spektrafilm_math::{
    colorspace::{RgbColourspace, SRGB, icc_rgb_to_rgb, mat3_vec_f64},
    image::ImageBuf,
    precision::{from_f64, to_f64},
};

use crate::curves::{Curve, CurvePoints, decode, encode, straight};
use crate::dodge_burn::ExposureMap;
use crate::params::{LabKeysParams, RuntimeParams};
use crate::prep::regions;

/// What the photograph is.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ScanKind {
    /// Not a lab's scan: the film develops it.
    #[default]
    Off,
    Color,
    /// Its colours, a cast of the scanner's, are taken out, and nothing puts
    /// any back: every pixel is a pure grey.
    BlackAndWhite,
}

/// Every slider runs from -100 to 100; 0 leaves the picture as it is. The
/// tones and colours that Post and Prep make are kept here too, so a scan's
/// settings and the film's never mix in one photograph ([`lock`]).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ReprintParams {
    pub kind: ScanKind,
    /// What the picture takes as black, channel by channel, encoded: the
    /// film's edge, whose base is the least the film can hold.
    pub black_point: [f32; 3],
    /// What it takes as white, as far under the file's own white (0: that).
    pub white_point: [f32; 3],
    /// In stops, -3 to 3: the density key the other way up, without its
    /// clicks. A stop is six of them.
    pub exposure: f32,
    /// The operator's keys, in clicks ([`LabKeysParams`]).
    pub keys: LabKeysParams,
    /// Up is warmer, down cooler.
    pub warmth: f32,
    /// Up is more magenta, down greener.
    pub tint: f32,
    pub color_boost: f32,
    pub saturation: f32,
    pub brightness: f32,
    pub contrast: f32,
    pub highlights: f32,
    pub shadows: f32,
    pub whites: f32,
    pub blacks: f32,
    /// The curve of all three channels, then each channel's own.
    pub curve: CurvePoints,
    pub curve_red: CurvePoints,
    pub curve_green: CurvePoints,
    pub curve_blue: CurvePoints,
    pub mixer_hue: [f32; 8],
    pub mixer_saturation: [f32; 8],
    pub mixer_luminance: [f32; 8],
    /// [`lock`] has set the rest of the params for the scan.
    #[serde(skip)]
    pub locked: bool,
}

impl Default for ReprintParams {
    fn default() -> Self {
        Self {
            kind: ScanKind::Off,
            black_point: [0.0; 3],
            white_point: [0.0; 3],
            exposure: 0.0,
            keys: LabKeysParams::default(),
            warmth: 0.0,
            tint: 0.0,
            color_boost: 0.0,
            saturation: 0.0,
            brightness: 0.0,
            contrast: 0.0,
            highlights: 0.0,
            shadows: 0.0,
            whites: 0.0,
            blacks: 0.0,
            curve: straight(),
            curve_red: straight(),
            curve_green: straight(),
            curve_blue: straight(),
            mixer_hue: [0.0; 8],
            mixer_saturation: [0.0; 8],
            mixer_luminance: [0.0; 8],
            locked: false,
        }
    }
}

impl ReprintParams {
    pub fn active(&self) -> bool {
        self.kind != ScanKind::Off
    }

    /// Only greys come out.
    pub fn is_grey(&self) -> bool {
        self.kind == ScanKind::BlackAndWhite
    }
}

/// For a lab's scan, sets every other param to what a scan takes, whatever
/// they hold: a recipe, a film or a paper put on it can't develop it. Its
/// tones become Post's and its colours Prep's. Once: the callers that take
/// Post out to show it apart find it as they left it.
pub fn lock(params: &mut RuntimeParams) {
    if !params.reprint.active() || params.reprint.locked {
        return;
    }
    params.reprint.locked = true;
    let defaults = RuntimeParams::default();
    let r = &params.reprint;
    let slider = |v: f32| if v.is_finite() { v.clamp(-100.0, 100.0) } else { 0.0 };
    let color = r.kind == ScanKind::Color;
    params.prep = if color {
        crate::prep::PrepParams {
            color_boost: slider(r.color_boost),
            saturation: slider(r.saturation),
            mixer_hue: r.mixer_hue.map(slider),
            mixer_saturation: r.mixer_saturation.map(slider),
            mixer_luminance: r.mixer_luminance.map(slider),
            ..Default::default()
        }
    } else {
        Default::default()
    };
    params.post = crate::post::PostParams {
        brightness: slider(r.brightness),
        contrast: slider(r.contrast),
        whites: slider(r.whites),
        blacks: slider(r.blacks),
        ..Default::default()
    };
    params.effects = Default::default();
    params.camera = crate::params::CameraParams { auto_exposure: false, ..defaults.camera };
    params.enlarger = defaults.enlarger;
    params.scanner = defaults.scanner;
    params.film_render = defaults.film_render;
    params.film_render.grain.active = false;
    params.film_render.halation.active = false;
    params.print_render = defaults.print_render;
    params.lab_scan = defaults.lab_scan;
    params.io.no_film = true;
    params.io.scan_film = true;
    params.io.as_shot_exposure = false;
    params.io.input_gamut_compress = defaults.io.input_gamut_compress;
    params.io.output_gamut_compress.algorithm = "off".into();
}

/// Warmth and Tint at ±100, along the paper's S-curve.
const WARMTH_REACH: f64 = 0.8;
const TINT_REACH: f64 = 0.5;
/// Rec. 709 luminance.
const LUMA: [f64; 3] = [0.2126, 0.7152, 0.0722];

/// How far each channel moves for Warmth and Tint, the luminance held.
fn filters(warmth: f64, tint: f64) -> [f64; 3] {
    let w = warmth.clamp(-100.0, 100.0) / 100.0 * WARMTH_REACH;
    let t = tint.clamp(-100.0, 100.0) / 100.0 * TINT_REACH;
    let k = [w + t / 2.0, -t, -w + t / 2.0];
    let level = k[0] * LUMA[0] + k[1] * LUMA[1] + k[2] * LUMA[2];
    k.map(|v| v - level)
}

/// A click of a colour key and of the density key, along the paper's S-curve:
/// a stop of the negative's exposure moves the print by 1 there.
const KEY_REACH: f64 = 1.0;
/// The farthest a key goes, in clicks.
const KEY_CLICKS: f32 = 30.0;

/// How far each channel moves for Exposure and the operator's keys: cyan
/// takes red away, magenta green, yellow blue, density all three, which
/// Exposure gives back.
/// The colour keys are off in black and white.
fn key_moves(params: &ReprintParams) -> [f64; 3] {
    let (keys, mono) = (&params.keys, params.is_grey());
    let exposure = if params.exposure.is_finite() { params.exposure.clamp(-3.0, 3.0) as f64 } else { 0.0 };
    let keys = if mono { LabKeysParams { d: keys.d, ..Default::default() } } else { *keys };
    clicks(&keys).map(|moved| moved + exposure * KEY_REACH)
}

/// How far the operator's keys alone move each channel, on a scan as on a
/// print ([`crate::post`]).
pub(crate) fn clicks(keys: &LabKeysParams) -> [f64; 3] {
    let click = |v: f32| if v.is_finite() { v.clamp(-KEY_CLICKS, KEY_CLICKS) } else { 0.0 };
    let keys = LabKeysParams { c: click(keys.c), m: click(keys.m), y: click(keys.y), d: click(keys.d) };
    crate::lab_scan::key_offsets_stops(&keys).map(|stops| -stops * KEY_REACH)
}

/// The least the white point stands above the black.
const LEAST_RANGE: f32 = 0.05;

/// What the black and white points make of each channel's encoded value,
/// tabulated. `None` for a channel they leave alone.
fn entries(params: &ReprintParams) -> [Option<Curve>; 3] {
    let level = |v: f32| if v.is_finite() { v.clamp(0.0, 1.0) } else { 0.0 };
    let (mut black, mut under) = (params.black_point.map(level), params.white_point.map(level));
    if params.is_grey() {
        let one = |v: [f32; 3]| [v[0] * LUMA[0] as f32 + v[1] * LUMA[1] as f32 + v[2] * LUMA[2] as f32; 3];
        (black, under) = (one(black), one(under));
    }
    std::array::from_fn(|c| {
        if black[c] == 0.0 && under[c] == 0.0 {
            return None;
        }
        let range = (1.0 - under[c] - black[c]).max(LEAST_RANGE);
        Some(Curve::tabulate(|v| ((v - black[c]) / range).clamp(0.0, 1.0)))
    })
}

/// `rgb`, linear in `input_color_space`, as the scan's settings see it:
/// encoded sRGB.
pub fn encoded_srgb(rgb: [f64; 3], input_color_space: &str) -> [f32; 3] {
    let to709 = icc_rgb_to_rgb(RgbColourspace::input(input_color_space), &SRGB);
    mat3_vec_f64(&to709, rgb).map(|v| encode(v as f32))
}

/// The Warmth and Tint that make `rgb`, linear in `input_color_space`, a
/// neutral grey under the points, the exposure and the keys of `params`.
/// `None` where the picture holds no colour to read: its white or its black.
pub fn neutral_filters(rgb: [f64; 3], input_color_space: &str, params: &ReprintParams) -> Option<(f64, f64)> {
    let entries = entries(params);
    let keys = key_moves(params);
    let mut v = encoded_srgb(rgb, input_color_space);
    for c in 0..3 {
        if let Some(entry) = &entries[c] {
            v[c] = entry.at(v[c]);
        }
        v[c] = shift(v[c], keys[c].exp() as f32);
    }
    let v = v.map(f64::from);
    if v.iter().any(|v| !v.is_finite() || !(0.02..=0.985).contains(v)) {
        return None;
    }
    let x = v.map(|v| (v / (1.0 - v)).ln());
    let warmth = (x[2] - x[0]) / 2.0 / WARMTH_REACH * 100.0;
    let tint = (x[1] - (x[0] + x[2]) / 2.0) / 1.5 / TINT_REACH * 100.0;
    Some((warmth.clamp(-100.0, 100.0), tint.clamp(-100.0, 100.0)))
}

/// Highlights and Shadows about the middle of the encoded scale, in the same
/// units as the filters; regions are read by [`regions::Guide`].
#[derive(Debug, Clone, Copy)]
struct Tones {
    highlights: f64,
    shadows: f64,
}

/// The most ±100 moves a bright or a deep region, and over what distance
/// from the middle it comes in.
const TONE_REACH: f64 = 1.3;
const TONE_SOFTNESS: f64 = 0.6;

impl Tones {
    fn new(highlights: f32, shadows: f32) -> Option<Self> {
        let amount = |v: f32| if v.is_finite() { v.clamp(-100.0, 100.0) as f64 / 100.0 * TONE_REACH } else { 0.0 };
        let tones = Self { highlights: amount(highlights), shadows: amount(shadows) };
        (tones.highlights != 0.0 || tones.shadows != 0.0).then_some(tones)
    }
}

impl regions::Moves for Tones {
    fn stops(&self, g: f64) -> f64 {
        let t = g.abs() / TONE_SOFTNESS;
        let amount = if g > 0.0 { self.highlights } else { self.shadows };
        amount * (1.0 - (1.0 + t) * (-t).exp())
    }
    fn least_slope(&self) -> f64 {
        // Highlights taken down and shadows opened flatten the curve most one softness from the middle.
        let most = (-self.highlights).max(self.shadows).max(0.0);
        1.0 - most / (std::f64::consts::E * TONE_SOFTNESS)
    }
}

/// `v` moved by `ln k` along the paper's S-curve; 0 and 1 stay. Beyond them
/// (a wide-gamut colour) it goes on along the curve's end.
pub(crate) fn shift(v: f32, k: f32) -> f32 {
    if v <= 0.0 {
        v * k
    } else if v >= 1.0 {
        1.0 + (v - 1.0) / k
    } else {
        k * v / (1.0 + (k - 1.0) * v)
    }
}

/// Where a region stands on the paper's S-curve, 0 in the middle. Read on the
/// power norm, as Prep's regions are, so a blue sky stands with its clouds.
fn reading(encoded: [f32; 3]) -> f32 {
    let [r, g, b] = encoded.map(|v| decode(v.max(0.0)));
    let squares = r * r + g * g + b * b;
    let norm = if squares > 0.0 { (r * r * r + g * g * g + b * b * b) / squares } else { 0.0 };
    let v = encode(norm).clamp(1e-3, 1.0 - 1e-3);
    (v / (1.0 - v)).ln()
}

/// The scan's own corrections on linear pixels in `input_color_space`, given
/// back in it. `local`: the dodges and burns.
pub fn apply(image: &mut ImageBuf, params: &ReprintParams, input_color_space: &str, local: Option<&ExposureMap>) -> Result<(), String> {
    let mono = params.is_grey();
    let color = |v: f32| if v.is_finite() && !mono { v as f64 } else { 0.0 };
    let entries = entries(params);
    let keys = key_moves(params);
    let filters = filters(color(params.warmth), color(params.tint));
    let filters: [f64; 3] = std::array::from_fn(|c| filters[c] + keys[c]);
    let filtered = filters.iter().any(|&k| k != 0.0) || entries.iter().any(Option::is_some);
    let tones = Tones::new(params.highlights, params.shadows);
    let curve = Curve::new(&params.curve);
    let channels = [&params.curve_red, &params.curve_green, &params.curve_blue].map(|points| if mono { None } else { Curve::new(points) });
    if !mono && !filtered && tones.is_none() && local.is_none() && curve.is_none() && channels.iter().all(Option::is_none) {
        return Ok(());
    }
    let (w, h) = (image.width as usize, image.height as usize);
    if w == 0 || h == 0 || image.data.len() != w * h * 3 {
        return Err("Invalid scan dimensions".into());
    }
    let space = RgbColourspace::input(input_color_space);
    let (to709, from709) = (icc_rgb_to_rgb(space, &SRGB), icc_rgb_to_rgb(&SRGB, space));
    let same = space.name == SRGB.name;
    let gains = filters.map(|k| k.exp() as f32);
    let sampler = local.map(|map| map.sampler(0, 0, image.width, (image.width, image.height)));
    let mut encoded = vec![[0.0f32; 3]; w * h];
    encoded.par_chunks_mut(w).zip(image.data.par_chunks(w * 3)).enumerate().for_each(|(y, (row, pixels))| {
        for (x, (out, p)) in row.iter_mut().zip(pixels.chunks_exact(3)).enumerate() {
            let mut rgb = [to_f64(p[0]), to_f64(p[1]), to_f64(p[2])];
            if !same {
                rgb = mat3_vec_f64(&to709, rgb);
            }
            if mono {
                rgb = [rgb[0] * LUMA[0] + rgb[1] * LUMA[1] + rgb[2] * LUMA[2]; 3];
            }
            let mut v = rgb.map(|v| encode(v as f32));
            // The paper takes more exposure under a burn: the picture less light.
            let (light, contrast) = sampler.as_ref().map_or((1.0, 1.0), |s| {
                let (gain, contrast) = s.local(x, y);
                (1.0 / gain.max(1e-6) as f32, contrast as f32)
            });
            for c in 0..3 {
                if let Some(entry) = &entries[c] {
                    v[c] = entry.at(v[c]);
                }
                if contrast != 1.0 && v[c] > 0.0 && v[c] < 1.0 {
                    v[c] = 1.0 / (1.0 + ((1.0 - v[c]) / v[c]).powf(contrast));
                }
                v[c] = shift(v[c], gains[c] * light);
            }
            *out = v;
        }
    });
    if let Some(tones) = tones {
        let readings: Vec<f32> = encoded.par_iter().map(|&v| reading(v)).collect();
        let guide = regions::Guide::new(&readings, w, h, tones)?;
        encoded.par_chunks_mut(w).zip(readings.par_chunks(w)).enumerate().for_each(|(y, (row, own))| {
            for (x, (v, &r)) in row.iter_mut().zip(own).enumerate() {
                let k = guide.at(x, y, r).exp();
                *v = v.map(|v| shift(v, k));
            }
        });
    }
    let finite = image
        .data
        .par_chunks_mut(3)
        .zip(encoded.par_iter())
        .map(|(px, &v)| {
            let mut v = v;
            for c in 0..3 {
                if let Some(curve) = &curve {
                    v[c] = curve.at(v[c]);
                }
                if let Some(own) = &channels[c] {
                    v[c] = own.at(v[c]);
                }
            }
            let rgb = v.map(|v| decode(v) as f64);
            let rgb = if same { rgb } else { mat3_vec_f64(&from709, rgb) };
            px.copy_from_slice(&rgb.map(from_f64));
            rgb.iter().all(|v| v.is_finite())
        })
        .reduce(|| true, |a, b| a && b);
    if finite { Ok(()) } else { Err("The scan holds values that aren't numbers".into()) }
}

/// The long side the points are read at, and how deep from the picture's
/// sides the film's edge is looked for.
const READ_LONG: usize = 768;
const EDGE_DEPTH: f64 = 0.08;
/// The edge is one tone, within this of its darkest; it shows on at least
/// this share of the sides.
const EDGE_TONE: f32 = 8.0 / 255.0;
const EDGE_SHARE: f64 = 0.15;
/// The most of the picture the automatic points leave without detail.
const POINT_CLIP: f64 = 0.005;
/// The darkest automatic white, the lightest automatic black: a night stays
/// a night, a fog a fog.
const LEAST_WHITE: f32 = 0.7;
const MOST_BLACK: f32 = 0.3;

fn mean(v: [f32; 3]) -> f32 {
    (v[0] + v[1] + v[2]) / 3.0
}

fn quantile(values: &mut [f32], q: f64) -> f32 {
    let at = ((values.len() - 1) as f64 * q).round() as usize;
    *values.select_nth_unstable_by(at, f32::total_cmp).1
}

/// The black and the white points of a scan, read on the whole file (before
/// any crop), as `black_point` and `white_point` take them.
///
/// The black is the film's edge: outside the frame the negative is bare base,
/// the least it can hold, so nothing exposed prints darker. Where that would
/// still cost the picture's deepest tones (the lab's own local corrections
/// push some under it), it comes back until it doesn't, keeping its tint.
/// Without an edge in sight, the picture's own darkest tone, tint left alone.
/// The white is the picture's brightest tone, one for all channels: its
/// colour is the light's.
pub fn auto_points(image: &ImageBuf, linear: impl Fn([f64; 3]) -> [f64; 3] + Sync, input_color_space: &str) -> Option<([f32; 3], [f32; 3])> {
    let (w, h) = (image.width as usize, image.height as usize);
    if w < 64 || h < 64 || image.data.len() != w * h * 3 {
        return None;
    }
    let to709 = icc_rgb_to_rgb(RgbColourspace::input(input_color_space), &SRGB);
    let cell = (w.max(h) as f64 / READ_LONG as f64).max(1.0);
    let (rw, rh) = ((w as f64 / cell) as usize, (h as f64 / cell) as usize);
    // At most 16 pixels of each cell: enough to average the grain out.
    let step = (cell / 4.0).ceil() as usize;
    let small: Vec<[f32; 3]> = (0..rw * rh)
        .into_par_iter()
        .map(|i| {
            let from = |k: usize| (k as f64 * cell) as usize;
            let (x, y) = (i % rw, i / rw);
            let mut sum = [0.0f32; 3];
            let mut count = 0.0;
            for py in (from(y)..from(y + 1).max(from(y) + 1).min(h)).step_by(step) {
                for px in (from(x)..from(x + 1).max(from(x) + 1).min(w)).step_by(step) {
                    let p = &image.data[(py * w + px) * 3..][..3];
                    let v = mat3_vec_f64(&to709, linear([to_f64(p[0]), to_f64(p[1]), to_f64(p[2])]));
                    for c in 0..3 {
                        sum[c] += encode(v[c] as f32).clamp(0.0, 1.0);
                    }
                    count += 1.0;
                }
            }
            sum.map(|v| v / count)
        })
        .collect();
    let depth = (rw.max(rh) as f64 * EDGE_DEPTH) as usize;
    // Every place along the four sides, its darkest tone going in.
    let mut sides: Vec<[f32; 3]> = Vec::new();
    let mut side = |length: usize, at: &dyn Fn(usize, usize) -> usize| {
        for along in (length / 20).max(1)..length - (length / 20).max(1) {
            let tones = (0..depth).map(|d| {
                let three = [along - 1, along, along + 1].map(|a| small[at(a, d)]);
                std::array::from_fn(|c| (three[0][c] + three[1][c] + three[2][c]) / 3.0)
            });
            sides.extend(tones.min_by(|a: &[f32; 3], b| mean(*a).total_cmp(&mean(*b))));
        }
    };
    side(rh, &|a, d| a * rw + d);
    side(rh, &|a, d| a * rw + rw - 1 - d);
    side(rw, &|a, d| d * rw + a);
    side(rw, &|a, d| (rh - 1 - d) * rw + a);
    let mut lumas: Vec<f32> = sides.iter().map(|&v| mean(v)).collect();
    let darkest = quantile(&mut lumas, 0.05);
    let edge: Vec<[f32; 3]> = sides.iter().copied().filter(|&v| (mean(v) - darkest).abs() <= EDGE_TONE).collect();
    let shown = edge.len() as f64 >= EDGE_SHARE * sides.len() as f64;

    let (dx, dy) = ((rw as f64 * EDGE_DEPTH) as usize, (rh as f64 * EDGE_DEPTH) as usize);
    let inside: Vec<[f32; 3]> = (dy..rh - dy).flat_map(|y| small[y * rw + dx..(y + 1) * rw - dx].iter().copied()).collect();
    let mut tones: Vec<f32> = inside.iter().map(|&v| mean(v)).collect();
    let deepest = quantile(&mut tones, POINT_CLIP).min(MOST_BLACK);
    let mut black = [deepest; 3];
    if shown {
        let base: [f32; 3] = std::array::from_fn(|c| quantile(&mut edge.iter().map(|v| v[c]).collect::<Vec<_>>(), 0.5));
        let level = mean(base);
        // An edge lighter than most of the picture isn't one.
        if level <= MOST_BLACK {
            let keep = if level > deepest { deepest / level } else { 1.0 };
            black = base.map(|v| v * keep);
        }
    }
    let mut tops: Vec<f32> = inside.iter().map(|v| v[0].max(v[1]).max(v[2])).collect();
    let white = quantile(&mut tops, 1.0 - POINT_CLIP).max(LEAST_WHITE);
    Some((black, [1.0 - white; 3]))
}

/// The scan as the lab prints it again, linear in the input colour space:
/// spotted, [`apply`], then Prep's colour. `params` are [`lock`]ed.
pub fn develop(image: ImageBuf, params: &RuntimeParams, local: Option<&ExposureMap>) -> Result<ImageBuf, String> {
    let mut plain = params.clone();
    plain.prep = Default::default();
    let mut image = crate::stages::filming::prepare_input(image, &plain, 0.0)?;
    apply(&mut image, &params.reprint, &params.io.input_color_space, local)?;
    crate::prep::apply_linear(&mut image, &params.prep, &params.io.input_color_space)?;
    Ok(image)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::prep::regions::Moves;

    fn picture(encoded: &[[f32; 3]]) -> ImageBuf {
        let data = encoded.iter().flatten().map(|&v| from_f64(decode(v) as f64)).collect();
        ImageBuf::from_data(encoded.len() as u32, 1, data)
    }

    fn made(encoded: &[[f32; 3]], f: impl FnOnce(&mut ReprintParams)) -> Vec<[f32; 3]> {
        let mut params = ReprintParams { kind: ScanKind::Color, ..Default::default() };
        f(&mut params);
        let mut image = picture(encoded);
        apply(&mut image, &params, "sRGB", None).unwrap();
        image.data.chunks_exact(3).map(|p| [p[0], p[1], p[2]].map(|v| encode(to_f64(v) as f32))).collect()
    }

    #[test]
    fn zero_gives_the_file_back() {
        let before = picture(&[[0.2, 0.5, 0.9], [0.0, 0.0, 0.0], [1.0, 1.0, 1.0]]);
        let mut after = before.clone();
        apply(&mut after, &ReprintParams { kind: ScanKind::Color, ..Default::default() }, "sRGB", None).unwrap();
        assert_eq!(before.data, after.data);
    }

    #[test]
    fn every_slider_holds_white_and_black() {
        for (warmth, tint, highlights, shadows) in [(100., 0., 0., 0.), (-100., 100., 0., 0.), (0., 0., -100., 100.), (0., 0., 100., -100.)] {
            let out = made(&[[0.0; 3], [1.0; 3]], |p| {
                (p.warmth, p.tint, p.highlights, p.shadows) = (warmth, tint, highlights, shadows)
            });
            assert!(out[0].iter().all(|v| v.abs() < 1e-5), "{out:?}");
            assert!(out[1].iter().all(|v| (v - 1.0).abs() < 1e-5), "{out:?}");
        }
    }

    #[test]
    fn warmth_warms_and_tint_turns_magenta() {
        let grey = [[0.5f32; 3]];
        let warm = made(&grey, |p| p.warmth = 40.0)[0];
        assert!(warm[0] > warm[1] && warm[1] > warm[2], "{warm:?}");
        let magenta = made(&grey, |p| p.tint = 40.0)[0];
        assert!(magenta[1] < magenta[0] && (magenta[0] - magenta[2]).abs() < 1e-5, "{magenta:?}");
    }

    #[test]
    fn the_point_picked_comes_out_grey() {
        for cast in [[0.62f32, 0.55, 0.44], [0.3, 0.36, 0.41], [0.8, 0.78, 0.83]] {
            let linear = cast.map(|v| decode(v) as f64);
            let (warmth, tint) = neutral_filters(linear, "sRGB", &ReprintParams::default()).unwrap();
            let out = made(&[cast], |p| (p.warmth, p.tint) = (warmth as f32, tint as f32))[0];
            assert!((out[0] - out[1]).abs() < 1e-3 && (out[1] - out[2]).abs() < 1e-3, "{cast:?} -> {out:?}");
        }
        assert!(neutral_filters([1.0; 3], "sRGB", &ReprintParams::default()).is_none());
        assert!(neutral_filters([0.0; 3], "sRGB", &ReprintParams::default()).is_none());
    }

    #[test]
    fn the_point_picked_comes_out_grey_under_the_other_settings() {
        let set = |p: &mut ReprintParams| {
            (p.black_point, p.white_point, p.exposure) = ([0.06, 0.08, 0.05], [0.02, 0.03, 0.04], 0.4);
            p.keys = LabKeysParams { c: 2.0, m: -1.0, y: 3.0, d: 2.0 };
        };
        let cast = [0.55f32, 0.5, 0.42];
        let mut params = ReprintParams { kind: ScanKind::Color, ..Default::default() };
        set(&mut params);
        let (warmth, tint) = neutral_filters(cast.map(|v| decode(v) as f64), "sRGB", &params).unwrap();
        let out = made(&[cast], |p| {
            set(p);
            (p.warmth, p.tint) = (warmth as f32, tint as f32);
        })[0];
        assert!((out[0] - out[1]).abs() < 2e-3 && (out[1] - out[2]).abs() < 2e-3, "{out:?}");
    }

    #[test]
    fn the_points_make_black_and_white_of_what_they_name() {
        let edge = [0.12f32, 0.16, 0.1];
        let top = [0.95f32, 0.93, 0.9];
        let out = made(&[edge, top, [0.05; 3], [0.5; 3]], |p| (p.black_point, p.white_point) = (edge, top.map(|v| 1.0 - v)));
        assert!(out[0].iter().all(|v| v.abs() < 2e-3), "{out:?}");
        assert!(out[1].iter().all(|v| (v - 1.0).abs() < 2e-3), "{out:?}");
        assert!(out[2].iter().all(|v| v.abs() < 1e-6), "{out:?}");
        // In black and white they stay one tone.
        let grey = made(&[[0.5; 3]], |p| (p.kind, p.black_point) = (ScanKind::BlackAndWhite, edge))[0];
        assert!((grey[0] - grey[2]).abs() < 1e-5, "{grey:?}");
        // Points crossed over leave a picture, not a fault.
        assert!(made(&[[0.5; 3]], |p| (p.black_point, p.white_point) = ([1.0; 3], [1.0; 3]))[0].iter().all(|v| v.is_finite()));
    }

    #[test]
    fn exposure_is_the_density_key_without_its_clicks() {
        let tones: Vec<[f32; 3]> = (0..=200).map(|i| i as f32 / 200.0).map(|v| [v, v * 0.8, (v * 1.1).min(1.0)]).collect();
        for kind in [ScanKind::Color, ScanKind::BlackAndWhite] {
            for (stops, clicks) in [(1.0, -6.0), (-0.5, 3.0), (3.0, -18.0)] {
                let exposed = made(&tones, |p| (p.kind, p.exposure) = (kind, stops));
                let keyed = made(&tones, |p| (p.kind, p.keys.d) = (kind, clicks));
                assert!(exposed.iter().flatten().zip(keyed.iter().flatten()).all(|(a, b)| (a - b).abs() < 1e-5), "{stops} stops");
                // One takes the other back.
                let none = made(&tones, |p| (p.kind, p.exposure, p.keys.d) = (kind, stops, -clicks));
                let plain = made(&tones, |p| p.kind = kind);
                assert!(none.iter().flatten().zip(plain.iter().flatten()).all(|(a, b)| (a - b).abs() < 1e-5), "{stops} stops");
            }
        }
        // White and black hold, and every tone stays apart.
        let greys: Vec<[f32; 3]> = (0..=200).map(|i| [i as f32 / 200.0; 3]).collect();
        for stops in [-3.0, -1.0, 1.0, 3.0] {
            let out = made(&greys, |p| p.exposure = stops);
            assert!(out[0][0].abs() < 1e-5 && (out[200][0] - 1.0).abs() < 1e-5, "{stops} stops");
            assert!(out.windows(2).all(|w| w[1][0] > w[0][0]), "{stops} stops");
            assert!((out[100][0] > 0.5) == (stops > 0.0));
        }
    }

    #[test]
    fn the_keys_add_the_colour_they_name() {
        let key = |f: fn(&mut LabKeysParams)| made(&[[0.5f32; 3], [0.0; 3], [1.0; 3]], |p| f(&mut p.keys));
        let (c, m, y, d) = (key(|k| k.c = 4.0), key(|k| k.m = 4.0), key(|k| k.y = 4.0), key(|k| k.d = 4.0));
        assert!(c[0][0] < 0.49 && (c[0][1] - 0.5).abs() < 1e-4 && (c[0][2] - 0.5).abs() < 1e-4, "{c:?}");
        assert!(m[0][1] < 0.49 && y[0][2] < 0.49);
        assert!(d[0].iter().all(|v| *v < 0.4) && d[0][0] == d[0][2], "{d:?}");
        for out in [c, m, y, d] {
            assert!(out[1].iter().all(|v| v.abs() < 1e-5) && out[2].iter().all(|v| (v - 1.0).abs() < 1e-5), "the paper's ends hold");
        }
    }

    /// A frame in its film's edge, the edge in the scanner's white surround.
    fn framed(edge: Option<[f32; 3]>, scene: impl Fn(usize, usize) -> [f32; 3]) -> ImageBuf {
        let (w, h) = (900, 600);
        let pixels: Vec<[f32; 3]> = (0..w * h)
            .map(|i| {
                let (x, y) = (i % w, i / w);
                let from = x.min(y).min(w - 1 - x).min(h - 1 - y);
                match edge {
                    Some(_) if from < 6 => [1.0; 3],
                    Some(edge) if from < 20 => edge,
                    _ => scene(x, y),
                }
            })
            .collect();
        let data = pixels.iter().flatten().map(|&v| from_f64(decode(v) as f64)).collect();
        ImageBuf::from_data(w as u32, h as u32, data)
    }

    #[test]
    fn the_automatic_black_is_the_films_edge() {
        let ramp = |low: f32, high: f32| move |x: usize, _: usize| [low + (high - low) * x as f32 / 900.0; 3];
        let read = |image: &ImageBuf| auto_points(image, |v| v, "sRGB").unwrap();
        let edge = [0.11f32, 0.14, 0.09];
        let (black, white) = read(&framed(Some(edge), ramp(0.2, 0.9)));
        assert!((0..3).all(|c| (black[c] - edge[c]).abs() < 0.01), "{black:?}");
        // The brightest tone away from the sides, where the surround is.
        assert!((white[0] - 0.16).abs() < 0.02, "{white:?}");
        // The lab pushed the picture's shadows under the edge: they keep their detail.
        let hole = |x: usize, y: usize| if (300..500).contains(&x) && (200..400).contains(&y) { [0.05; 3] } else { [0.5; 3] };
        let (black, _) = read(&framed(Some(edge), hole));
        assert!((mean(black) - 0.05).abs() < 0.01 && black[1] > black[0] && black[0] > black[2], "{black:?}");
        // Cut to the picture: its own darkest tone, tint left alone.
        let (black, _) = read(&framed(None, ramp(0.2, 0.9)));
        assert!((0.19..0.28).contains(&black[0]) && black[0] == black[2], "{black:?}");
        // A night isn't made a day.
        let (_, white) = read(&framed(Some([0.02; 3]), ramp(0.03, 0.3)));
        assert!((white[0] - 0.3).abs() < 1e-3, "{white:?}");
        assert!(auto_points(&ImageBuf::from_data(8, 8, vec![from_f64(0.5); 192]), |v| v, "sRGB").is_none());
    }

    #[test]
    fn a_black_and_white_scan_is_pure_grey_whatever_is_set() {
        let cast = [[0.52f32, 0.5, 0.48], [0.2, 0.19, 0.21], [0.9, 0.1, 0.3]];
        let plain = made(&cast, |p| p.kind = ScanKind::BlackAndWhite);
        let set = made(&cast, |p| {
            (p.kind, p.warmth, p.tint) = (ScanKind::BlackAndWhite, 60.0, -30.0);
            p.keys = LabKeysParams { c: 9.0, m: -4.0, y: 6.0, d: 0.0 };
            p.curve_red = vec![[0.0, 0.3], [1.0, 1.0]];
        });
        assert_eq!(plain, set, "colours change nothing");
        let denser = made(&cast, |p| (p.kind, p.keys.d) = (ScanKind::BlackAndWhite, 4.0));
        assert!(denser[0][0] < plain[0][0]);
        // To the last bit in the file, whatever its colour space.
        for space in ["sRGB", "Display P3", "ProPhoto RGB", "Adobe RGB (1998)"] {
            let mut params = RuntimeParams::default();
            params.reprint = ReprintParams { kind: ScanKind::BlackAndWhite, brightness: 20.0, contrast: 15.0, ..Default::default() };
            params.io.output_color_space = space.into();
            lock(&mut params);
            let data = cast.iter().flatten().map(|&v| from_f64(decode(v) as f64)).collect();
            let gamut = crate::gamut_compression::OutputGamutCompress::identity();
            let mut out = crate::stages::no_film::output(develop(ImageBuf::from_data(3, 1, data), &params, None).unwrap(), &params, &gamut);
            crate::post::PostProcess::new(&params.post, params.io.output_cctf_encoding, space).apply(&mut out);
            assert!(out.data.chunks(3).all(|p| p[0] == p[1] && p[1] == p[2]), "{space}: {:?}", out.data);
        }
    }

    #[test]
    fn highlights_and_shadows_keep_the_order_of_tones() {
        for (h, s) in [(-100., 100.), (100., -100.), (-100., 0.), (0., 100.)] {
            let tones = Tones::new(h, s).unwrap();
            assert!(tones.least_slope() > 0.15);
            let mut last = f64::MIN;
            for i in -700..=700 {
                let g = i as f64 / 100.0;
                let out = g + tones.stops(g);
                assert!(out > last);
                last = out;
            }
        }
        let greys: Vec<[f32; 3]> = (0..=100).map(|i| [i as f32 / 100.0; 3]).collect();
        let out = made(&greys, |p| p.highlights = -80.0);
        assert!(out[85][0] < 0.8, "{:?}", out[85]);
        assert!((out[20][0] - 0.2).abs() < 0.02, "{:?}", out[20]);
    }

    #[test]
    fn nothing_put_on_a_scan_develops_it() {
        let mut params = RuntimeParams::default();
        params.reprint = ReprintParams { kind: ScanKind::Color, brightness: 20.0, saturation: 10.0, ..Default::default() };
        params.prep.exposure_ev = 2.0;
        params.post.contrast = 50.0;
        params.print_render.tone.contrast = 40.0;
        params.lab_scan.active = true;
        lock(&mut params);
        assert!(params.io.no_film && params.io.scan_film && !params.lab_scan.active);
        assert_eq!((params.prep.exposure_ev, params.prep.saturation), (0.0, 10.0));
        assert_eq!((params.post.contrast, params.post.brightness), (0.0, 20.0));
        assert!(!params.film_render.grain.active && !params.camera.auto_exposure);
        // Post taken out to be shown apart isn't put back.
        params.post = Default::default();
        lock(&mut params);
        assert!(params.post.is_identity());
        // A photograph that isn't a scan is left alone.
        let mut film = RuntimeParams::default();
        film.prep.exposure_ev = 1.0;
        lock(&mut film);
        assert!(film.prep.exposure_ev == 1.0 && !film.io.no_film);
    }
}
