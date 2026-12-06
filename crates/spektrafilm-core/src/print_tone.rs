//! Qlick Lab: tone on the print. Develop's Tone works either on the scene,
//! before the film (Prep's Highlights, Shadows, Contrast, Lift and Gain), or,
//! as at the enlarger, on the print: Contrast is the paper's grade, and
//! Brightness, Shadows and Highlights move the print's own lightness, from
//! paper black to paper white, without moving either.
//!
//! The grade scales the paper's characteristic curve along its log exposure
//! axis about mid-grey (log exposure 0, where the enlarger prints a mid-grey
//! negative). Brightness, Shadows and Highlights reshape lightness (L*, from
//! the paper's own density range) and come back as one density offset added
//! to the three dye layers, looked up from their mean, so the hue holds.
use serde::{Deserialize, Serialize};
use spektrafilm_math::image::ImageBuf;
use spektrafilm_math::precision::{from_f64, to_f64};

use crate::params::RuntimeParams;
use crate::profile::Profile;

/// Where Develop's Tone works.
pub const SCENE: &str = "scene";
pub const PRINT: &str = "print";

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
pub struct PrintToneParams {
    /// [`SCENE`] (Prep's tone, before the film) or [`PRINT`] (these).
    #[serde(default = "default_mode")]
    pub mode: String,
    /// The paper's grade, -100 (soft) to 100 (hard).
    #[serde(default)]
    pub contrast: f64,
    /// -100 to 100 each, lighter above 0.
    #[serde(default)]
    pub brightness: f64,
    #[serde(default)]
    pub shadows: f64,
    #[serde(default)]
    pub highlights: f64,
}

fn default_mode() -> String {
    SCENE.into()
}

impl Default for PrintToneParams {
    fn default() -> Self {
        Self {
            mode: default_mode(),
            contrast: 0.0,
            brightness: 0.0,
            shadows: 0.0,
            highlights: 0.0,
        }
    }
}

impl PrintToneParams {
    fn lightness_identity(&self) -> bool {
        self.brightness == 0.0 && self.shadows == 0.0 && self.highlights == 0.0
    }
}

/// Whether Tone works on the print: asked for, and there is a print (a film
/// scanned as it is has no paper).
pub fn on_print(params: &RuntimeParams) -> bool {
    params.print_render.tone.mode == PRINT && !params.io.scan_film
}

/// Leaves only the tone of the mode in force: on the print, Prep's scene
/// tone is set aside; on the scene, the print's. Both stay in the edit, so
/// switching back finds them; the render only reads the ones shown.
pub fn apply_mode(params: &mut RuntimeParams) {
    if on_print(params) {
        let prep = &mut params.prep;
        (prep.highlights, prep.shadows, prep.contrast, prep.lift, prep.gain) = (0.0, 0.0, 0.0, 0.0, 0.0);
    } else {
        let tone = &mut params.print_render.tone;
        (tone.contrast, tone.brightness, tone.shadows, tone.highlights) = (0.0, 0.0, 0.0, 0.0);
    }
}

/// The paper's grade for Contrast: the slope its curve is scaled by, 0.6
/// (soft) at -100 to 1.6 (hard) at 100, 1 at 0.
pub fn grade_slope(contrast: f64) -> f64 {
    let c = contrast.clamp(-100.0, 100.0) / 100.0;
    if c >= 0.0 { 1.0 + 0.6 * c } else { 1.0 + 0.4 * c }
}

/// [`grade_slope`]'s inverse, for the meter.
pub fn grade_contrast(slope: f64) -> f64 {
    let c = if slope >= 1.0 { (slope - 1.0) / 0.6 } else { (slope - 1.0) / 0.4 };
    (c * 100.0).clamp(-100.0, 100.0)
}

/// The paper's density curves the print develops with: the profile's fitted
/// model (morphed when asked) or its stored curves, at the grade Contrast
/// asks for on the print.
pub fn paper_curves(print: &Profile, params: &RuntimeParams, log_exposure: &[f64]) -> Vec<[f64; 3]> {
    let morph = &params.print_render.density_curves_morph;
    let curves = match print.data.density_curves_model.as_ref() {
        Some(model) => crate::print_morph::morph_density_curves(log_exposure, model, morph, print.is_positive())
            .unwrap_or_else(|e| {
                tracing::error!(error = %e, "print-curve model eval failed; using stored curves");
                print.density_curves_f64()
            }),
        None => print.density_curves_f64(),
    };
    graded(&curves, log_exposure, params.print_render.tone.contrast)
}

