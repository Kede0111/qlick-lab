/// 3-stage simulation pipeline: Filming → Printing → Scanning.
///
/// Full calibration chain:
///   1. Load spectra LUT → compute TC LUT for film sensitivity
///   2. Process virtual gray card through filming to get midgray spectral density
///   3. Compute print exposure normalization factor from midgray spectral density
///   4. Pass all calibration data to the pipeline stages
use std::path::Path;
use web_time::Instant;


use spektrafilm_gpu::ComputeBackend;
use spektrafilm_io::image_size::SizeError;
use spektrafilm_math::image::ImageBuf;
use spektrafilm_math::precision::{Scalar, from_f64};
use spektrafilm_math::spectral::TcLut;

/// The range a display or an integer file holds: [0, 1] in linear light, or
/// up to the encoder's own white, `srgb_encode(1)`, once sRGB-encoded (it
/// rounds to 0.99999994 in f32). Clipping an encoded value to it gives
/// exactly what clipping before encoding would, so integer exports are the
/// same as when the scan clipped.
pub fn display_range(encoded: bool) -> (Scalar, Scalar) {
    let one = from_f64(1.0);
    let white = if encoded { spektrafilm_math::precision::srgb_encode(one) } else { one };
    (from_f64(0.0), white)
}

/// Clips the scan to [`display_range`]. The pipeline, like Python, returns
/// the scan unclipped: highlights may exceed 1 and the scanner's unsharp
/// mask undershoots below 0. Negs' finishing (Post, crop, border, resize,
/// the preview) works on the photograph as an integer file holds it, so it
/// clips first; the writers clip again when they quantise. NaN, which the
/// pure-gamma output encodings (Adobe RGB, DCI-P3) give below 0 as colour
/// does, clips to black, as the writers quantise it; otherwise resizing
/// would spread it to the neighbouring pixels.
pub fn clip_to_display(image: &mut ImageBuf, encoded: bool) {
    use rayon::prelude::*;
    let (lo, hi) = display_range(encoded);
    image.data.par_iter_mut().for_each(|v| *v = if v.is_nan() { lo } else { v.clamp(lo, hi) });
}

/// Diagnostic helper: when env var `$var` is set, dump the image's f64
/// pixel data to that path as a raw little-endian f64 blob. Used to
/// bisect the Python ↔ Rust drift one stage at a time without
/// modifying call sites. Silent no-op when the env var is unset.
pub(crate) fn dump_if_env(var: &str, image: &ImageBuf) {
    dump_values_if_env(var, || image.data.iter().map(|&v| v as f64).collect());
}

/// Like [`dump_if_env`] for any values; `values` only runs when `$var` is set.
pub(crate) fn dump_values_if_env(var: &str, values: impl FnOnce() -> Vec<f64>) {
    let Ok(path) = std::env::var(var) else {
        return;
    };
    let values = values();
    let bytes: Vec<u8> = values.iter().flat_map(|v| v.to_le_bytes()).collect();
    match std::fs::write(&path, &bytes) {
        Ok(()) => tracing::info!(
            path = %path,
            count = values.len(),
            "dumped f64 buffer for {}",
            var
        ),
        Err(e) => tracing::error!("dump {var} → {path}: {e}"),
    }
}

fn stage_timings_enabled() -> bool {
    std::env::var_os("SPEKTRAFILM_STAGE_TIMINGS").is_some()
}

fn print_stage_timing(enabled: bool, stage: &str, start: Instant) {
    if enabled {
        eprintln!("stage {stage}: {} ms", start.elapsed().as_millis());
    }
}

use crate::enlarger;
use crate::illuminants::{select_illuminant, select_illuminant_f64};
use crate::params::RuntimeParams;
use crate::profile::Profile;
use crate::spectral_service;
use crate::stages;

/// The film-specific part of upstream `digest_params` (`_apply_film_specifics`
/// and the single-channel B&W layout). Every pipeline constructor runs it.
pub fn apply_film_specific_params(film: &Profile, params: &mut RuntimeParams) {
    // DIR-coupler gammas from `data/presets/couplers.toml`: class defaults,
    // the cine branch, then the stock (upstream `_apply_couplers_preset`).
    crate::couplers_presets::apply_couplers_preset(film, &mut params.film_render.dir_couplers);

    apply_halation_preset(film, params);

    // Monochrome grain is derived from the film, never user-set — clear it
    // for colour so a stray params file can't correlate the colour channels'
    // noise.
    params.film_render.grain.monochrome = film.is_bw();
    if film.is_bw() {
        // Upstream n_channels==1 semantics (`match_channels` keeps channel 0
        // of every per-channel tuple; the DIR matrix is 1×1 self-inhibition
        // with no interlayer terms). Forcing the arrays to channel-0 keeps the
        // broadcast 3-channel engine numerically identical to the upstream
        // single-channel run.
        let dir = &mut params.film_render.dir_couplers;
        dir.gamma_samelayer_rgb = Some([dir.gamma_samelayer()[0]; 3]);
        dir.gamma_interlayer_r_to_gb = Some([0.0, 0.0]);
        dir.gamma_interlayer_g_to_rb = Some([0.0, 0.0]);
        dir.gamma_interlayer_b_to_rg = Some([0.0, 0.0]);
        dir.langmuir_donor_k_rgb = [dir.langmuir_donor_k_rgb[0]; 3];
        dir.langmuir_receiver_k_rgb = [dir.langmuir_receiver_k_rgb[0]; 3];
        // Grain broadcasts channel 0 in `crate::grain::grain_settings`.
        let h = &mut params.film_render.halation;
        h.halation_strength = Some([h.strength()[0]; 3]);
        h.scatter_core_um = [h.scatter_core_um[0]; 3];
        h.scatter_tail_um = [h.scatter_tail_um[0]; 3];
        h.scatter_tail_weight = [h.scatter_tail_weight[0]; 3];
        h.halation_first_sigma_um = Some([h.first_sigma_um()[0]; 3]);
    }
}

/// Back-reflection halation baselines keyed by the profile's
/// `(use, antihalation)` tags, upstream's `_HALATION_PRESETS`
/// (`runtime/params_builder.py`, identical on main and experimental 28bf883).
/// The base material sets the first-bounce width (still triacetate 65 µm,
/// cine PET 50 µm) and the antihalation layer sets the strength. The
/// user-facing `halation_amount` and `halation_spatial_scale` scale these.
pub fn halation_preset(usage: &str, antihalation: &str) -> Option<([f64; 3], [f64; 3])> {
    let sigma_um = match usage {
        "still" => [65.0; 3],
        "cine" => [50.0; 3],
        _ => return None,
    };
    let strength = match antihalation {
        "strong" => [0.015, 0.005, 0.0],
        "weak" => [0.08, 0.02, 0.0],
        "no" => [0.30, 0.10, 0.015],
        _ => return None,
    };
    Some((sigma_um, strength))
}

/// Upstream `_apply_halation_preset`: film profiles take the preset for their
/// tags in `halation_first_sigma_um` and `halation_strength`, where those are
/// unset. A value set in params wins, as a saved GUI state does upstream.
fn apply_halation_preset(film: &Profile, params: &mut RuntimeParams) {
    if !film.is_film() {
        return;
    }
    if let Some((sigma_um, strength)) = halation_preset(&film.info.usage, &film.info.antihalation) {
        let h = &mut params.film_render.halation;
        h.halation_first_sigma_um.get_or_insert(sigma_um);
        h.halation_strength.get_or_insert(strength);
    }
}

#[derive(Clone)]
pub struct Pipeline {
    pub film: Profile,
    pub print: Profile,
    pub params: RuntimeParams,
    tc_lut: Option<TcLut>,
    /// Illuminant used by the RGB→tc projection before TC LUT lookup.
    /// hanatos2025 uses the film reference illuminant; the reflectance methods
    /// recover reflectance under their scene illuminant (D65) and relight it by
    /// the reference illuminant when the tc LUT is built.
    front_illuminant: String,
    /// Print exposure normalization factor (1/geomean of midgray raw through enlarger).
    print_exposure_factor: f64,
    /// Filtered enlarger illuminant for printing stage (f64 for Python parity).
    print_illuminant: Vec<f64>,
    /// The enlarger's neutral C/M/Y filters in f64 (the database lookup when
    /// it applies), which `print_illuminant` adds the M/Y shifts to.
    neutral_cmy: [f64; 3],
    /// Print paper sensitivity, `10^log_sensitivity` with NaN → 0; empty for
    /// the simplified pipeline. Kept for [`Self::compute_print_exposure_factor`].
    print_sensitivity: Vec<[f64; 3]>,
    /// Constant preflash raw 3-vector added to the print exposure before the
    /// inner log10. `[0; 3]` unless the enlarger preflash is active.
    preflash_raw: [f64; 3],
    /// Output gamut compressor (built once; identity unless oklch is enabled).
    output_gamut: crate::gamut_compression::OutputGamutCompress,
    /// The auto-exposure metering frame
    /// ([`stages::filming::metering_preview`]) of the full source, when the
    /// caller resized it before the pipeline. `None` meters the image given
    /// to `process`, before its own working-size resize.
    metering_preview: Option<ImageBuf>,
    /// The auto-exposure EV already metered for this frame by a caller that
    /// renders it repeatedly; see [`Self::with_autoexposure_ev`].
    autoexposure_ev: Option<f64>,
    /// The caller's slot for this frame's Prep output; see
    /// [`Self::with_prepared_frame`].
    prepared_frame: Option<crate::prep::PreparedFrame>,
    /// The backend slot and the caller's frame name for keeping the film
    /// side; see [`Self::with_film_cache`].
    film_cache: Option<(u32, u64)>,
    /// Qlick Lab: the part of the frame to develop; see [`Self::with_window`].
    window: Option<Window>,
    /// The frame's size when the image given is the window's pixels already;
    /// see [`Self::with_cut_window`].
    window_frame: Option<(u32, u32)>,
    /// Qlick Lab: the whole frame's guide for the strokes that keep to edges, given with a part of the frame
    /// ([`Self::with_edge_guide`]).
    given_edge_guide: Option<std::sync::Arc<crate::dodge_burn::EdgeGuide>>,
}

/// Qlick Lab: a part of a frame, in its pixels ([`Pipeline::with_window`]).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Window {
    pub x: u32,
    pub y: u32,
    pub width: u32,
    pub height: u32,
}

impl Window {
    /// The window grown by `margin` pixels on every side, within a
    /// `width` × `height` frame.
    pub fn grown(self, margin: u32, (width, height): (u32, u32)) -> Self {
        let x = self.x.saturating_sub(margin);
        let y = self.y.saturating_sub(margin);
        let right = self.x.saturating_add(self.width).saturating_add(margin).min(width);
        let bottom = self.y.saturating_add(self.height).saturating_add(margin).min(height);
        Self { x, y, width: right.saturating_sub(x), height: bottom.saturating_sub(y) }
    }

    /// The window's pixels of `image`.
    pub fn cut(self, image: &ImageBuf) -> ImageBuf {
        let (x, w) = (self.x as usize * 3, self.width as usize * 3);
        let stride = image.width as usize * 3;
        let mut data = Vec::with_capacity(w * self.height as usize);
        for row in self.y as usize..(self.y + self.height) as usize {
            data.extend_from_slice(&image.data[row * stride + x..row * stride + x + w]);
        }
        ImageBuf::from_data(self.width, self.height, data)
    }
}

impl Pipeline {
    /// Accessor for the pre-computed TC LUT (used by parity tests).
    pub fn tc_lut(&self) -> Option<&TcLut> {
        self.tc_lut.as_ref()
    }
    /// Accessor for the print exposure factor (parity tests).
    pub fn print_exposure_factor(&self) -> f64 {
        self.print_exposure_factor
    }
    /// Accessor for the filtered print illuminant (parity tests).
    pub fn print_illuminant_slice(&self) -> &[f64] {
        &self.print_illuminant
    }
    /// Accessor for the constant preflash raw vector (parity tests / debug).
    pub fn preflash_raw(&self) -> [f64; 3] {
        self.preflash_raw
    }

