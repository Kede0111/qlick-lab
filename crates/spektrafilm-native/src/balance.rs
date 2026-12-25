//! Qlick Lab: As Shot and custom white balances as matrices of one Daylight read.

use super::*;

/// Qlick Lab: what a balanced interactive frame was made of: its size, the
/// temperature and tint (bits), and the decode it came from.
pub(super) type BalanceKey = ((u32, u32), u64, u64, u64);

/// A balanced frame's name for the film-side cache: its pixels change with the balance.
pub(super) fn balance_name(key: &BalanceKey) -> u64 {
    use std::hash::{Hash, Hasher};
    let mut hasher = std::collections::hash_map::DefaultHasher::new();
    key.hash(&mut hasher);
    hasher.finish() & (u64::MAX >> 1)
}

/// Qlick Lab: `matrix` over every pixel of a linear RGB frame.
pub(super) fn apply_matrix(image: &mut ImageBuf, matrix: [[f64; 3]; 3]) {
    use rayon::prelude::*;
    image.data.par_chunks_exact_mut(3).for_each(|p| {
        let v = [p[0] as f64, p[1] as f64, p[2] as f64];
        for (out, row) in p.iter_mut().zip(matrix) {
            *out = (row[0] * v[0] + row[1] * v[1] + row[2] * v[2]) as spektrafilm_math::Scalar;
        }
    });
}

/// The fit of As Shot to a Daylight read, from their metering frames: the matrix, As Shot's temperature and tint,
/// and Auto's.
type BalanceFit = ([[f64; 3]; 3], (f64, f64), Option<(f64, f64)>);

pub(super) fn fit_balance(daylight_metering: &ImageBuf, as_shot_metering: &ImageBuf) -> Option<BalanceFit> {
    // Reads at different sizes can round their metering frames a pixel apart.
    let resized;
    let daylight_metering = if (daylight_metering.width, daylight_metering.height) != (as_shot_metering.width, as_shot_metering.height) {
        resized = spektrafilm_core::preview::downsample_area(daylight_metering, (as_shot_metering.width, as_shot_metering.height));
        &resized
    } else {
        daylight_metering
    };
    let pairs = fit_pixels(daylight_metering, as_shot_metering);
    let (matrix, weights) = fit_matrix(&pairs)?;
    let as_shot = search_balance(|m| {
        let mut cost = 0.0;
        for r in 0..3 {
            for i in 0..3 {
                for j in 0..3 {
                    cost += (m[r][i] - matrix[r][i]) * weights[i][j] * (m[r][j] - matrix[r][j]);
                }
            }
        }
        cost
    })?;
    // Auto: the middle tones, averaged in logarithms, made neutral.
    let mut sum = [0.0f64; 3];
    for (d, _) in &pairs {
        for c in 0..3 {
            sum[c] += d[c].ln();
        }
    }
    let count = pairs.len() as f64;
    let mean = [(sum[0] / count).exp(), (sum[1] / count).exp(), (sum[2] / count).exp()];
    let auto = search_balance(|m| {
        let out: Vec<f64> = (0..3).map(|r| (m[r][0] * mean[0] + m[r][1] * mean[1] + m[r][2] * mean[2]).max(1e-9)).collect();
        (out[0] / out[1]).ln().powi(2) + (out[2] / out[1]).ln().powi(2)
    });
    // As Shot renders with its own temperature and tint's matrix, the one the sliders give, never the free fit:
    // the fit's cross terms can tint a photograph with few colours.
    Some((as_shot_balance_matrix(as_shot).unwrap_or(matrix), as_shot, auto))
}

/// The matrix As Shot renders with: its temperature and tint's.
pub(super) fn as_shot_balance_matrix(as_shot: (f64, f64)) -> Option<[[f64; 3]; 3]> {
    custom_matrix(as_shot.0, as_shot.1)
}

/// Qlick Lab: As Shot, fitted as a matrix from a Daylight read of the same RAW.
#[derive(Clone)]
pub(super) struct AsShotFit {
    pub(super) path: PathBuf,
    pub(super) generation: u64,
    pub(super) lens: spektrafilm_io::LensCorrection,
    pub(super) matrix: [[f64; 3]; 3],
    pub(super) as_shot: (f64, f64),
    pub(super) auto: Option<(f64, f64)>,
}

/// Qlick Lab: a Daylight read on a thread of its own, and what it's for.
pub(super) struct PendingBalance {
    pub(super) path: PathBuf,
    pub(super) generation: u64,
    pub(super) lens: spektrafilm_io::LensCorrection,
    pub(super) interpretation: spektrafilm_io::InputInterpretation,
    pub(super) limit: u32,
    pub(super) as_shot_metering: ImageBuf,
    pub(super) read: std::thread::JoinHandle<Result<(spektrafilm_io::LoadedImage, ImageBuf)>>,
}