/// `curves` at the grade `contrast` asks for: each read at mid-grey plus the
/// distance from it times the slope, so mid-grey prints as before.
pub fn graded(curves: &[[f64; 3]], log_exposure: &[f64], contrast: f64) -> Vec<[f64; 3]> {
    if contrast == 0.0 {
        return curves.to_vec();
    }
    let slope = grade_slope(contrast);
    log_exposure
        .iter()
        .map(|&x| {
            let at = x * slope;
            std::array::from_fn(|c| interp(log_exposure, curves, c, at))
        })
        .collect()
}

/// Linear interpolation of channel `c` of `curves` at `x`, held at the ends;
/// NaN samples are passed over.
fn interp(xs: &[f64], curves: &[[f64; 3]], c: usize, x: f64) -> f64 {
    let points: Vec<(f64, f64)> =
        xs.iter().zip(curves).map(|(&x, row)| (x, row[c])).filter(|(x, y)| x.is_finite() && y.is_finite()).collect();
    let (Some(first), Some(last)) = (points.first(), points.last()) else { return f64::NAN };
    if x <= first.0 {
        return first.1;
    }
    if x >= last.0 {
        return last.1;
    }
    let i = points.partition_point(|p| p.0 <= x).clamp(1, points.len() - 1);
    let ((x0, y0), (x1, y1)) = (points[i - 1], points[i]);
    if x1 == x0 { y0 } else { y0 + (y1 - y0) * (x - x0) / (x1 - x0) }
}

/// CIE L* of a relative luminance.
fn lstar(y: f64) -> f64 {
    let e = (6.0f64 / 29.0).powi(3);
    let f = if y > e { y.cbrt() } else { y / (3.0 * (6.0f64 / 29.0).powi(2)) + 4.0 / 29.0 };
    116.0 * f - 16.0
}

/// [`lstar`]'s inverse.
fn luminance(l: f64) -> f64 {
    let f = (l + 16.0) / 116.0;
    if f > 6.0 / 29.0 { f.powi(3) } else { 3.0 * (6.0f64 / 29.0).powi(2) * (f - 4.0 / 29.0) }
}

/// The paper's lightness scale: 0 at paper black, 1 at paper white, linear
/// in L* of the light the print reflects (relative to its white).
#[derive(Debug, Clone, Copy)]
pub struct PaperScale {
    /// Paper white's and paper black's mean dye density.
    pub white: f64,
    pub black: f64,
    black_lstar: f64,
}

impl PaperScale {
    /// The scale of the paper whose density `curves` are given: their mean's
    /// lowest and highest density.
    pub fn new(curves: &[[f64; 3]]) -> Option<Self> {
        let (white, black) = curves
            .iter()
            .map(|r| (r[0] + r[1] + r[2]) / 3.0)
            .filter(|d| d.is_finite())
            .fold((f64::INFINITY, f64::NEG_INFINITY), |(lo, hi), d| (lo.min(d), hi.max(d)));
        (black - white > 1e-3).then(|| Self { white, black, black_lstar: lstar(10f64.powf(-(black - white))) })
    }

    pub fn lightness(&self, density: f64) -> f64 {
        let l = lstar(10f64.powf(-(density - self.white)));
        ((l - self.black_lstar) / (100.0 - self.black_lstar)).clamp(0.0, 1.0)
    }

    pub fn density(&self, lightness: f64) -> f64 {
        let l = self.black_lstar + lightness.clamp(0.0, 1.0) * (100.0 - self.black_lstar);
        self.white - luminance(l).max(1e-12).log10()
    }

    /// Where L* `l` (from 0, paper black, to 100) sits on this scale.
    fn at_lstar(&self, l: f64) -> f64 {
        ((l - self.black_lstar) / (100.0 - self.black_lstar)).clamp(0.0, 1.0)
    }
}

/// How far each control moves lightness at ±100, in the paper's range.
const BRIGHTNESS_REACH: f64 = 0.12;
const SHADOWS_REACH: f64 = 0.12;
const HIGHLIGHTS_REACH: f64 = 0.10;
/// The least slope lightness keeps through the controls: tones never cross.
const SLOPE_FLOOR: f64 = 0.2;
/// Samples of the lightness map and of the density table.
const SAMPLES: usize = 1024;