    /// Return a copy of this calibrated pipeline with updated runtime params.
    /// Callers must only use this when the calibration-affecting inputs match
    /// the pipeline that was originally built
    /// ([`crate::preview::preview_pipeline_cache_key`]). The enlarger's M/Y
    /// shifts and preflash, and the print exposure factor (exposure
    /// compensation, film gamma, film curves), follow `params`, as a pipeline
    /// built with them would have them, so those don't.
    pub fn with_params(mut self, params: RuntimeParams) -> Self {
        let mut params = params;
        crate::reprint::lock(&mut params);
        // Qlick Lab: a pipeline made for the lab scanner stays one ([`crate::lab_scan::choose`]).
        if self.params.lab_scan.active && !params.reprint.active() {
            params.lab_scan.active = true;
            params.lab_scan.scanner = self.params.lab_scan.scanner;
            params.io.scan_film = true;
        }
        apply_film_specific_params(&self.film, &mut params);
        crate::print_tone::apply_mode(&mut params);
        self.output_gamut = crate::gamut_compression::OutputGamutCompress::build(
            &params.io.output_gamut_compress,
            &params.io.output_color_space,
        );
        self.params = params;
        self.apply_film_curves_morph();
        // The simplified pipeline (`Pipeline::new`) neither calibrates nor
        // preflashes; it keeps the enlarger it was built with.
        if self.tc_lut.is_some() {
            let [c, m, y] = self.neutral_cmy;
            self.params.enlarger.c_filter_neutral = c as f32;
            self.params.enlarger.m_filter_neutral = m as f32;
            self.params.enlarger.y_filter_neutral = y as f32;
            self.filter_enlarger();
        }
        self.print_exposure_factor = self.compute_print_exposure_factor();
        self
    }

    /// The print illuminant through the enlarger's neutral filters plus the
    /// M/Y shifts, and the preflash's constant raw exposure, from
    /// `self.params.enlarger`. f64 for Python parity: the neutral C/M/Y come
    /// from the f64 lookup, the shifts are f32 in params.
    fn filter_enlarger(&mut self) {
        let [c, m, y] = self.neutral_cmy;
        let enlarger = &self.params.enlarger;
        self.print_illuminant = enlarger::enlarger_filtered_illuminant_f64(
            &enlarger.illuminant,
            c,
            m + enlarger.m_filter_shift as f64,
            y + enlarger.y_filter_shift as f64,
        );
        // Constant enlarger preflash exposure (Python `_compute_raw_preflash`):
        // film base density lit by the preflash-filtered illuminant, integrated
        // against the print sensitivity. Off (→ [0; 3]) unless preflash_exposure > 0.
        // Upstream lights the profile's base here, without `film_render.base`.
        self.preflash_raw = enlarger::compute_preflash_raw(
            enlarger,
            c,
            m,
            y,
            &self.film.data.base_density,
            &self.print_sensitivity,
        );
    }

    /// Re-filter the enlarger with M and Y filter shifts in f64, the unknowns
    /// of [`crate::print_balance`], and renormalize the print exposure, as
    /// upstream's solver does by setting `enlarger.{m,y}_filter_shift` on a
    /// built pipeline. The C filter and the preflash don't change.
    pub(crate) fn set_print_filter_shifts(&mut self, m_shift: f64, y_shift: f64) {
        let [c, m, y] = self.neutral_cmy;
        self.print_illuminant = enlarger::enlarger_filtered_illuminant_f64(
            &self.params.enlarger.illuminant,
            c,
            m + m_shift,
            y + y_shift,
        );
        self.params.enlarger.m_filter_shift = m_shift as f32;
        self.params.enlarger.y_filter_shift = y_shift as f32;
        self.print_exposure_factor = self.compute_print_exposure_factor();
    }

    /// Meter auto exposure on `preview`, the
    /// [`stages::filming::metering_preview`] of the full source frame, rather
    /// than on the image given to `process`. Callers that resize the source
    /// before the pipeline (Image Size, a preview's reduced frame) pass the
    /// source's preview so every size of the frame gets the same exposure,
    /// as upstream meters the frame before its crop and resize.
    pub fn with_metering_preview(mut self, preview: ImageBuf) -> Self {
        self.metering_preview = Some(preview);
        self
    }

    /// Use `ev`, a [`Self::frame_autoexposure_ev`] of this frame from an
    /// earlier render, instead of metering again. Only valid while the
    /// metering inputs match: the film, the metering method and the input
    /// colour space and settings.
    pub fn with_autoexposure_ev(mut self, ev: f64) -> Self {
        self.autoexposure_ev = Some(ev);
        self
    }

    /// Keep the GPU path's Prep output in `frame` and reuse it while nothing
    /// Prep reads changes (its settings, the exposure before it, the input
    /// decoding and the frame size), so other edits skip Prep. The caller
    /// promises that every image it renders with `frame` at one size has the
    /// same pixels, and uses a new slot when they change. The kept frame
    /// stays uploaded on a GPU that keeps keyed inputs, under a key of its
    /// own (`1 << 63` and up: the caller's image keys stay below).
    pub fn with_prepared_frame(mut self, frame: crate::prep::PreparedFrame) -> Self {
        self.prepared_frame = Some(frame);
        self
    }

    /// Let [`Self::process_resident_borrowed`] keep its film side (the film
    /// density after grain) in the backend's `slot` and reuse it while every
    /// input of the film stages is the same (ticket 41). `frame` names the
    /// image's pixels: the caller promises that every image it renders with
    /// one `frame` and size has the same pixels, as for
    /// [`Self::with_prepared_frame`]. The input decoding and Prep join the
    /// name here; the backend compares the film stages' inputs itself.
    pub fn with_film_cache(mut self, slot: u32, frame: u64) -> Self {
        self.film_cache = Some((slot, frame));
        self
    }

    /// Qlick Lab: have [`Self::process_resident_borrowed`] develop only `window` of
    /// the frame it is given, and return that part: what a canvas zoomed into
    /// a large photograph shows, at a fraction of the frame's time and
    /// memory. Sizes on the film (grain, halation, couplers) stay the
    /// frame's, the exposure is the frame's metering, Prep works on the whole
    /// frame before the cut, and grain and glare draw what they draw there in
    /// the whole frame. A blur reads past the window's edge, so the caller
    /// asks for the window grown by [`Self::window_margin`] and drops the
    /// margin. Only while [`Self::windows`]; an empty window is none.
    pub fn with_window(mut self, window: Option<Window>) -> Self {
        self.window = window.filter(|w| w.width > 0 && w.height > 0);
        self.window_frame = None;
        self
    }

    /// Qlick Lab: [`Self::with_window`] for an image that is `window`'s pixels of
    /// a `frame`-size frame already, so the frame needn't be given whole.
    /// Not with a Prep that reads the frame (anything but its exposure):
    /// then the frame is given whole, with [`Self::with_window`].
    pub fn with_cut_window(mut self, window: Window, frame: (u32, u32)) -> Self {
        self.window = Some(window);
        self.window_frame = Some(frame);
        self
    }

    /// Qlick Lab: whether a part of the frame can be developed for the whole
    /// ([`Self::with_window`]) on `backend` with these params. Not with what
    /// reads the whole frame: the diffusion filters' glow, computed on a
    /// reduced grid of the frame, and the highlight boost, which takes the
    /// frame's brightest value.
    pub fn windows(&self, backend: &dyn ComputeBackend) -> bool {
        let p = &self.params;
        backend.film_chain_windows()
            && self.tc_lut.is_some()
            && p.io.photo_long_side_px.is_none()
            && (p.io.upscale_factor - 1.0).abs() < 1e-6
            && !(p.io.scan_film && self.film.is_positive())
            && !p.camera.diffusion_filter.active
            && !(p.enlarger.diffusion_filter.active && !p.io.scan_film)
            && p.film_render.halation.boost_ev == 0.0
            && !p.io.no_film
            && !self.lab_scanning()
    }

    /// Qlick Lab: how far, in pixels of a `width` × `height` frame, the blurs of
    /// the chain carry a pixel's light: the margin a window is developed
    /// with so that what is kept of it is the whole frame's render. Gaussian
    /// blurs to four σ, exponential tails to eight lengths, the stages in a
    /// row added up.
    pub fn window_margin(&self, width: u32, height: u32) -> u32 {
        let p = &self.params;
        let pix_um = stages::filming::pixel_size_um(p.camera.film_format_mm, width, height) as f64;
        let largest = |v: [f64; 3]| v.into_iter().fold(0.0f64, f64::max);
        let mut reach = 4.0 * p.camera.lens_blur_um as f64 / pix_um;
        let h = &p.film_render.halation;
        if h.active {
            let scatter = (4.0 * largest(h.scatter_core_um)).max(8.0 * largest(h.scatter_tail_um)) * h.scatter_spatial_scale;
            let bounces = 4.0 * largest(h.first_sigma_um()) * h.halation_spatial_scale * (h.halation_n_bounces.max(1) as f64).sqrt();
            reach += (scatter + bounces) / pix_um;
        }
        let dir = &p.film_render.dir_couplers;
        if dir.active {
            reach += (4.0 * dir.diffusion_size_um).max(8.0 * dir.diffusion_tail_um) / pix_um;
        }
        if crate::grain::grain_active(p) {
            let g = crate::grain::grain_settings(&self.film, &p.film_render.grain);
            reach += 4.0 * (g.blur_dye_clouds_um.max(0.0) / pix_um + g.blur.max(0.0) + g.mult_usm_sigma.max(0.0))
                + 4.0 * g.micro_structure[0].max(0.0) / pix_um;
        }
        let glare = if p.io.scan_film { &p.film_render.glare } else { &p.print_render.glare };
        if glare.active {
            reach += 4.0 * glare.blur.max(0.0) as f64;
        }
        reach += 4.0 * (p.scanner.lens_blur.max(0.0) + p.scanner.unsharp_mask[0].max(0.0)) as f64;
        (reach.ceil() as u32).div_ceil(16) * 16 + 16
    }

    /// The auto-exposure EV for a frame whose metering preview is `preview`
    /// (upstream `FilmingStage._auto_exposure`): the preview's film raw,
    /// through the same upsampler as the exposure but always on the CPU, so
    /// every backend meters alike. 0 with auto exposure off.
    pub fn autoexposure_ev(&self, preview: &ImageBuf) -> f64 {
        if !self.params.camera.auto_exposure {
            return 0.0;
        }
        static CPU: spektrafilm_gpu::cpu_backend::CpuBackend = spektrafilm_gpu::cpu_backend::CpuBackend;
        let raw = stages::filming::encoded_rgb_to_film_raw(
            preview,
            &self.params,
            &CPU,
            self.tc_lut.as_ref(),
            &select_illuminant(&self.front_illuminant),
        );
        let ev = self.metered_ev(raw.as_ref().unwrap_or(preview));
        tracing::info!(
            width = preview.width,
            height = preview.height,
            method = self.params.camera.auto_exposure_method,
            ev = ev,
            "autoexposure"
        );
        ev
    }

    /// The EV `process` applies to `image`, the full frame it was given: the
    /// metering preview's EV if the caller supplied one, else `image`'s.
    /// Qlick Lab: with the meter off, the frame's exposure as shot
    /// ([`crate::params::IoParams::as_shot_base_ev`]).
    pub fn frame_autoexposure_ev(&self, image: &ImageBuf) -> f64 {
        // Qlick Lab: with no film, the image keeps its own brightness.
        if self.params.io.no_film {
            return 0.0;
        }
        if !self.params.camera.auto_exposure {
            return self.params.io.as_shot_base_ev();
        }
        if let Some(ev) = self.autoexposure_ev {
            return ev;
        }
        match &self.metering_preview {
            Some(preview) => self.autoexposure_ev(preview),
            None => self.autoexposure_ev(&stages::filming::metering_preview(image)),
        }
    }