/// Pixels of a metering frame worth fitting by: neither near black nor near clipping.
fn fit_pixels(daylight: &ImageBuf, as_shot: &ImageBuf) -> Vec<([f64; 3], [f64; 3])> {
    if (daylight.width, daylight.height) != (as_shot.width, as_shot.height) {
        return Vec::new();
    }
    let peak = daylight.data.iter().fold(0.0f64, |m, &v| m.max(v as f64)).max(1e-6);
    daylight
        .data
        .chunks_exact(3)
        .zip(as_shot.data.chunks_exact(3))
        .filter_map(|(d, a)| {
            let d = [d[0] as f64, d[1] as f64, d[2] as f64];
            let a = [a[0] as f64, a[1] as f64, a[2] as f64];
            let low = d.iter().chain(a.iter()).all(|&v| v > peak * 0.002);
            let high = d.iter().chain(a.iter()).all(|&v| v < peak * 0.92);
            (low && high).then_some((d, a))
        })
        .collect()
}

/// The 3 × 3 matrix taking `daylight` pixels to `as_shot` ones, by least squares.
pub(super) fn fit_matrix(pairs: &[([f64; 3], [f64; 3])]) -> Option<([[f64; 3]; 3], [[f64; 3]; 3])> {
    if pairs.len() < 64 {
        return None;
    }
    let mut dtd = [[0.0; 3]; 3];
    let mut dta = [[0.0; 3]; 3];
    for (d, a) in pairs {
        for i in 0..3 {
            for j in 0..3 {
                dtd[i][j] += d[i] * d[j];
                dta[i][j] += d[i] * a[j];
            }
        }
    }
    let inverse = invert3(dtd)?;
    // Row r of M: (DᵀD)⁻¹ · Dᵀ a_r.
    let mut m = [[0.0; 3]; 3];
    for r in 0..3 {
        for c in 0..3 {
            m[r][c] = (0..3).map(|k| inverse[c][k] * dta[k][r]).sum();
        }
    }
    Some((m, dtd))
}

pub(super) fn invert3(m: [[f64; 3]; 3]) -> Option<[[f64; 3]; 3]> {
    let det = m[0][0] * (m[1][1] * m[2][2] - m[1][2] * m[2][1]) - m[0][1] * (m[1][0] * m[2][2] - m[1][2] * m[2][0])
        + m[0][2] * (m[1][0] * m[2][1] - m[1][1] * m[2][0]);
    if !det.is_finite() || det.abs() < 1e-18 {
        return None;
    }
    let c = |a: usize, b: usize, x: usize, y: usize| m[a][b] * m[x][y];
    Some([
        [(c(1, 1, 2, 2) - c(1, 2, 2, 1)) / det, (c(0, 2, 2, 1) - c(0, 1, 2, 2)) / det, (c(0, 1, 1, 2) - c(0, 2, 1, 1)) / det],
        [(c(1, 2, 2, 0) - c(1, 0, 2, 2)) / det, (c(0, 0, 2, 2) - c(0, 2, 2, 0)) / det, (c(0, 2, 1, 0) - c(0, 0, 1, 2)) / det],
        [(c(1, 0, 2, 1) - c(1, 1, 2, 0)) / det, (c(0, 1, 2, 0) - c(0, 0, 2, 1)) / det, (c(0, 0, 1, 1) - c(0, 1, 1, 0)) / det],
    ])
}

pub(super) fn custom_matrix(temperature: f64, tint: f64) -> Option<[[f64; 3]; 3]> {
    spektrafilm_io::daylight_adjustment(spektrafilm_io::RawWhiteBalance {
        mode: spektrafilm_io::RawWhiteBalanceMode::Custom,
        temperature,
        tint,
    })
}

/// The temperature and tint whose matrix is nearest `cost`'s minimum: a coarse search over the whole range, in
/// even steps of mired and of the tint's logarithm, then finer ones round the best.
pub(super) fn search_balance(cost: impl Fn(&[[f64; 3]; 3]) -> f64) -> Option<(f64, f64)> {
    let (mut best, mut best_cost) = (None, f64::INFINITY);
    let try_pair = |mired: f64, log_tint: f64, best: &mut Option<(f64, f64)>, best_cost: &mut f64| {
        let (temperature, tint) = (1e6 / mired, log_tint.exp2());
        if !(1667.0..=25000.0).contains(&temperature) || !(0.05..=4.0).contains(&tint) {
            return;
        }
        if let Some(matrix) = custom_matrix(temperature, tint) {
            let c = cost(&matrix);
            if c < *best_cost {
                *best_cost = c;
                *best = Some((mired, log_tint));
            }
        }
    };
    // 40 to 600 mired (25 000 to 1 667 K); tint ×1/4 to ×4.
    for i in 0..=28 {
        for j in 0..=12 {
            try_pair(40.0 + i as f64 * 20.0, -2.0 + j as f64 / 3.0, &mut best, &mut best_cost);
        }
    }
    let (mut mired, mut log_tint) = best?;
    let (mut step_m, mut step_t) = (20.0, 1.0 / 3.0);
    for _ in 0..9 {
        step_m /= 2.5;
        step_t /= 2.5;
        for i in -3..=3 {
            for j in -3..=3 {
                try_pair(mired + i as f64 * step_m, log_tint + j as f64 * step_t, &mut best, &mut best_cost);
            }
        }
        (mired, log_tint) = best?;
    }
    Some((1e6 / mired, log_tint.exp2()))
}