/// A smooth hump on `[start, end]`, 1 at `peak` and 0, flat, at both ends.
fn hump(l: f64, start: f64, peak: f64, end: f64) -> f64 {
    if l <= start || l >= end {
        return 0.0;
    }
    let u = if l < peak { 0.5 * (l - start) / (peak - start) } else { 0.5 + 0.5 * (l - peak) / (end - peak) };
    (std::f64::consts::PI * u).sin().powi(2)
}

/// Where each control works on the paper's lightness scale.
#[derive(Debug, Clone, Copy)]
struct Zones {
    mid: f64,
    shadow_peak: f64,
    shadow_end: f64,
    highlight_start: f64,
    highlight_peak: f64,
}

impl Zones {
    fn new(scale: &PaperScale, mid_density: f64) -> Self {
        let mid = scale.lightness(mid_density).clamp(0.2, 0.8);
        // Shadows: strongest in the deep shadows (about L* 15), gone just
        // before mid-grey; Highlights: the same distance below white.
        let shadow_peak = scale.at_lstar(15.0).clamp(0.04, 0.6 * mid);
        let shadow_end = 0.9 * mid;
        let highlight_start = mid + 0.1 * (1.0 - mid);
        let highlight_peak = (1.0 - shadow_peak).clamp(mid + 0.4 * (1.0 - mid), 0.96);
        Self { mid, shadow_peak, shadow_end, highlight_start, highlight_peak }
    }

    fn brightness(&self, l: f64) -> f64 {
        hump(l, 0.0, self.mid, 1.0)
    }
}

/// The print's Brightness, Shadows and Highlights as a density table: the
/// offset to add to every dye layer, looked up from their mean density.
#[derive(Debug, Clone)]
pub struct ToneTable {
    /// The mean densities the table spans (paper white to paper black).
    pub start: f64,
    pub end: f64,
    /// [`SAMPLES`] offsets, evenly spaced from `start` to `end`.
    pub offsets: Vec<f64>,
}

impl ToneTable {
    /// The table for the print tone in `params` on a paper whose (graded)
    /// density curves are `curves` over `log_exposure`; None when Brightness,
    /// Shadows and Highlights are all at 0, which leaves the print as it is.
    pub fn new(params: &RuntimeParams, curves: &[[f64; 3]], log_exposure: &[f64]) -> Option<Self> {
        let tone = &params.print_render.tone;
        if tone.lightness_identity() {
            return None;
        }
        let scale = PaperScale::new(curves)?;
        let mean: Vec<[f64; 3]> = curves.iter().map(|r| [(r[0] + r[1] + r[2]) / 3.0; 3]).collect();
        let zones = Zones::new(&scale, interp(log_exposure, &mean, 0, 0.0));
        let amount = |v: f64| v.clamp(-100.0, 100.0) / 100.0;
        let (b, s, h) = (amount(tone.brightness), amount(tone.shadows), amount(tone.highlights));
        let delta = |l: f64| {
            b * BRIGHTNESS_REACH * zones.brightness(l)
                + s * SHADOWS_REACH * hump(l, 0.0, zones.shadow_peak, zones.shadow_end)
                + h * HIGHLIGHTS_REACH * hump(l, zones.highlight_start, zones.highlight_peak, 1.0)
        };
        // Lightness in, lightness out: the slope of l + delta(l), floored so
        // tones never cross, summed and brought back to 0…1 so neither paper
        // black nor paper white moves.
        let step = 1.0 / (SAMPLES - 1) as f64;
        let mut map = vec![0.0; SAMPLES];
        for i in 1..SAMPLES {
            let (l0, l1) = ((i - 1) as f64 * step, i as f64 * step);
            let slope = (step + delta(l1) - delta(l0)).max(SLOPE_FLOOR * step);
            map[i] = map[i - 1] + slope;
        }
        let total = map[SAMPLES - 1];
        map.iter_mut().for_each(|v| *v /= total);
        let remap = |l: f64| {
            let at = l.clamp(0.0, 1.0) * (SAMPLES - 1) as f64;
            let i = (at.floor() as usize).min(SAMPLES - 2);
            map[i] + (map[i + 1] - map[i]) * (at - i as f64)
        };
        let (start, end) = (scale.white, scale.black);
        let offsets = (0..SAMPLES)
            .map(|i| {
                let d = start + (end - start) * i as f64 / (SAMPLES - 1) as f64;
                let shifted = scale.density(remap(scale.lightness(d)));
                if i == 0 || i == SAMPLES - 1 { 0.0 } else { shifted - d }
            })
            .collect();
        Some(Self { start, end, offsets })
    }