    /// Bake the film-curve morph into `film.data.density_curves` and
    /// `film.data.density_curves_layers`, as upstream experimental bakes
    /// `film_render.chemistry` into the film profile before any stage reads
    /// it (`apply_print_curves_morph_with_layers`). The curves are always
    /// re-evaluated from the fitted model; inactive or identity settings
    /// reproduce the model-derived curves the profile was loaded with.
    fn apply_film_curves_morph(&mut self) {
        let Some(model) = self.film.data.density_curves_model.as_ref() else {
            // Only programmatically built profiles lack a model; `load_profile`
            // refuses them. Keep their curves as they are.
            return;
        };
        let mut morph = self.params.film_render.density_curves_morph.clone();
        if self.film.is_bw() {
            // Upstream morphs a B&W stock's single channel with the red
            // factor; keep the three broadcast lanes identical.
            morph.gamma_factor_green = morph.gamma_factor_red;
            morph.gamma_factor_blue = morph.gamma_factor_red;
        }
        let log_exposure = &self.film.data.log_exposure;
        let positive = self.film.is_positive();
        let result =
            crate::print_morph::morph_density_curves_with_layers(log_exposure, model, &morph, positive)
                .or_else(|e| {
                    tracing::error!(error = %e, "film-curve morph failed; using the fitted curves");
                    let inactive = crate::params::CurvesMorphParams { active: false, ..morph.clone() };
                    crate::print_morph::morph_density_curves_with_layers(
                        log_exposure,
                        model,
                        &inactive,
                        positive,
                    )
                });
        match result {
            Ok((total, layers)) => {
                let n_layers = model.n_layers();
                self.film.data.density_curves = total.iter().map(|row| row.to_vec()).collect();
                self.film.data.density_curves_layers = if n_layers > 1 {
                    layers
                        .iter()
                        .map(|row| row.iter().map(|l| l.to_vec()).collect())
                        .collect()
                } else {
                    Vec::new()
                };
            }
            Err(e) => tracing::error!(error = %e, "film density curve model is unusable"),
        }
    }
}

impl Pipeline {
    /// Create pipeline without spectral LUT (simplified path).
    ///
    /// # Panics
    ///
    /// On a light-source name `illuminants::check_names` rejects;
    /// [`Pipeline::new_with_spectral`] returns an error instead.
    pub fn new(film: Profile, print: Profile, mut params: RuntimeParams) -> Self {
        crate::reprint::lock(&mut params);
        crate::print_tone::apply_mode(&mut params);
        // B&W profiles must be resolved on every construction path —
        // an unresolved family would read development-time columns as
        // R/G/B channels.
        let film = crate::profile::resolve_for_render(film, params.film_render.development_time);
        let print = crate::profile::resolve_for_render(print, params.print_render.development_time);
        let print_illuminant = enlarger::enlarger_filtered_illuminant_f64(
            &params.enlarger.illuminant,
            params.enlarger.c_filter_neutral as f64,
            (params.enlarger.m_filter_neutral + params.enlarger.m_filter_shift) as f64,
            (params.enlarger.y_filter_neutral + params.enlarger.y_filter_shift) as f64,
        );
        let output_gamut = crate::gamut_compression::OutputGamutCompress::build(
            &params.io.output_gamut_compress,
            &params.io.output_color_space,
        );
        let front_illuminant = film.info.reference_illuminant.clone();
        let neutral_cmy = [
            params.enlarger.c_filter_neutral as f64,
            params.enlarger.m_filter_neutral as f64,
            params.enlarger.y_filter_neutral as f64,
        ];
        let mut pipeline = Self {
            film,
            print,
            params,
            tc_lut: None,
            front_illuminant,
            print_exposure_factor: 1.0,
            print_illuminant,
            neutral_cmy,
            print_sensitivity: Vec::new(),
            preflash_raw: [0.0; 3],
            output_gamut,
            metering_preview: None,
            autoexposure_ev: None,
            prepared_frame: None,
            film_cache: None,
            window: None,
            window_frame: None,
            given_edge_guide: None,
        };
        pipeline.apply_film_curves_morph();
        pipeline
    }

    /// Create pipeline with full Hanatos2025 spectral upsampling and calibration.
    pub fn new_with_spectral(
        film: Profile,
        print: Profile,
        mut params: RuntimeParams,
        data_dir: &Path,
    ) -> Result<Self, String> {
        crate::reprint::lock(&mut params);
        // B&W profiles: collapse the development-time family to the selected
        // time and broadcast the single channel onto the 3-channel engine
        // layout. Must happen before anything reads the profile data.
        let film = crate::profile::resolve_for_render(film, params.film_render.development_time);
        let print = crate::profile::resolve_for_render(print, params.print_render.development_time);
        // Unknown light-source names are an error here (Python: `KeyError`),
        // so the stages below can resolve them without failing.
        crate::illuminants::check_names(&film, &print, &params)?;

        // Python parity: mirror `_apply_film_specifics` in
        // `spektrafilm/runtime/params_builder.py`. Python applies these
        // overrides inside `digest_params()` before the pipeline runs,
        // so a fresh `RuntimeParams::default()` does NOT match what
        // Python uses. The DIR-coupler gammas in particular differ
        // between positive and negative films.
        apply_film_specific_params(&film, &mut params);
        crate::print_tone::apply_mode(&mut params);

        // Python parity: look up per-(print, illuminant, film) neutral filter values from
        // the JSON database — matches `apply_database_neutral_print_filters`, including
        // its C0 M50 Y50 fallback for combinations the database lacks.
        // Keep the f64 lookup values around (params is f32) — narrowing to
        // f32 here costs ~4e-8 precision through the `10^(-cc/100)` step.
        let mut neutral_cmy_f64: Option<[f64; 3]> = None;
        if params.settings.neutral_print_filters_from_database {
            let db = crate::neutral_filters::NeutralFilters::load(data_dir);
            let print_stock = print.info.stock.as_deref().unwrap_or("");
            let film_stock = film.info.stock.as_deref().unwrap_or("");
            // Experimental falls back to C0 M50 Y50 for combinations the
            // database lacks (`_DEFAULT_NEUTRAL_PRINT_FILTERS`), so any pair
            // prints, instead of keeping the current filters.
            let [c, m, y] = db
                .lookup(print_stock, &params.enlarger.illuminant, film_stock)
                .unwrap_or(crate::neutral_filters::DEFAULT_NEUTRAL_PRINT_FILTERS);
            params.enlarger.c_filter_neutral = c as f32;
            params.enlarger.m_filter_neutral = m as f32;
            params.enlarger.y_filter_neutral = y as f32;
            neutral_cmy_f64 = Some([c, m, y]);
        }
        let cmy_f64 = neutral_cmy_f64.unwrap_or([
            params.enlarger.c_filter_neutral as f64,
            params.enlarger.m_filter_neutral as f64,
            params.enlarger.y_filter_neutral as f64,
        ]);

        // Film sensitivity: Python `sensitivity = np.nan_to_num(10 ** log_sensitivity)` — f64.
        let log_sens = film.log_sensitivity_f64();
        let mut sensitivity: Vec<[f64; 3]> = log_sens
            .iter()
            .map(|row| {
                let mut out = [0.0f64; 3];
                for c in 0..3 {
                    let v = 10.0f64.powf(row[c]);
                    out[c] = if v.is_nan() { 0.0 } else { v };
                }
                out
            })
            .collect();
        // A camera taking filter multiplies the light reaching the film, so
        // it folds into the sensitivity that every upsampler integrates,
        // without renormalisation (upstream `_rgb_to_film_raw`).
        if let Some(transmittance) =
            crate::color_filters::transmittance(data_dir, &params.camera.color_filter)?
        {
            for (row, t) in sensitivity.iter_mut().zip(transmittance) {
                for v in row.iter_mut() {
                    *v *= t;
                }
            }
        }
        dump_values_if_env("SPEKTRAFILM_DUMP_FILM_SENSITIVITY", || {
            sensitivity.iter().flatten().copied().collect()
        });

        let ref_illuminant = select_illuminant(&film.info.reference_illuminant);
        let ref_illuminant_f64 = select_illuminant_f64(&film.info.reference_illuminant);
        let mut front_illuminant = film.info.reference_illuminant.clone();

        // RGB → film raw upsampler, mirroring Python `_rgb_to_film_raw`: every
        // method builds a tc → raw LUT. `hanatos2025` integrates irradiance
        // spectra (optionally windowed); the reflectance methods
        // (`arctic2026beta04`, `mallett2019`) relight their surfaces by the
        // film reference illuminant, and the runtime projects chromaticity
        // under their scene illuminant instead.
        let method = spectral_service::upsampling_method(&params.settings.rgb_to_raw_method)?;
        let spectra_lut = spectral_service::load_method_lut(data_dir, method)?;
        let input_gamut =
            crate::input_gamut::InputGamutCompress::from_params(&params.io.input_gamut_compress)?;
        let tc_lut = match method.kind {
            spectral_service::LutKind::Irradiance => {
                let window_params: Vec<f64> =
                    film.data.hanatos2025_adaptation_window_params.clone();
                let tc_lut = if params.settings.apply_hanatos2025_adaptation_window
                    && window_params.len() >= 4
                {
                    // White balance references the neutral the LUT emits at
                    // the reference illuminant's chromaticity.
                    let neutral = spectral_service::neutral_spectrum(
                        &spectra_lut,
                        spektrafilm_math::spectral::illuminant_to_xy(&ref_illuminant),
                    );
                    spectral_service::compute_tc_lut_with_window(
                        &spectra_lut,
                        &sensitivity,
                        &window_params,
                        &neutral,
                    )
                } else {
                    spectral_service::compute_tc_lut(&spectra_lut, &sensitivity)
                };

                // Bake input gamut compression into the LUT at build time, around
                // the film reference illuminant (the runtime's achromatic axis).
                // The per-pixel path then stays compression-agnostic.
                if input_gamut.is_active() {
                    let (rx, ry) = spektrafilm_math::spectral::illuminant_to_xy(&ref_illuminant);
                    input_gamut.remap(&tc_lut, [rx, ry])
                } else {
                    tc_lut
                }
            }
            spectral_service::LutKind::Reflectance { scene_illuminant } => {
                front_illuminant = scene_illuminant.into();
                let scene_xy =
                    spektrafilm_math::spectral::illuminant_to_xy(&select_illuminant(scene_illuminant));
                let tc_lut = spectral_service::compute_reflectance_tc_lut(
                    &spectra_lut,
                    &sensitivity,
                    &ref_illuminant_f64,
                    scene_xy,
                );
                // Centred on the scene white: the runtime addresses the LUT
                // under the scene illuminant.
                if input_gamut.is_active() {
                    input_gamut.remap(&tc_lut, [scene_xy.0, scene_xy.1])
                } else {
                    tc_lut
                }
            }
        };
        let tc_lut = Some(tc_lut);
        if let Some(lut) = &tc_lut {
            dump_values_if_env("SPEKTRAFILM_DUMP_TC_LUT", || lut.data.clone());
        }

        // Python parity: sensitivities are pre-balanced in the profile so midgray ≈ 1.0.
        // The TC LUT is used unnormalized — Python's `rgb_to_raw_hanatos2025` does NOT scale it.
        // See `spektrafilm/utils/spectral_upsampling.py:rgb_to_raw_hanatos2025` (comment line 373).

        // Print sensitivity: Python `sensitivity = np.nan_to_num(10 ** log_sensitivity)` — f64 with NaN→0.
        let print_log_sens = print.log_sensitivity_f64();
        let print_sensitivity: Vec<[f64; 3]> = print_log_sens
            .iter()
            .map(|row| {
                let mut out = [0.0f64; 3];
                for c in 0..3 {
                    let v = 10.0f64.powf(row[c]);
                    out[c] = if v.is_nan() { 0.0 } else { v };
                }
                out
            })
            .collect();

        let output_gamut = crate::gamut_compression::OutputGamutCompress::build(
            &params.io.output_gamut_compress,
            &params.io.output_color_space,
        );
        let mut pipeline = Self {
            film,
            print,
            params,
            tc_lut,
            front_illuminant,
            print_exposure_factor: 1.0,
            print_illuminant: Vec::new(),
            neutral_cmy: cmy_f64,
            print_sensitivity,
            preflash_raw: [0.0; 3],
            output_gamut,
            metering_preview: None,
            autoexposure_ev: None,
            prepared_frame: None,
            film_cache: None,
            window: None,
            window_frame: None,
            given_edge_guide: None,
        };
        // The enlarger illuminant with its dichroic filters, and the preflash.
        pipeline.filter_enlarger();
        pipeline.apply_film_curves_morph();
        pipeline.print_exposure_factor = pipeline.compute_print_exposure_factor();

        tracing::info!(
            method = pipeline.params.settings.rgb_to_raw_method,
            lut_size = pipeline.tc_lut.as_ref().map_or(0, |l| l.size),
            film = pipeline.film.info.stock.as_deref().unwrap_or("unknown"),
            print_exposure_factor = pipeline.print_exposure_factor,
            "pipeline calibrated"
        );
        Ok(pipeline)
    }