/// Qlick Lab: a monochrome sensor's frame, which no white balance changes.
pub(super) fn is_grey(image: &ImageBuf) -> bool {
    image.data.chunks_exact(3).step_by(7).take(20_000).all(|p| p[0] == p[1] && p[1] == p[2])
}

impl Session {
    /// Decodes `input` unless the session already holds it with these
    /// settings, and at least `max_long_side` large (0 is whole: see
    /// [`spektrafilm_io::load_image_colour_limited`]).
    /// Qlick Lab: once the Daylight read is in (or, with `wait`, once it comes), fits As Shot to it (the values the
    /// sliders show for As Shot, and Auto) and keeps both reads as the photograph's proxy. With `install` (a frame
    /// wants a Daylight read: any balance but As Shot), it takes the source's place: those frames are a matrix away
    /// from it. As Shot keeps its own read, the decoder's balance, which the export has too.
    pub(super) fn take_balance(&mut self, wait: bool, install: bool) {
        let Some(pending) = self.pending_balance.as_ref() else { return };
        if !wait && !pending.read.is_finished() {
            return;
        }
        let pending = self.pending_balance.take().unwrap();
        let log = std::env::var_os("QLICK_RENDER_LOG").is_some();
        let Ok(Ok((loaded, daylight_metering))) = pending.read.join() else {
            if log {
                eprintln!("helper prepare_balance: the Daylight read failed");
            }
            return;
        };
        let Some((matrix, as_shot, auto)) = fit_balance(&daylight_metering, &pending.as_shot_metering) else { return };
        if log {
            eprintln!("helper prepare_balance: as shot {as_shot:?}, auto {auto:?}");
        }
        let as_shot_wb = spektrafilm_io::RawWhiteBalance::default();
        let as_shot_source = self.source_generation == pending.generation
            && self.source.as_ref().is_some_and(|s| s.current(&pending.path, as_shot_wb, pending.lens, &pending.interpretation));
        // Kept as the photograph's proxy, for the next time it opens: the As Shot read with the Daylight one.
        if let Some(file) = proxy_file(&pending.path, pending.lens).filter(|f| !f.exists()) {
            let (image, full, colour, supported) = (loaded.image.clone(), loaded.full_size, loaded.colour.clone(), loaded.lens_correction_supported);
            let as_shot_image = as_shot_source.then(|| self.source.as_ref().unwrap().image.clone());
            let (path, lens_enabled) = (pending.path.clone(), pending.lens.enabled);
            std::thread::spawn(move || {
                if let Err(error) = write_proxy(&file, &image, full, &colour, supported, matrix, as_shot, auto, as_shot_image.as_ref()) {
                    eprintln!("proxy {}: {error}", file.display());
                } else {
                    drop_other_proxy(&path, lens_enabled);
                }
            });
        }
        let installs = install
            && self.source_generation == pending.generation
            && self.source.as_ref().is_some_and(|s| s.path == pending.path && s.lens == pending.lens);
        self.as_shot_fit = Some(AsShotFit { path: pending.path.clone(), generation: pending.generation, lens: pending.lens, matrix, as_shot, auto });
        if !installs {
            return;
        }
        let reduced = loaded.full_size != (loaded.image.width, loaded.image.height);
        let daylight = spektrafilm_io::RawWhiteBalance { mode: spektrafilm_io::RawWhiteBalanceMode::Daylight, ..Default::default() };
        self.install_read(
            pending.path,
            daylight,
            pending.generation,
            pending.lens,
            pending.interpretation,
            loaded.image,
            loaded.full_size,
            reduced.then_some(pending.limit),
            loaded.colour,
            loaded.lens_correction_supported,
            daylight_metering,
        );
    }

    /// Qlick Lab: As Shot's matrix for this source, if `PrepareBalance` fitted it.
    pub(super) fn as_shot_matrix(&self, input: &Path, generation: u64, lens: spektrafilm_io::LensCorrection) -> Option<[[f64; 3]; 3]> {
        self.as_shot_fit
            .as_ref()
            .filter(|fit| fit.path == input && fit.generation == generation && fit.lens == lens)
            .map(|fit| fit.matrix)
    }
}