    /// The offset for a mean density `d`; 0 beyond the paper's range.
    pub fn offset(&self, d: f64) -> f64 {
        if !(d > self.start && d < self.end) {
            return 0.0;
        }
        let at = (d - self.start) / (self.end - self.start) * (self.offsets.len() - 1) as f64;
        let i = (at.floor() as usize).min(self.offsets.len() - 2);
        self.offsets[i] + (self.offsets[i + 1] - self.offsets[i]) * (at - i as f64)
    }

    /// Adds the offset to each pixel's three dye densities.
    pub fn apply(&self, density: &mut ImageBuf) {
        use rayon::prelude::*;
        density.data.par_chunks_exact_mut(3).for_each(|p| {
            let mean = (to_f64(p[0]) + to_f64(p[1]) + to_f64(p[2])) / 3.0;
            let offset = self.offset(mean);
            if offset != 0.0 {
                for v in p.iter_mut() {
                    *v = from_f64(to_f64(*v) + offset);
                }
            }
        });
    }
}

/// What the print meter proposes for Auto, as a printer sets the enlarger
/// after reading a negative: the paper's grade (Contrast) and the change of
/// exposure time, in stops (less time prints lighter on a negative paper).
#[derive(Debug, Clone, Copy, PartialEq, Serialize)]
pub struct PrintMeter {
    pub contrast: f64,
    pub exposure_stops: f64,
}

/// Cells of the meter, on the long edge.
pub const METER_CELLS: u32 = 128;

/// The frame averaged on a coarse grid, about [`METER_CELLS`] on its long
/// edge (the frame itself when it's no larger).
pub fn meter_cells(image: &ImageBuf) -> ImageBuf {
    let (w, h) = (image.width as usize, image.height as usize);
    let long = w.max(h);
    if long <= METER_CELLS as usize {
        return image.clone();
    }
    let factor = long.div_ceil(METER_CELLS as usize);
    let (cw, ch) = (w.div_ceil(factor), h.div_ceil(factor));
    let mut data = Vec::with_capacity(cw * ch * 3);
    for cy in 0..ch {
        for cx in 0..cw {
            let mut sum = [0.0f64; 3];
            let mut n = 0.0;
            for y in cy * factor..((cy + 1) * factor).min(h) {
                for x in cx * factor..((cx + 1) * factor).min(w) {
                    let i = (y * w + x) * 3;
                    for c in 0..3 {
                        sum[c] += to_f64(image.data[i + c]);
                    }
                    n += 1.0;
                }
            }
            data.extend(sum.map(|s| from_f64(s / n)));
        }
    }
    ImageBuf::from_data(cw as u32, ch as u32, data)
}

/// Values a textured 2×2 group of cells spans at least, in log exposure.
const TEXTURE: f64 = 0.05;