    /// Print exposure normalization — mirror Python's
    /// `_compute_exposure_factor_midgray` in
    /// `spektrafilm/runtime/stages/printing.py`. There are two
    /// candidate factors:
    ///   * `factor_midgray`     = 1 / geomean(raw_midgray)
    ///   * `factor_midgray_comp`= 1 / geomean(raw_midgray_with_neg_EV)
    /// and four flag combinations of
    /// `enlarger.normalize_print_exposure` × `enlarger.print_exposure_compensation`.
    ///
    /// With both flags ON (defaults) and no EV compensation,
    /// Python returns `factor_midgray_comp == 1.0`. Rust used to
    /// unconditionally apply `factor_midgray` here, which biased
    /// the print exposure by ~3% on every render and was the root
    /// cause of the residual Python-parity drift in the print stage.
    ///
    /// A gray patch through the film and the enlarger, so it takes
    /// microseconds: [`Self::with_params`] reruns it, and an exposure
    /// change doesn't need a newly calibrated pipeline.
    fn compute_print_exposure_factor(&self) -> f64 {
        let params = &self.params;
        // The simplified pipeline (`Pipeline::new`) has no upsampler and
        // doesn't normalize the print exposure.
        let Some(lut) = &self.tc_lut else {
            return 1.0;
        };
        // Midgray sensor raw for the print-exposure normalization — always in
        // sRGB (Python `_rgb_to_film_raw` default), through the upsampler's
        // TC LUT. `scale` folds the EV compensation for the `_comp` branch.
        let midgray_raw = |scale: f64| -> [f64; 3] {
            enlarger::midgray_raw_hanatos(
                lut,
                &select_illuminant(&self.front_illuminant),
                params.settings.use_cat16,
                scale,
            )
        };

        // Auto exposure lands mid-grey at raw 1 on the real negative, so the
        // reference takes the scale it would apply to the grey card (upstream
        // `_midgray_autoexposure_scale`), which makes up a camera filter's
        // light loss. The compensated reference takes the same scale.
        let raw_midgray = midgray_raw(1.0);
        let autoexposure_scale = if params.camera.auto_exposure {
            let field = [stages::filming::raw_field_value(raw_midgray)];
            stages::filming::measure_field_autoexposure_ev(
                &field,
                1,
                1,
                &params.camera.auto_exposure_method,
                1.0,
            )
            .exp2()
        } else {
            1.0
        };
        let scaled = |raw: [f64; 3]| raw.map(|v| v * autoexposure_scale);

        // Compute midgray spectral density (gray card through full filming path)
        let density_spectral_midgray =
            enlarger::midgray_density_spectral_from_raw(scaled(raw_midgray), &self.film, params);
        let factor_midgray = enlarger::compute_exposure_factor(
            &density_spectral_midgray,
            &self.print_illuminant,
            &self.print_sensitivity,
        );
        // Python builds `density_spectral_midgray_comp` whenever
        // `print_exposure_compensation` is on — even when EV == 0, in
        // which case `rgb_midgray_comp = rgb_midgray * 2^0` and so
        // `factor_midgray_comp == factor_midgray`. We have to mirror
        // that (NOT short-circuit to 1.0) because the
        // `factor_midgray_comp` branch is what gets returned by default.
        let factor_midgray_comp = if !params.enlarger.print_exposure_compensation {
            1.0
        } else if params.camera.exposure_compensation_ev == 0.0 {
            factor_midgray
        } else {
            // Python: `rgb_midgray_comp = rgb_midgray * 2 ** exposure_compensation_ev`.
            let scale = 2.0f64.powf(params.camera.exposure_compensation_ev as f64);
            let density_spectral_midgray_comp = enlarger::midgray_density_spectral_from_raw(
                scaled(midgray_raw(scale)),
                &self.film,
                params,
            );
            enlarger::compute_exposure_factor(
                &density_spectral_midgray_comp,
                &self.print_illuminant,
                &self.print_sensitivity,
            )
        };
        match (
            params.enlarger.normalize_print_exposure,
            params.enlarger.print_exposure_compensation,
        ) {
            (true, true) => factor_midgray_comp,
            (true, false) => factor_midgray,
            (false, true) => factor_midgray_comp / factor_midgray,
            (false, false) => 1.0,
        }
    }

    /// Panics if the params ask for an invalid working size; see
    /// [`Self::try_process_with_backend`].
    pub fn process(&self, image: ImageBuf, backend: &dyn ComputeBackend) -> ImageBuf {
        self.process_with_backend(image, backend).0
    }

    /// Return the backend that actually rendered the image, including a
    /// capacity-triggered CPU fallback, for CLI and native-helper reporting.
    /// Panics if the params ask for an invalid working size; callers that
    /// take sizes from users prepare the image with
    /// [`crate::image_size::prepare`] first, or use the fallible version.
    pub fn process_with_backend<'a>(
        &self,
        image: ImageBuf,
        backend: &'a dyn ComputeBackend,
    ) -> (ImageBuf, &'a str) {
        self.try_process_with_backend(image, backend)
            .unwrap_or_else(|e| panic!("{e}"))
    }

    /// [`Self::process_with_backend`], failing before any allocation at the
    /// working size if the params ask for an invalid one.
    pub fn try_process_with_backend<'a>(
        &self,
        image: ImageBuf,
        backend: &'a dyn ComputeBackend,
    ) -> Result<(ImageBuf, &'a str), SizeError> {
        let (image, used_backend) = self.process_scan(image, backend)?;
        Ok((self.apply_post(image), used_backend))
    }

    /// The post adjustments, last, on the scanned photograph, clipped to
    /// what a display holds first.
    fn apply_post(&self, mut image: ImageBuf) -> ImageBuf {
        // Qlick Lab: the effects on the scan come first.
        if !self.params.effects.is_identity() {
            crate::effects::apply(&mut image, &self.params.effects);
        }
        let post = &self.params.post;
        if !post.is_identity() {
            clip_to_display(&mut image, self.params.io.output_cctf_encoding);
            crate::post::PostProcess::new(
                post,
                self.params.io.output_cctf_encoding,
                &self.params.io.output_color_space,
            )
            .apply(&mut image);
        }
        image
    }

    /// Everything up to and including the scan, without the post adjustments.
    fn process_scan<'a>(
        &self,
        image: ImageBuf,
        backend: &'a dyn ComputeBackend,
    ) -> Result<(ImageBuf, &'a str), SizeError> {
        let stage_timings = stage_timings_enabled();
        // Working-resolution rescale (Image Size, or the legacy
        // io.upscale_factor) — mirrors Python's ResizingService.crop_and_rescale.
        // Done first so the whole pipeline (grain, halation, and the
        // diffusion-filter kernel size, which scales with the image) runs at
        // the chosen resolution. pixel_size_um is derived per-stage from the
        // image dims, so it follows automatically.
        // Auto exposure meters the full frame before the resize.
        let t = Instant::now();
        let autoexposure_ev = self.frame_autoexposure_ev(&image);
        print_stage_timing(stage_timings, "autoexposure", t);
        let t = Instant::now();
        let image = self.rescale_working(image)?;
        print_stage_timing(stage_timings, "rescale", t);
        static CPU: spektrafilm_gpu::cpu_backend::CpuBackend = spektrafilm_gpu::cpu_backend::CpuBackend;
        let mut backend = backend;
        if let Err(reason) = backend.image_capacity(image.width, image.height) {
            tracing::warn!(%reason, "GPU capacity exceeded; rendering on CPU");
            backend = &CPU;
        }
        tracing::info!(backend = backend.name(), "pipeline: start");

        // Scanner B&W/slide exposure correction (no-op unless scanner
        // white/black correction is on for a slide or print scan). Computed
        // up front so both the GPU-resident and per-stage paths share it.
        let t = Instant::now();
        let color_ref = crate::color_reference::ColorReference::compute(
            &self.film,
            &self.print,
            &self.params,
            &self.print_illuminant,
            self.print_exposure_factor,
            self.preflash_raw,
        );
        print_stage_timing(stage_timings, "color_reference", t);

        // GPU fast path: dispatch the whole filming→printing→scanning chain
        // (or filming→scanning when scan_film) as a single GPU command
        // buffer — one upload + one readback total. WGSL runs the
        // extended resident chain, including camera/scanner lens blur,
        // highlight boost, and enlarger diffusion. Backends that do not
        // implement the resident chain return `None` and fall through.
        if self.tc_lut.is_some() && !self.params.io.no_film {
            let run = |params: &spektrafilm_gpu::FilmChainParams<'_>| backend.try_run_film_chain(params);
            match self.try_gpu_resident(&image, None, false, backend, &color_ref, autoexposure_ev, run) {
                Ok(Some(out)) => {
                    tracing::info!("pipeline: gpu-resident fast path complete");
                    return Ok((self.finish_resident(out, backend), backend.name()));
                }
                Err(reason) => {
                    // Returning None alone would dispatch the individual GPU
                    // stages next and hit the same allocation/binding failure.
                    tracing::warn!(%reason, "GPU effects exceed capacity; rendering on CPU");
                    backend = &CPU;
                }
                Ok(None) => {}
            }
        }

        if self.params.io.no_film {
            let t = Instant::now();
            let result = self.process_no_film(image, backend, &color_ref);
            print_stage_timing(stage_timings, "no_film", t);
            return Ok((result, backend.name()));
        }

        let edge_guide = self.edge_guide(&image);
        let lab_meter = self.lab_scanning().then(|| self.frame_lab_meter(&image, autoexposure_ev));
        let t = Instant::now();
        let log_raw = stages::filming::expose(
            image,
            &self.film,
            &self.params,
            backend,
            self.tc_lut.as_ref(),
            &select_illuminant(&self.front_illuminant),
            color_ref.filming_exposure_correction,
            autoexposure_ev,
        );
        print_stage_timing(stage_timings, "filming_expose", t);
        dump_if_env("SPEKTRAFILM_DUMP_FILM_LOG_RAW", &log_raw);
        let t = Instant::now();
        let filmed = stages::filming::develop(log_raw, &self.film, &self.params, backend);
        print_stage_timing(stage_timings, "filming_develop", t);
        tracing::info!("pipeline: filming complete");
        dump_if_env("SPEKTRAFILM_DUMP_FILM_DENSITY", &filmed);

        let result = if let Some(meter) = lab_meter {
            let t = Instant::now();
            // The dodges and burns: the scan's light, as the lab scanner takes it (`crate::lab_scan::process_cpu`).
            let light = crate::dodge_burn::ExposureMap::build_guided(&self.params.dodge_burn, filmed.width, filmed.height, edge_guide.as_deref())
                .map(|map| map.light(filmed.width, filmed.height));
            let result = crate::lab_scan::process_cpu(filmed, self, &meter, backend, &self.output_gamut, None, light.as_deref());
            print_stage_timing(stage_timings, "lab_scan", t);
            result
        } else if self.params.io.scan_film {
            let t = Instant::now();
            let result = stages::scanning::process(
                filmed,
                &self.film,
                &self.params,
                backend,
                &color_ref,
                &self.output_gamut,
            );
            print_stage_timing(stage_timings, "scanning", t);
            tracing::info!("pipeline: scanning complete (film scan)");
            result
        } else {
            let t = Instant::now();
            let local = crate::dodge_burn::ExposureMap::build_guided(&self.params.dodge_burn, filmed.width, filmed.height, edge_guide.as_deref());
            let printed = stages::printing::process_with_calibration(
                filmed,
                &self.film,
                &self.print,
                &self.params,
                backend,
                &self.print_illuminant,
                self.print_exposure_factor,
                self.preflash_raw,
                color_ref.printing_exposure_correction,
                local.as_ref(),
            );
            print_stage_timing(stage_timings, "printing", t);
            tracing::info!("pipeline: printing complete");
            dump_if_env("SPEKTRAFILM_DUMP_PRINT_DENSITY", &printed);
            let t = Instant::now();
            let result = stages::scanning::process(
                printed,
                &self.print,
                &self.params,
                backend,
                &color_ref,
                &self.output_gamut,
            );
            print_stage_timing(stage_timings, "scanning", t);
            tracing::info!("pipeline: scanning complete");
            result
        };
        Ok((result, backend.name()))
    }

    /// Qlick Lab: no film (`io.no_film`, [`stages::no_film`]). With no paper,
    /// the image with the effects added; on a paper, the image read as a
    /// scanned negative and printed.
    fn process_no_film(
        &self,
        image: ImageBuf,
        backend: &dyn ComputeBackend,
        color_ref: &crate::color_reference::ColorReference,
    ) -> ImageBuf {
        let edge_guide = self.edge_guide(&image);
        if self.params.reprint.active() {
            let local = crate::dodge_burn::ExposureMap::build_guided(&self.params.dodge_burn, image.width, image.height, edge_guide.as_deref());
            let linear = crate::reprint::develop(image, &self.params, local.as_ref()).expect("Invalid scan settings or pixels");
            return stages::no_film::output(linear, &self.params, &self.output_gamut);
        }
        let linear = stages::no_film::prepare(image, &self.params);
        if self.params.io.scan_film {
            let linear = stages::no_film::effects(linear, &self.film, &self.params, backend);
            return stages::no_film::output(linear, &self.params, &self.output_gamut);
        }
        let density = stages::no_film::negative_density(linear, &self.film, &self.params);
        let density = stages::no_film::grain(density, &self.film, &self.params);
        let local = crate::dodge_burn::ExposureMap::build_guided(&self.params.dodge_burn, density.width, density.height, edge_guide.as_deref());
        let printed = stages::printing::process_with_calibration(
            density,
            &self.film,
            &self.print,
            &self.params,
            backend,
            &self.print_illuminant,
            self.print_exposure_factor,
            self.preflash_raw,
            color_ref.printing_exposure_correction,
            local.as_ref(),
        );
        stages::scanning::process(printed, &self.print, &self.params, backend, color_ref, &self.output_gamut)
    }

    /// The CPU chain on a small image, keeping its taps: the film's log10
    /// exposure, the paper's log10 exposure (`None` when the film is
    /// scanned directly), and the scan. For the tone graph
    /// ([`crate::tone_curve`]), so the params should be per-pixel; auto
    /// exposure isn't applied.
    pub fn process_taps(&self, image: ImageBuf) -> (ImageBuf, Option<ImageBuf>, ImageBuf) {
        static CPU: spektrafilm_gpu::cpu_backend::CpuBackend = spektrafilm_gpu::cpu_backend::CpuBackend;
        let backend: &dyn ComputeBackend = &CPU;
        let color_ref = crate::color_reference::ColorReference::compute(
            &self.film,
            &self.print,
            &self.params,
            &self.print_illuminant,
            self.print_exposure_factor,
            self.preflash_raw,
        );
        let no_film = self.params.io.no_film.then(|| image.clone());
        let log_film = stages::filming::expose(
            image,
            &self.film,
            &self.params,
            backend,
            self.tc_lut.as_ref(),
            &select_illuminant(&self.front_illuminant),
            color_ref.filming_exposure_correction,
            0.0,
        );
        if let Some(image) = no_film {
            // The film's exposure stands for the image's own light.
            let image_copy = image.clone();
            let scan = self.process_no_film(image, backend, &color_ref);
            if self.params.io.scan_film {
                return (log_film, None, scan);
            }
            let linear = stages::no_film::prepare(image_copy, &self.params);
            let density = stages::no_film::negative_density(linear, &self.film, &self.params);
            let log_paper = stages::printing::expose_calibrated(
                density,
                &self.film,
                &self.print,
                &self.params,
                backend,
                &self.print_illuminant,
                self.print_exposure_factor,
                self.preflash_raw,
                color_ref.printing_exposure_correction,
                None,
            );
            return (log_film, Some(log_paper), scan);
        }
        let filmed = stages::filming::develop(log_film.clone(), &self.film, &self.params, backend);
        if self.params.io.scan_film {
            let scan = stages::scanning::process(filmed, &self.film, &self.params, backend, &color_ref, &self.output_gamut);
            return (log_film, None, scan);
        }
        let log_paper = stages::printing::expose_calibrated(
            filmed,
            &self.film,
            &self.print,
            &self.params,
            backend,
            &self.print_illuminant,
            self.print_exposure_factor,
            self.preflash_raw,
            color_ref.printing_exposure_correction,
            None,
        );
        let printed = stages::printing::develop(&log_paper, &self.print, &self.params, backend);
        let scan = stages::scanning::process(printed, &self.print, &self.params, backend, &color_ref, &self.output_gamut);
        (log_film, Some(log_paper), scan)
    }

    /// Qlick Lab: the print meter's Auto Contrast and Auto Brightness for the
    /// frame whose metering frame is `metering` (the whole frame, small;
    /// [`stages::filming::metering_preview`]), with Tone on the print. The
    /// frame is averaged on a coarse grid and each cell goes through the film
    /// and the enlarger, as exposed, to the paper's log exposure, with no
    /// grain, halation or diffusion. None without a print. On the CPU.
    pub fn print_meter(&self, metering: &ImageBuf) -> Option<crate::print_tone::PrintMeter> {
        static CPU: spektrafilm_gpu::cpu_backend::CpuBackend = spektrafilm_gpu::cpu_backend::CpuBackend;
        if !crate::print_tone::on_print(&self.params) {
            return None;
        }
        let backend: &dyn ComputeBackend = &CPU;
        let mut params = self.params.clone();
        params.film_render.grain.active = false;
        params.film_render.halation.active = false;
        params.film_render.halation.boost_ev = 0.0;
        params.camera.diffusion_filter.active = false;
        params.camera.lens_blur_um = 0.0;
        params.enlarger.diffusion_filter.active = false;
        // The straight print is metered: no spots on its coarse cells, no dodges.
        params.spotting = Default::default();
        let color_ref = crate::color_reference::ColorReference::compute(
            &self.film,
            &self.print,
            &params,
            &self.print_illuminant,
            self.print_exposure_factor,
            self.preflash_raw,
        );
        let cells = crate::print_tone::meter_cells(metering);
        let density = if params.io.no_film {
            let linear = stages::no_film::prepare(cells, &params);
            stages::no_film::negative_density(linear, &self.film, &params)
        } else {
            let ev = self.frame_autoexposure_ev(metering);
            let log_raw = stages::filming::expose(
                cells,
                &self.film,
                &params,
                backend,
                self.tc_lut.as_ref(),
                &select_illuminant(&self.front_illuminant),
                color_ref.filming_exposure_correction,
                ev,
            );
            stages::filming::develop(log_raw, &self.film, &params, backend)
        };
        let log_paper = stages::printing::expose_calibrated(
            density,
            &self.film,
            &self.print,
            &params,
            backend,
            &self.print_illuminant,
            self.print_exposure_factor,
            self.preflash_raw,
            color_ref.printing_exposure_correction,
            None,
        );
        let log_exposure = self.print.log_exposure_f64();
        // The paper ungraded: the meter chooses the grade.
        let mut ungraded = params.clone();
        ungraded.print_render.tone.contrast = 0.0;
        let curves = crate::print_tone::paper_curves(&self.print, &ungraded, &log_exposure);
        crate::print_tone::meter(&log_paper, &curves, &log_exposure)
    }

    /// The film's raw exposure of an auto-exposure metering frame
    /// ([`stages::filming::metering_preview`]) before any exposure scale, and
    /// the auto-exposure EV metered on it (the exposure as shot with auto
    /// exposure off: [`Self::frame_autoexposure_ev`]), as
    /// [`Self::autoexposure_ev`] meters it. On the CPU.
    pub fn metering_film_raw(&self, preview: &ImageBuf) -> (ImageBuf, f64) {
        static CPU: spektrafilm_gpu::cpu_backend::CpuBackend = spektrafilm_gpu::cpu_backend::CpuBackend;
        let raw = stages::filming::encoded_rgb_to_film_raw(
            preview,
            &self.params,
            &CPU,
            self.tc_lut.as_ref(),
            &select_illuminant(&self.front_illuminant),
        )
        .unwrap_or_else(|| preview.clone());
        let ev = if self.params.camera.auto_exposure { self.metered_ev(&raw) } else { self.params.io.as_shot_base_ev() };
        (raw, ev)
    }

    /// The meter's EV on a metering frame's film `raw`; Qlick Lab's `scene`
    /// meter moves the frame only part of the way from its exposure as shot
    /// ([`stages::filming::scene_exposure_ev`]) and, with
    /// `camera.auto_exposure_headroom`, no further than the film's highlights
    /// hold ([`stages::filming::scene_autoexposure_ev`]).
    fn metered_ev(&self, raw: &ImageBuf) -> f64 {
        let method = &self.params.camera.auto_exposure_method;
        if method == "scene" {
            let headroom = self.params.camera.auto_exposure_headroom.then(|| stages::filming::film_headroom_stops(&self.film));
            return stages::filming::scene_autoexposure_ev(raw, self.params.io.as_shot_ev, headroom);
        }
        stages::filming::measure_raw_autoexposure_ev(raw, method, 1.0)
    }

    /// The film's raw exposure of a metering frame after the whole exposure
    /// and Prep, as the render exposes the film: for the tone graph's
    /// histogram when Prep reshapes the tones (more than its uniform
    /// exposure), so [`Self::metering_film_raw`]'s stops can't simply be
    /// shifted. `autoexposure_ev` is the EV metered before Prep. On the CPU.
    pub fn metering_film_raw_prepared(&self, preview: &ImageBuf, autoexposure_ev: f64) -> Result<ImageBuf, String> {
        static CPU: spektrafilm_gpu::cpu_backend::CpuBackend = spektrafilm_gpu::cpu_backend::CpuBackend;
        let rgb = stages::filming::prepare_input(preview.clone(), &self.params, autoexposure_ev)?;
        Ok(stages::filming::rgb_to_film_raw(
            &rgb,
            &self.params,
            &CPU,
            self.tc_lut.as_ref(),
            &select_illuminant(&self.front_illuminant),
        )
        .unwrap_or(rgb))
    }

    /// Run only the GPU-resident path from a borrowed image. This is used by
    /// the live GUI when it has already decided the working resolution, so a
    /// full-resolution preview does not need to deep-clone the loaded image
    /// just to satisfy `process(ImageBuf)`. `None` if the params still ask
    /// for a working size: `process` resizes first.
    pub fn process_resident_borrowed(
        &self,
        image: &ImageBuf,
        backend: &dyn ComputeBackend,
    ) -> Option<ImageBuf> {
        let run = |params: &spektrafilm_gpu::FilmChainParams<'_>| backend.try_run_film_chain(params);
        let out = self.borrowed_resident(image, None, true, backend, run)?;
        let out = self.finish_resident(out, backend);
        Some(self.apply_post(out))
    }

    /// [`Self::process_resident_borrowed`] in two halves around the GPU
    /// readback, for browsers, where it can't block: this submits the chain,
    /// made into `output`, and [`Self::finish_submitted`] finishes it once
    /// `on_mapped` has run. Ask for display output only when
    /// [`Self::display_on_gpu`]. `image_key` names `image`'s pixels
    /// ([`spektrafilm_gpu::FilmChainParams::image_key`]).
    pub fn submit_resident(
        &self,
        image: &ImageBuf,
        image_key: Option<u64>,
        backend: &dyn ComputeBackend,
        output: spektrafilm_gpu::ChainOutput,
        on_mapped: Box<dyn FnOnce() + Send>,
    ) -> Option<Box<dyn spektrafilm_gpu::PendingFilmChain>> {
        let submit =
            |params: &spektrafilm_gpu::FilmChainParams<'_>| backend.submit_film_chain(params, output, on_mapped);
        self.borrowed_resident(image, image_key, false, backend, submit)
    }

    /// The finished chain: a scan finished as `process_resident_borrowed`
    /// finishes it, display output as it is.
    pub fn finish_submitted(
        &self,
        pending: Box<dyn spektrafilm_gpu::PendingFilmChain>,
        backend: &dyn ComputeBackend,
    ) -> spektrafilm_gpu::ChainResult {
        match pending.finish() {
            spektrafilm_gpu::ChainResult::Scan(out) => {
                spektrafilm_gpu::ChainResult::Scan(self.apply_post(self.finish_resident(out, backend)))
            }
            display => display,
        }
    }

    /// Whether the resident chain's display output
    /// ([`spektrafilm_gpu::ChainOutput::Rgba8`], with [`Self::display_post`])
    /// is what `preview::display_rgba` makes of the finished, post-adjusted
    /// scan: an sRGB output, encoded on the GPU if at all.
    pub fn display_on_gpu(&self, backend: &dyn ComputeBackend) -> bool {
        let output = spektrafilm_math::colorspace::RgbColourspace::output(&self.params.io.output_color_space);
        backend.resident_chain_applies_post_scan()
            && output.name == spektrafilm_math::colorspace::SRGB.name
            && (!self.params.io.output_cctf_encoding || self.gpu_encodes_output())
            && (self.params.io.output_cctf_encoding || self.params.post.curves.tabulated().is_none())
    }

    /// The post adjustments for the GPU display pass, as [`Self::apply_post`]
    /// makes them; none when they change nothing.
    pub fn display_post(&self) -> Option<spektrafilm_gpu::DisplayPost> {
        let post = &self.params.post;
        (!post.is_identity()).then(|| {
            crate::post::PostProcess::new(post, self.params.io.output_cctf_encoding, &self.params.io.output_color_space)
                .display()
        })
    }

    fn borrowed_resident<T>(
        &self,
        image: &ImageBuf,
        image_key: Option<u64>,
        film_cache: bool,
        backend: &dyn ComputeBackend,
        run: impl FnOnce(&spektrafilm_gpu::FilmChainParams<'_>) -> Option<T>,
    ) -> Option<T> {
        self.tc_lut.as_ref()?;
        let io = &self.params.io;
        // Qlick Lab: no film runs on the CPU (`process_no_film`).
        if io.no_film || io.photo_long_side_px.is_some() || (io.upscale_factor - 1.0).abs() >= 1e-6 {
            return None;
        }
        match self.window {
            Some(window) => backend.image_capacity(window.width, window.height).ok()?,
            None => backend.image_capacity(image.width, image.height).ok()?,
        }
        tracing::info!(
            backend = backend.name(),
            "pipeline: borrowed resident start"
        );
        let color_ref = crate::color_reference::ColorReference::compute(
            &self.film,
            &self.print,
            &self.params,
            &self.print_illuminant,
            self.print_exposure_factor,
            self.preflash_raw,
        );
        let autoexposure_ev = self.frame_autoexposure_ev(image);
        self.try_gpu_resident(image, image_key, film_cache, backend, &color_ref, autoexposure_ev, run).ok()?
    }

    /// Qlick Lab: the film read by the lab scanner ([`crate::lab_scan`]); slides are scanned as they are.
    pub fn lab_scanning(&self) -> bool {
        self.params.lab_scan.active && !self.params.io.no_film && !self.film.is_positive()
    }

    /// Qlick Lab: films `image` and develops it, grain and glare off, on the CPU.
    fn film_alone(&self, image: ImageBuf, autoexposure_ev: f64) -> ImageBuf {
        static CPU: spektrafilm_gpu::cpu_backend::CpuBackend = spektrafilm_gpu::cpu_backend::CpuBackend;
        let color_ref = crate::color_reference::ColorReference::compute(
            &self.film,
            &self.print,
            &self.params,
            &self.print_illuminant,
            self.print_exposure_factor,
            self.preflash_raw,
        );
        let log_raw = stages::filming::expose(
            image,
            &self.film,
            &self.params,
            &CPU,
            self.tc_lut.as_ref(),
            &select_illuminant(&self.front_illuminant),
            color_ref.filming_exposure_correction,
            autoexposure_ev,
        );
        stages::filming::develop(log_raw, &self.film, &self.params, &CPU)
    }

    /// Qlick Lab: the dye amounts of greys exposed `stops` over mid-grey, as this film develops them: the camera,
    /// Prep, the couplers and halation left out (a grey patch of its own each, so nothing spreads between them).
    pub(crate) fn film_greys(&self, stops: &[f64]) -> Vec<[f64; 3]> {
        let mut params = self.params.clone();
        params.camera.auto_exposure = false;
        params.camera.exposure_compensation_ev = 0.0;
        params.prep = Default::default();
        params.spotting = Default::default();
        params.io.input_cctf_decoding = false;
        params.io.crop = false;
        params.io.photo_long_side_px = None;
        params.io.upscale_factor = 1.0;
        params.film_render.dir_couplers = Default::default();
        params.film_render.halation = Default::default();
        params.film_render.grain.active = false;
        params.film_render.glare.active = false;
        let filming = self.clone().with_params(params);
        use rayon::prelude::*;
        stops
            .par_iter()
            .map(|s| {
                let grey = from_f64(crate::lab_scan::look::MIDGRAY * s.exp2());
                let developed = filming.film_alone(ImageBuf::from_data(2, 2, vec![grey; 12]), 0.0);
                let n = (developed.data.len() / 3).max(1) as f64;
                let mut mean = [0.0; 3];
                for px in developed.data.chunks_exact(3) {
                    for c in 0..3 {
                        mean[c] += spektrafilm_math::precision::to_f64(px[c]) / n;
                    }
                }
                mean
            })
            .collect()
    }

    /// Meter a frame's lab-scanner density, colour cast, and HyperTone guide on the CPU (grain and glare off)
    /// from a small metering preview image. From Negs 0.22.1.
    pub fn meter_lab_scan(&self, preview: &ImageBuf, autoexposure_ev: f64) -> crate::lab_scan::meter::LabMeter {
        let kind = crate::lab_scan::look::FilmKind::of(&self.film);
        let mut params = self.params.clone();
        params.film_render.grain.active = false;
        params.film_render.glare.active = false;
        params.io.photo_long_side_px = None;
        params.io.upscale_factor = 1.0;
        let meter_pipe = self.clone().with_params(params);
        let filmed = meter_pipe.film_alone(preview.clone(), autoexposure_ev);
        let lut = crate::lab_scan::lut::LabExposureLut::for_pipeline(self);
        let stops = crate::lab_scan::to_stops_image(&filmed, Some(&lut));
        crate::lab_scan::meter::LabMeter::from_stops_image(&stops, kind.is_bw())
    }

    /// The lab-scanner meter for `image`, metered on `metering_preview` or a downscaled copy of `image`.
    pub fn frame_lab_meter(&self, image: &ImageBuf, autoexposure_ev: f64) -> std::sync::Arc<crate::lab_scan::meter::LabMeter> {
        let preview = match &self.metering_preview {
            Some(p) => p.clone(),
            None => stages::filming::metering_preview(image),
        };
        std::sync::Arc::new(self.meter_lab_scan(&preview, autoexposure_ev))
    }

    /// Qlick Lab: the whole frame's guide for a part of it given alone ([`Self::with_cut_window`]), so its
    /// strokes keep to the same edges as the whole frame's.
    pub fn with_edge_guide(mut self, guide: Option<std::sync::Arc<crate::dodge_burn::EdgeGuide>>) -> Self {
        self.given_edge_guide = guide;
        self
    }

    /// Qlick Lab: the photograph the dodges and burns that keep to edges follow, from the whole frame as it comes
    /// in; none when no mask keeps to edges. A part of the frame given alone takes the whole frame's
    /// ([`Self::with_edge_guide`]); without it, the strokes are drawn as painted.
    fn edge_guide(&self, image: &ImageBuf) -> Option<std::sync::Arc<crate::dodge_burn::EdgeGuide>> {
        if !self.params.dodge_burn.follows_edges() {
            return None;
        }
        if self.window_frame.is_some() {
            return self.given_edge_guide.clone();
        }
        crate::dodge_burn::EdgeGuide::of(image).map(std::sync::Arc::new)
    }

    /// Resize the working image to the requested size, mirroring Python's
    /// `ResizingService.crop_and_rescale`: Image Size's Longest side, for the
    /// full frame since the pipeline doesn't know the crop, or the legacy
    /// `io.upscale_factor`. No-op at Original. Lets callers trade resolution
    /// for speed, or enlarge so grain and halation form at the larger size.
    fn rescale_working(&self, image: ImageBuf) -> Result<ImageBuf, SizeError> {
        let mut params = self.params.clone();
        Ok(crate::image_size::prepare(image, &mut params, None)?.0)
    }

    /// Try the GPU-resident fast path. Builds all the per-stage data and
    /// hands it to the backend's `try_run_film_chain`. The output is linear RGB,
    /// unclipped, unless the backend applies the post-scan pass; see
    /// `finish_resident`.
    fn try_gpu_resident<T>(
        &self,
        image: &ImageBuf,
        image_key: Option<u64>,
        film_cache: bool,
        backend: &dyn ComputeBackend,
        color_ref: &crate::color_reference::ColorReference,
        autoexposure_ev: f64,
        run: impl FnOnce(&spektrafilm_gpu::FilmChainParams<'_>) -> Option<T>,
    ) -> Result<Option<T>, String> {
        // Qlick Lab: the lab scanner's pass (Negs 0.22.1). Its dodges and burns are the scan's light, which the
        // GPU chain doesn't take: with them, the CPU scans.
        let lab_scanning = self.lab_scanning();
        if lab_scanning && !self.params.dodge_burn.is_identity() {
            return Ok(None);
        }
        let owned_lab_scan = lab_scanning.then(|| {
            let meter = self.frame_lab_meter(image, autoexposure_ev);
            crate::lab_scan::OwnedLabScanGpu::build(self, &meter, image.width, image.height, None)
        });
        let edge_guide = self.edge_guide(image);
        // The front pass expects linear RGB. Decoded pixels aren't the
        // caller's, so they have no key.
        let decoded;
        let prepared;
        // Exposure-only Prep is a uniform gain: it joins the exposure scale
        // below (float rounding from the CPU's per-pixel multiply, approved
        // for the GPU path), so the upload keeps its source key.
        // Spotting mends the frame's pixels, so it needs Prep's copy.
        let spotting = !self.params.spotting.is_identity();
        let fold_prep_exposure = self.params.prep.is_exposure_only() && !spotting;
        let prep_active = (!self.params.prep.is_identity() || spotting) && !fold_prep_exposure;
        // Other Prep changes the upload, including through its whole-frame spatial base.
        // A source-image cache key cannot identify these newly prepared pixels;
        // a kept prepared frame has its own, so a Lab edit doesn't upload it again.
        let mut image_key = image_key.filter(|_| !self.params.io.input_cctf_decoding && !prep_active);
        let image = if prep_active {
            let key = crate::prep::PreparedKey::new(image, &self.params, autoexposure_ev);
            let cached = self.prepared_frame.as_ref().and_then(|frame| frame.take(&key));
            let upload = cached.as_ref().map(|(_, upload)| *upload);
            prepared = match cached {
                Some((image, _)) => image,
                None => std::sync::Arc::new(stages::filming::prepare_input_from(image, &self.params, autoexposure_ev)?),
            };
            if let Some(frame) = &self.prepared_frame {
                image_key = Some(frame.put(key, prepared.clone(), upload));
            }
            &*prepared
        } else if self.params.io.input_cctf_decoding {
            let mut d = image.clone();
            stages::filming::decode_input_cctf(&mut d, &self.params);
            decoded = d;
            &decoded
        } else {
            image
        };
        if !prep_active && let Some(frame) = &self.prepared_frame {
            frame.clear(); // neutral Prep needs no copy of the frame
        }
        // Qlick Lab: a window of the frame: the frame's sizes, the window's pixels.
        let frame_size = self.window_frame.filter(|_| self.window.is_some()).unwrap_or((image.width, image.height));
        let window = self.window.filter(|w| {
            let within = w.x.saturating_add(w.width) <= frame_size.0 && w.y.saturating_add(w.height) <= frame_size.1;
            let cut_already = self.window_frame.is_none() || ((w.width, w.height) == (image.width, image.height) && !prep_active);
            within && cut_already
        });
        if self.window.is_some() && (window.is_none() || !self.windows(backend)) {
            return Err("this frame can't be developed in part".into());
        }
        let cut;
        let image = match window {
            Some(window) => {
                // Uploaded each time: the film-side cache keeps what comes of it.
                image_key = None;
                if self.window_frame.is_some() {
                    image
                } else {
                    cut = window.cut(image);
                    &cut
                }
            }
            None => image,
        };
        // The uploaded pixels' name for the film-side cache: the caller's
        // frame, then what made `image` of it (as `PreparedKey`, and more).
        let film_cache = self.film_cache.filter(|_| film_cache).map(|(slot, frame)| {
            let mut name = frame.to_le_bytes().to_vec();
            name.push(self.params.io.input_cctf_decoding as u8);
            name.extend(self.params.io.input_color_space.as_bytes());
            name.push(0);
            if prep_active {
                name.extend(autoexposure_ev.to_bits().to_le_bytes());
                name.extend(self.params.camera.exposure_compensation_ev.to_bits().to_le_bytes());
                name.extend(format!("{:?}", self.params.prep).as_bytes());
                name.extend(format!("{:?}", self.params.spotting).as_bytes());
            }
            if let Some(Window { x, y, width, height }) = window {
                name.extend(b"window");
                for v in [x, y, width, height, frame_size.0, frame_size.1] {
                    name.extend(v.to_le_bytes());
                }
            }
            spektrafilm_gpu::FilmCacheSlot { slot, image: name }
        });
        // Bake the exposure scale (auto-exposure × manual EV compensation ×
        // an exposure-only Prep)
        // into the front-pass matrix. The upsampler is homogeneous in the
        // input RGB, so scaling the matrix is
        // equivalent to scaling the input — saves a separate "scale" compute
        // pass at the head of the chain. The auto exposure is metered on the
        // CPU, on the ≤256 px metering frame, by the caller.
        let mut exposure_scale_f64 = 1.0f64;
        if !prep_active {
            if autoexposure_ev != 0.0 {
                exposure_scale_f64 *= autoexposure_ev.exp2();
            }
            if self.params.camera.exposure_compensation_ev != 0.0 {
                exposure_scale_f64 *= 2.0f64.powf(self.params.camera.exposure_compensation_ev as f64);
            }
            if fold_prep_exposure {
                exposure_scale_f64 *= (self.params.prep.exposure_ev as f64).exp2();
            }
        }
        // B&W/slide filming exposure correction is a linear scale on the raw
        // film exposure (CPU: `raw *= factor` before log10). Since the
        // upsampler is homogeneous in the input RGB, folding it into the
        // exposure scale is equivalent. 1.0 (no-op) on every path except a
        // corrected slide scan.
        exposure_scale_f64 *= color_ref.filming_exposure_correction;
        let fold_exposure = |m: &mut [[f64; 3]; 3]| {
            if (exposure_scale_f64 - 1.0).abs() > 1e-9 {
                for row in m.iter_mut() {
                    for v in row.iter_mut() {
                        *v *= exposure_scale_f64;
                    }
                }
            }
        };

        // Front pass: TC LUT lookup, with the same exposure fold as the CPU
        // `expose` dispatch.
        let front = {
            let Some(tc_lut) = self.tc_lut.as_ref() else { return Ok(None) };
            let ref_illuminant = select_illuminant(&self.front_illuminant);
            let mut rgb_to_adapted = spektrafilm_math::spectral::build_rgb_to_adapted_xyz(
                &self.params.io.input_color_space,
                &ref_illuminant,
                self.params.settings.use_cat16,
            );
            fold_exposure(&mut rgb_to_adapted);
            spektrafilm_gpu::FrontPass::Hanatos2025 {
                tc_lut,
                rgb_to_adapted_xyz: rgb_to_adapted,
                guard: self.params.settings.spectral_boundary == crate::params::SpectralBoundary::Guard,
            }
        };

        // Film density curves: normalized (filming.develop subtracts nanmin).
        let film_log_exp = self.film.log_exposure_f64();
        let film_curves = self.film.density_curves_f64();
        let film_curves_norm =
            spektrafilm_model::density_curves::normalize_density_curves_f64(&film_curves);
        let film_channel_density: Vec<[f64; 3]> = self
            .film
            .data
            .channel_density
            .iter()
            .map(|r| {
                [
                    r.first().copied().unwrap_or(0.0),
                    r.get(1).copied().unwrap_or(0.0),
                    r.get(2).copied().unwrap_or(0.0),
                ]
            })
            .collect();
        let film_base_density = crate::bases::film_base_density(&self.film, &self.params);

        // Print sensitivity (10**log_sensitivity, NaN→0).
        let print_sens: Vec<[f64; 3]> = self
            .print
            .log_sensitivity_f64()
            .iter()
            .map(|row| {
                let mut o = [0.0; 3];
                for c in 0..3 {
                    let v = 10f64.powf(row[c]);
                    o[c] = if v.is_nan() { 0.0 } else { v };
                }
                o
            })
            .collect();
        let print_log_exp = self.print.log_exposure_f64();
        // Print density curves: model-evaluated at gamma 1 whenever the
        // profile carries a fitted `density_curves_model` (identity when the
        // morph is inactive, morphed when active — matching the CPU
        // `develop_print_morph` path); stored RAW curves only for model-less
        // profiles. Qlick Lab: at the paper grade of Tone on the print, and
        // with the print's lightness controls as a density table
        // ([`crate::print_tone`]). Computed once on CPU here.
        let print_curves = crate::print_tone::paper_curves(&self.print, &self.params, &print_log_exp);
        let print_tone = crate::print_tone::ToneTable::new(&self.params, &print_curves, &print_log_exp);
        let print_channel_density: Vec<[f64; 3]> = self
            .print
            .data
            .channel_density
            .iter()
            .map(|r| {
                [
                    r.first().copied().unwrap_or(0.0),
                    r.get(1).copied().unwrap_or(0.0),
                    r.get(2).copied().unwrap_or(0.0),
                ]
            })
            .collect();
        let print_base_density = crate::bases::print_base_density(&self.print, &self.params);

        // Scanning: viewing illuminant + normalization + combined XYZ→RGB
        // matrix. For scan_film we scan the developed film directly, so the
        // viewing illuminant and dye-density wavelength count come from the
        // film, not the print (mirrors the CPU scanning stage, which is
        // handed `self.film` as its profile when scan_film).
        let scan_profile = if self.params.io.scan_film {
            &self.film
        } else {
            &self.print
        };
        // The illuminant, normalization and white come from the f64 tables, as
        // in the CPU scan; the GPU rounds them, and the CMFs, to f32 once.
        let viewing_illu =
            select_illuminant_f64(self.params.scanner.viewing_illuminant(scan_profile))
                .into_owned();
        let n_wl = if self.params.io.scan_film {
            film_channel_density.len()
        } else {
            print_channel_density.len()
        }
        .min(viewing_illu.len())
        .min(spektrafilm_math::spectral::N_WAVELENGTHS);
        let (scan_norm, viewing_white) =
            stages::scanning::scan_normalization_and_white(&viewing_illu, n_wl);
        let output = spektrafilm_math::colorspace::RgbColourspace::output(
            &self.params.io.output_color_space,
        );
        let adapt = stages::scanning::output_adaptation(
            viewing_white,
            output,
            self.params.settings.output_adaptation,
        );
        let base_xyz_to_rgb = output.xyz_to_rgb;
        let mut scan_xyz_to_rgb = [[0.0f64; 3]; 3];
        for i in 0..3 {
            for j in 0..3 {
                scan_xyz_to_rgb[i][j] = base_xyz_to_rgb[i][0] * adapt[0][j]
                    + base_xyz_to_rgb[i][1] * adapt[1][j]
                    + base_xyz_to_rgb[i][2] * adapt[2][j];
            }
        }

        let pix_um = stages::filming::pixel_size_um(
            self.params.camera.film_format_mm,
            frame_size.0,
            frame_size.1,
        );

        // print_exposure_factor × print_exposure, with the B&W printing
        // exposure correction folded in (CPU applies it as a further raw
        // multiply; print_spectral applies the whole product as one
        // normalization). 1.0 except on a corrected print scan.
        let print_exposure_scale =
            self.params.enlarger.print_exposure as f64 * color_ref.printing_exposure_correction;
        let print_norm_factor = self.print_exposure_factor * print_exposure_scale;

        // Halation in the resident chain — only built when the halation
        // stage is active. Mirrors `apply_halation_um` channel for channel:
        // the µm sizes are converted to pixels in f64 and clamped like the CPU.
        let halation = if self.params.film_render.halation.active {
            let pix_um = stages::filming::pixel_size_um(
                self.params.camera.film_format_mm,
                frame_size.0,
                frame_size.1,
            ) as f64;
            let h = &self.params.film_render.halation;
            let px = |um: [f64; 3], scale: f64| um.map(|v| (v * scale / pix_um).max(1e-6) as f32);
            Some(spektrafilm_gpu::HalationGpuParams {
                scatter_amount: h.scatter_amount as f32,
                scatter_core_px: px(h.scatter_core_um, h.scatter_spatial_scale),
                scatter_tail_px: px(h.scatter_tail_um, h.scatter_spatial_scale),
                scatter_tail_weight: h.scatter_tail_weight.map(|v| v as f32),
                halation_amount: h.halation_amount as f32,
                halation_a_tot: h.strength().map(|v| (v * h.halation_amount) as f32),
                halation_first_sigma_px: h
                    .first_sigma_um()
                    .map(|v| v * h.halation_spatial_scale / pix_um),
                halation_n_bounces: h.halation_n_bounces,
                halation_bounce_decay: h.halation_bounce_decay as f32,
                halation_renormalize: h.halation_renormalize,
                source: h.source().map(|s| [s.threshold_ev as f32, s.softness_ev as f32, s.gain_ev as f32]),
                mask: h.show_mask,
            })
        } else {
            None
        };

        // DIR couplers in the resident chain. Mirrors CPU
        // `apply_density_correction`: the same `DirCouplersModel` (scaled
        // matrix, Langmuir terms, "density curves before DIR") as the CPU
        // develop. The shaders saturate the donor before the matmul and the
        // receiver after the diffusion, then re-interpolate these curves
        // against `log_raw - correction`.
        // Held in this binding so `&model.density_curves_0` outlives the
        // backend call.
        let dir_inputs = self.params.film_render.dir_couplers.active.then(|| {
            let pix_um = stages::filming::pixel_size_um(
                self.params.camera.film_format_mm,
                frame_size.0,
                frame_size.1,
            );
            let dir = &self.params.film_render.dir_couplers;
            let model = stages::filming::dir_couplers_model(
                dir,
                &film_curves_norm,
                &film_log_exp,
                self.film.is_positive(),
            );
            (model, pix_um, dir)
        });
        let dir_couplers = dir_inputs.as_ref().map(|(model, pix_um, dir)| {
            // GPU shader path is f32 — narrow at the boundary.
            let langmuir =
                |l: &spektrafilm_model::couplers::Langmuir| spektrafilm_gpu::LangmuirGpuParams {
                    k: l.k.map(|v| v as f32),
                    x_ref: l.x_ref.map(|v| v as f32),
                    saturating: l.k.map(f64::is_finite),
                };
            spektrafilm_gpu::DirCouplersGpuParams {
                couplers_matrix_scaled: model.matrix.map(|row| row.map(|v| v as f32)),
                density_max: model.density_max.map(|v| v as f32),
                is_positive: model.positive,
                donor: model.donor.as_ref().map(langmuir),
                receiver: model.receiver.as_ref().map(langmuir),
                diffusion_size_px: (dir.diffusion_size_um / *pix_um as f64) as f32,
                diffusion_tail_px: (dir.diffusion_tail_um / *pix_um as f64) as f32,
                diffusion_tail_weight: dir.diffusion_tail_weight as f32,
                density_curves_0: &model.density_curves_0,
                log_exposure: &film_log_exp,
            }
        });

        // Grain in the resident chain — the same multilayer model, inputs and
        // exact Poisson/binomial algorithms as `apply_grain`; only the random
        // stream differs.
        let grain = crate::grain::grain_active(&self.params).then(|| {
            let mut gp = spektrafilm_model::grain::gpu_params(
                &crate::grain::grain_curves(&self.film),
                &crate::grain::grain_settings(&self.film, &self.params.film_render.grain),
                stages::filming::grain_pixel_size_um(&self.params, frame_size.0, frame_size.1),
                self.film.is_positive(),
                self.params.film_render.grain.monochrome,
            );
            gp.luminance_only = self.params.film_render.grain.luminance_only;
            gp
        });

        // Glare in the resident chain — applied after scan_spectral on the
        // final RGB buffer. Mirrors the CPU lognormal + blur + add. The CPU
        // scanning stage reads `film_render.glare` on the scan_film path and
        // `print_render.glare` on the print path — follow the same choice.
        let glare_params = if self.params.io.scan_film {
            &self.params.film_render.glare
        } else {
            &self.params.print_render.glare
        };
        let glare = if !lab_scanning && glare_params.active && glare_params.percent > 0.0 {
            let g = glare_params;
            // LogNormal parameters (same derivation as `compute_random_glare_amount`).
            let m = g.percent as f64;
            let s = (g.roughness * g.percent) as f64;
            let sigma2 = (1.0 + (s * s) / (m * m)).ln();
            let sigma = sigma2.sqrt();
            let mu = m.ln() - sigma2 / 2.0;
            // glare_rgb_offset = (XYZ→RGB) · illuminant_xyz / 100.
            let mut illu_xyz = [0.0f64; 3];
            for i in 0..n_wl {
                illu_xyz[0] += viewing_illu[i] * spektrafilm_math::spectral::CMF_X_F64[i];
                illu_xyz[1] += viewing_illu[i] * spektrafilm_math::spectral::CMF_Y_F64[i];
                illu_xyz[2] += viewing_illu[i] * spektrafilm_math::spectral::CMF_Z_F64[i];
            }
            for c in 0..3 {
                illu_xyz[c] /= scan_norm;
            }
            let mut offset_rgb = [0.0f32; 3];
            for i in 0..3 {
                let v = scan_xyz_to_rgb[i][0] * illu_xyz[0]
                    + scan_xyz_to_rgb[i][1] * illu_xyz[1]
                    + scan_xyz_to_rgb[i][2] * illu_xyz[2];
                offset_rgb[i] = (v / 100.0) as f32;
            }
            Some(spektrafilm_gpu::GlareGpuParams {
                mu: mu as f32,
                sigma: sigma as f32,
                blur_px: g.blur,
                base_seed: 42,
                rgb_offset: offset_rgb,
            })
        } else {
            None
        };

        // Unsharp mask: scanner.unsharp_mask = [sigma, amount].
        let [usm_sigma, usm_amount] = self.params.scanner.unsharp_mask;
        let unsharp = if usm_sigma > 0.0 && usm_amount > 0.0 {
            Some(spektrafilm_gpu::UnsharpGpuParams {
                sigma_px: usm_sigma,
                amount: usm_amount,
            })
        } else {
            None
        };

        let camera_lens_blur_px = if self.params.camera.lens_blur_um > 0.0 {
            Some(self.params.camera.lens_blur_um / pix_um)
        } else {
            None
        };

        let scanner_lens_blur_px = if self.params.scanner.lens_blur > 0.0 {
            Some(self.params.scanner.lens_blur)
        } else {
            None
        };

        let hboost = &self.params.film_render.halation;
        let highlight_boost = if hboost.boost_ev != 0.0 {
            Some(spektrafilm_gpu::HighlightBoostGpuParams {
                boost_ev: hboost.boost_ev as f32,
                boost_range: hboost.boost_range as f32,
                protect_ev: hboost.protect_ev as f32,
            })
        } else {
            None
        };

        // Camera diffusion filter plan (downsampled sum-of-Gaussians) for the
        // resident chain. `None` when the filter is a no-op.
        let diffusion = if self.params.camera.diffusion_filter.active {
            spektrafilm_model::diffusion::diffusion_gpu_plan(
                &self.params.camera.diffusion_filter.to_model(),
                pix_um as f64,
                image.width,
                image.height,
            )
        } else {
            None
        };

        let enlarger_diffusion =
            if !self.params.io.scan_film && self.params.enlarger.diffusion_filter.active {
                spektrafilm_model::diffusion::diffusion_gpu_plan(
                    &self.params.enlarger.diffusion_filter.to_model(),
                    pix_um as f64,
                    image.width,
                    image.height,
                )
            } else {
                None
            };

        // Qlick Lab: the dodges and burns over the frame, this image's part of it.
        let local_map = crate::dodge_burn::ExposureMap::build_guided(&self.params.dodge_burn, frame_size.0, frame_size.1, edge_guide.as_deref());
        let print_local = local_map.as_ref().map(|map| spektrafilm_gpu::PrintLocalGpu {
            gain: &map.gain,
            contrast: &map.contrast,
            map_width: map.width,
            map_height: map.height,
            frame_width: frame_size.0,
            frame_height: frame_size.1,
            left: window.map_or(0, |w| w.x),
            top: window.map_or(0, |w| w.y),
        });
        let params = spektrafilm_gpu::FilmChainParams {
            image,
            image_key,
            film_cache,
            front,
            film_log_exposure: &film_log_exp,
            film_density_curves_normalized: &film_curves_norm,
            film_channel_density: &film_channel_density,
            film_base_density: &film_base_density,
            print_illuminant: &self.print_illuminant,
            print_sensitivity: &print_sens,
            print_normalization_factor: print_norm_factor,
            print_log_exposure: &print_log_exp,
            print_density_curves: &print_curves,
            print_channel_density: &print_channel_density,
            print_base_density: &print_base_density,
            preflash: self.preflash_raw,
            viewing_illuminant: &viewing_illu,
            scan_normalization: scan_norm,
            scan_xyz_to_rgb: &scan_xyz_to_rgb,
            bw_xyz_remap: color_ref.xyz_remap(),
            scan_film: self.params.io.scan_film,
            lab_scan: owned_lab_scan.as_ref().map(|l| l.as_gpu()),
            halation,
            dir_couplers,
            grain,
            glare,
            gamut: self.output_gamut.gpu_params(),
            unsharp,
            camera_lens_blur_px,
            scanner_lens_blur_px,
            highlight_boost,
            diffusion,
            enlarger_diffusion,
            print_exposure_scale,
            print_tone: print_tone
                .as_ref()
                .map(|t| spektrafilm_gpu::PrintToneGpu { start: t.start, end: t.end, offsets: &t.offsets }),
            print_local,
            // The GPU post-scan passes only know the sRGB curve; other
            // curves are encoded on the CPU (`gpu_encodes_output`).
            output_cctf_encoding: self.params.io.output_cctf_encoding && self.gpu_encodes_output(),
            output_encode_matrix: spektrafilm_math::colorspace::RgbColourspace::output(
                &self.params.io.output_color_space,
            )
            .rgb_to_rgb_self,
            window: window.map(|w| spektrafilm_gpu::ChainWindow { x: w.x, y: w.y, frame_width: frame_size.0 }),
        };
        backend.film_chain_capacity(&params)?;
        Ok(run(&params))
    }

    /// After the GPU fast path returns linear RGB, apply the encoding the CPU
    /// scan ends with (Python's near-identity `RGB_to_RGB`, then the output
    /// space's curve), unclipped like it.
    fn apply_post_scan(&self, mut rgb: ImageBuf) -> ImageBuf {
        if self.params.io.output_cctf_encoding {
            stages::scanning::encode_output(&mut rgb, &self.params.io.output_color_space);
        }
        rgb
    }

    /// Whether a GPU chain that applies the post-scan pass also encodes the
    /// output: its shaders implement only the sRGB curve.
    fn gpu_encodes_output(&self) -> bool {
        spektrafilm_math::colorspace::RgbColourspace::output(&self.params.io.output_color_space)
            .cctf
            .is_srgb()
    }

    /// The resident chain's output, finished: encoded on the CPU when the
    /// backend left the post-scan pass to us or couldn't encode this curve.
    fn finish_resident(&self, rgb: ImageBuf, backend: &dyn ComputeBackend) -> ImageBuf {
        if !backend.resident_chain_applies_post_scan()
            || (self.params.io.output_cctf_encoding && !self.gpu_encodes_output())
        {
            self.apply_post_scan(rgb)
        } else {
            rgb
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use spektrafilm_math::precision::srgb_encode;

    /// Clipping the encoded scan gives what clipping before encoding gave,
    /// bit for bit, so integer exports don't change with the unclipped scan.
    #[test]
    fn display_clip_of_encoded_matches_clipping_before_encoding() {
        let values = [-0.3, -1e-7, 0.0, 1e-4, 0.0031308, 0.5, 0.99999, 1.0, 1.0000001, 1.5, 40.0];
        let data = values.iter().flat_map(|&v| [from_f64(v); 3]).collect();
        let image = ImageBuf::from_data(values.len() as u32, 1, data);
        let before: Vec<Scalar> = image
            .data
            .iter()
            .map(|&v| srgb_encode(v.clamp(from_f64(0.0), from_f64(1.0))))
            .collect();
        let mut encoded = image.clone();
        encoded.data.iter_mut().for_each(|v| *v = srgb_encode(*v));
        clip_to_display(&mut encoded, true);
        assert_eq!(encoded.data, before);
        let mut linear = image.clone();
        clip_to_display(&mut linear, false);
        assert!(linear.data.iter().zip(&image.data).all(|(c, v)| *c == v.clamp(from_f64(0.0), from_f64(1.0))));
    }
}