/// The print meter on the paper's log exposure of each cell (`log_paper`,
/// the mean of its three channels is read), as a printer reads a negative
/// before the first test strip.
///
/// The grade: only textured areas vote (a 2×2 group of cells whose values
/// differ by more than [`TEXTURE`]; if fewer than 5 % of the groups do,
/// every cell votes), and the grade lays their range, 2nd to 98th
/// percentile, between 7 % and 93 % lightness: softer as far as it takes,
/// harder half the way, up to a slope of 1.4, so a flat negative gets
/// visibly more contrast without turning hard.
///
/// The time: the whole frame's key (the mean of its 5–95 % window,
/// sky included) is brought 60 % of the way to mid-grey, at most 1.5 stops
/// of time, and never so far that the frame's lightest 2 % pass 95 %
/// lightness or its darkest 2 % pass 5 %: a night or low-key frame keeps
/// its mood, a high-key one its whites.
pub fn meter(log_paper: &ImageBuf, curves: &[[f64; 3]], log_exposure: &[f64]) -> Option<PrintMeter> {
    let (w, h) = (log_paper.width as usize, log_paper.height as usize);
    let values: Vec<f64> =
        log_paper.data.chunks_exact(3).map(|p| (to_f64(p[0]) + to_f64(p[1]) + to_f64(p[2])) / 3.0).collect();
    let mut votes = vec![false; values.len()];
    let (mut groups, mut textured) = (0usize, 0usize);
    for y in 0..h.saturating_sub(1) {
        for x in 0..w.saturating_sub(1) {
            let cells = [y * w + x, y * w + x + 1, (y + 1) * w + x, (y + 1) * w + x + 1];
            let (lo, hi) = cells
                .iter()
                .map(|&i| values[i])
                .fold((f64::INFINITY, f64::NEG_INFINITY), |(lo, hi), v| (lo.min(v), hi.max(v)));
            groups += 1;
            if hi - lo > TEXTURE {
                textured += 1;
                cells.iter().for_each(|&i| votes[i] = true);
            }
        }
    }
    let everyone = groups == 0 || (textured as f64) < 0.05 * groups as f64;
    let sorted = |keep: &dyn Fn(usize) -> bool| {
        let mut v: Vec<f64> = values.iter().enumerate().filter(|&(i, v)| v.is_finite() && keep(i)).map(|(_, v)| *v).collect();
        v.sort_by(f64::total_cmp);
        v
    };
    let voted = sorted(&|i| everyone || votes[i]);
    let all = sorted(&|_| true);
    if voted.is_empty() || all.is_empty() {
        return None;
    }
    let pick = |v: &[f64], q: f64| {
        let at = q * (v.len() - 1) as f64;
        let i = at.floor() as usize;
        v[i] + (v[(i + 1).min(v.len() - 1)] - v[i]) * at.fract()
    };

    let scale = PaperScale::new(curves)?;
    let mean: Vec<[f64; 3]> = curves.iter().map(|r| [(r[0] + r[1] + r[2]) / 3.0; 3]).collect();
    let lightness_at = |x: f64, slope: f64| scale.lightness(interp(log_exposure, &mean, 0, x * slope));
    // Lightness falls with exposure on a negative paper.
    let positive_paper = lightness_at(log_exposure[0], 1.0) < lightness_at(log_exposure[log_exposure.len() - 1], 1.0);
    // The log exposure where the paper at `slope` prints `target` lightness.
    let find = |target: f64, slope: f64| {
        let (mut lo, mut hi) = (log_exposure[0] / slope, log_exposure[log_exposure.len() - 1] / slope);
        for _ in 0..60 {
            let mid = (lo + hi) / 2.0;
            if (lightness_at(mid, slope) > target) != positive_paper { lo = mid } else { hi = mid }
        }
        (lo + hi) / 2.0
    };

    // The grade.
    let span = (find(0.07, 1.0) - find(0.93, 1.0)).abs();
    let range = pick(&voted, 0.98) - pick(&voted, 0.02);
    let slope = if range > 1e-3 && span > 1e-3 {
        let wanted = span / range;
        if wanted < 1.0 { wanted.max(grade_slope(-100.0)) } else { (1.0 + (wanted - 1.0) / 2.0).min(1.4) }
    } else {
        1.0
    };

    // The time, at that grade. On a negative paper the lightest tones
    // had the least exposure.
    let (low, high) = (pick(&all, 0.05), pick(&all, 0.95));
    let window: Vec<f64> = all.iter().copied().filter(|v| (low..=high).contains(v)).collect();
    let key = if window.is_empty() { (low + high) / 2.0 } else { window.iter().sum::<f64>() / window.len() as f64 };
    let (least, most) = (pick(&all, 0.02), pick(&all, 0.98));
    let (lightest, darkest) = if positive_paper { (most, least) } else { (least, most) };
    let mut shift = (-0.6 * key).clamp(-0.45, 0.45);
    let lighter = |x: f64| if positive_paper { x > 0.0 } else { x < 0.0 };
    if lighter(shift) {
        // The lightest tones stop at 95 %.
        let room = find(0.95, slope) - lightest;
        shift = if lighter(room) { if positive_paper { shift.min(room) } else { shift.max(room) } } else { 0.0 };
    } else if shift != 0.0 {
        // The darkest stop at 5 %.
        let room = find(0.05, slope) - darkest;
        shift = if !lighter(room) && room != 0.0 { if positive_paper { shift.max(room) } else { shift.min(room) } } else { 0.0 };
    }
    Some(PrintMeter { contrast: grade_contrast(slope).round(), exposure_stops: shift / std::f64::consts::LOG10_2 })
}
