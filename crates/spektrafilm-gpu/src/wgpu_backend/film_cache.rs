//! The film side of the last renders kept on the GPU, and the signature of everything it depends on.

use super::*;

/// One kept film side: the film density after grain of the last chain
/// with this slot, and the exact inputs it was made from.
pub(super) struct FilmCacheEntry {
    pub(super) slot: u32,
    pub(super) signature: Vec<u8>,
    pub(super) buffer: wgpu::Buffer,
}

/// The most the kept film sides (ticket 41) may take, in bytes: an eighth of
/// what Metal recommends this process keeps on the GPU at most (on Apple
/// silicon, memory it shares with the system: about 2/3 of RAM on a 16 GB
/// Mac, so ~1.3 GB, and ~0.7 GB on an 8 GB one, which then keeps no 60 MP
/// frame). None elsewhere for now. `SPEKTRAFILM_FILM_CACHE=0` (or `off`)
/// turns the cache off; a number sets the budget in MiB, on any platform.
pub(super) fn film_cache_budget(device: &wgpu::Device) -> u64 {
    if let Ok(value) = std::env::var("SPEKTRAFILM_FILM_CACHE") {
        return value.trim().parse::<u64>().map_or(0, |mib| mib << 20);
    }
    #[cfg(target_os = "macos")]
    return metal_threadgroups::raw_device(device).map_or(0, |raw| raw.recommended_max_working_set_size() / 8);
    #[cfg(not(target_os = "macos"))]
    {
        let _ = device;
        0
    }
}

/// Every input of the resident chain's stages up to grain, the film side,
/// as exact bytes: equal bytes, equal film density. Destructured in full,
/// so a new field must be sorted into the film side or after it. Floats by
/// their bits (so -0.0 and 0.0 differ, which only costs a miss).
pub(super) fn film_side_signature(p: &crate::FilmChainParams<'_>, image_name: &[u8], diffusion_grid_budget: u64) -> Vec<u8> {
    let crate::FilmChainParams {
        image,
        // How the input is uploaded, not what it is.
        image_key: _,
        film_cache: _,
        front,
        film_log_exposure,
        film_density_curves_normalized,
        halation,
        dir_couplers,
        grain,
        camera_lens_blur_px,
        highlight_boost,
        diffusion,
        // Print, scan and after: read only after the film side.
        film_channel_density: _,
        film_base_density: _,
        print_illuminant: _,
        print_sensitivity: _,
        print_normalization_factor: _,
        print_log_exposure: _,
        print_density_curves: _,
        print_channel_density: _,
        print_base_density: _,
        preflash: _,
        viewing_illuminant: _,
        scan_normalization: _,
        scan_xyz_to_rgb: _,
        bw_xyz_remap: _,
        scan_film: _,
        lab_scan: _,
        glare: _,
        gamut: _,
        unsharp: _,
        scanner_lens_blur_px: _,
        enlarger_diffusion: _,
        print_exposure_scale: _,
        print_tone: _,
        print_local: _,
        output_cctf_encoding: _,
        output_encode_matrix: _,
        window,
    } = p;
    let mut s = Signature::default();
    s.bytes(b"film side 1");
    s.bytes(image_name);
    // The grain's draws follow the image's place in its frame.
    s.bool(window.is_some());
    if let Some(crate::ChainWindow { x, y, frame_width }) = window {
        s.u64(*x as u64);
        s.u64(*y as u64);
        s.u64(*frame_width as u64);
    }
    s.u64(image.width as u64);
    s.u64(image.height as u64);
    s.u64(image.data.len() as u64);
    match front {
        crate::FrontPass::Hanatos2025 { tc_lut, rgb_to_adapted_xyz, guard } => {
            let spektrafilm_math::spectral::TcLut { size, channels, data } = tc_lut;
            s.u64(*size as u64);
            s.u64(*channels as u64);
            s.f64s(data);
            s.f64s(rgb_to_adapted_xyz.as_flattened());
            s.bool(*guard);
        }
    }
    s.f64s(film_log_exposure);
    s.f64s(film_density_curves_normalized.as_flattened());
    s.bool(highlight_boost.is_some());
    if let Some(crate::HighlightBoostGpuParams { boost_ev, boost_range, protect_ev }) = highlight_boost {
        s.f32s(&[*boost_ev, *boost_range, *protect_ev]);
    }
    s.bool(diffusion.is_some());
    if let Some(crate::DiffusionGpuPlan { d, small_w, small_h, p_s, sigmas, coeffs, psf }) = diffusion {
        s.u64(*d as u64);
        s.u64(*small_w as u64);
        s.u64(*small_h as u64);
        s.f32s(&[*p_s]);
        s.f32s(sigmas);
        s.f32s(coeffs.as_flattened());
        let crate::DiffusionPsf { radius, components } = psf;
        s.u64(*radius as u64);
        for channel in components {
            s.u64(channel.len() as u64);
            for &(lambda, amplitude) in channel {
                s.f64s(&[lambda, amplitude]);
            }
        }
        // Past it the glow is made from a reduced copy (`build_diffusion_state`).
        s.u64(diffusion_grid_budget);
    }
    s.bool(camera_lens_blur_px.is_some());
    if let Some(sigma) = camera_lens_blur_px {
        s.f32s(&[*sigma]);
    }
    s.bool(halation.is_some());
    if let Some(crate::HalationGpuParams {
        scatter_amount,
        scatter_core_px,
        scatter_tail_px,
        scatter_tail_weight,
        halation_amount,
        halation_a_tot,
        halation_first_sigma_px,
        halation_n_bounces,
        halation_bounce_decay,
        halation_renormalize,
        source,
        mask,
    }) = halation
    {
        s.f32s(&[*scatter_amount, *halation_amount, *halation_bounce_decay]);
        s.f32s(scatter_core_px);
        s.f32s(scatter_tail_px);
        s.f32s(scatter_tail_weight);
        s.f32s(halation_a_tot);
        s.f64s(halation_first_sigma_px);
        s.u64(*halation_n_bounces as u64);
        s.bool(*halation_renormalize);
        s.bool(source.is_some());
        if let Some(source) = source {
            s.f32s(source);
        }
        s.bool(*mask);
    }
    s.bool(dir_couplers.is_some());
    if let Some(crate::DirCouplersGpuParams {
        couplers_matrix_scaled,
        density_max,
        is_positive,
        donor,
        receiver,
        diffusion_size_px,
        diffusion_tail_px,
        diffusion_tail_weight,
        density_curves_0,
        log_exposure,
    }) = dir_couplers
    {
        s.f32s(couplers_matrix_scaled.as_flattened());
        s.f32s(density_max);
        s.bool(*is_positive);
        for langmuir in [donor, receiver] {
            s.bool(langmuir.is_some());
            if let Some(crate::LangmuirGpuParams { k, x_ref, saturating }) = langmuir {
                s.f32s(k);
                s.f32s(x_ref);
                saturating.iter().for_each(|&b| s.bool(b));
            }
        }
        s.f32s(&[*diffusion_size_px, *diffusion_tail_px, *diffusion_tail_weight]);
        s.f64s(density_curves_0.as_flattened());
        s.f64s(log_exposure);
    }
    s.bool(grain.is_some());
    if let Some(crate::GrainGpuParams {
        interp_x,
        positive,
        interp_inv_dx,
        curves_layers,
        density_min_layers,
        density_max_layers,
        n_particles_per_pixel,
        dye_cloud_sigma_px,
        grain_uniformity,
        density_min,
        micro_structure,
        blur_px,
        mult_usm,
        base_seed,
        monochrome,
        luminance_only,
    }) = grain
    {
        for rows in [interp_x, interp_inv_dx, curves_layers, density_min_layers, density_max_layers, n_particles_per_pixel, dye_cloud_sigma_px] {
            s.f32s(rows.as_flattened());
        }
        s.bool(*positive);
        s.f32s(grain_uniformity);
        s.f32s(density_min);
        for pair in [micro_structure, mult_usm] {
            s.bool(pair.is_some());
            if let Some(pair) = pair {
                s.f32s(pair);
            }
        }
        s.f32s(&[*blur_px]);
        s.u64(*base_seed as u64);
        s.bool(*monochrome);
        s.bool(*luminance_only);
    }
    s.0
}

/// Exact bytes of a film side's inputs; slices carry their lengths.
#[derive(Default)]
struct Signature(Vec<u8>);

impl Signature {
    pub(super) fn bytes(&mut self, v: &[u8]) {
        self.u64(v.len() as u64);
        self.0.extend_from_slice(v);
    }
    pub(super) fn u64(&mut self, v: u64) {
        self.0.extend_from_slice(&v.to_le_bytes());
    }
    pub(super) fn bool(&mut self, v: bool) {
        self.0.push(v as u8);
    }
    fn f32s(&mut self, v: &[f32]) {
        self.u64(v.len() as u64);
        v.iter().for_each(|x| self.0.extend_from_slice(&x.to_bits().to_le_bytes()));
    }
    fn f64s(&mut self, v: &[f64]) {
        self.u64(v.len() as u64);
        v.iter().for_each(|x| self.0.extend_from_slice(&x.to_bits().to_le_bytes()));
    }
}

impl WgpuBackend {
    /// The kept film side for `p`, if its inputs are the ones it was made
    /// from; otherwise where to keep `p`'s, when it fits the budget. The
    /// slot's old film side is let go either way (its buffer reused when it
    /// is the same size), so a failed chain leaves nothing stale behind.
    pub(super) fn film_cache_lookup(&self, p: &crate::FilmChainParams<'_>, bytes: u64) -> (Option<wgpu::Buffer>, Option<FilmCacheEntry>) {
        let Some(request) = p.film_cache.as_ref().filter(|_| self.film_cache_budget > 0) else {
            return (None, None);
        };
        let grid_budget = self.diffusion_grid_budget.load(std::sync::atomic::Ordering::Relaxed);
        let signature = film_side_signature(p, &request.image, grid_budget);
        let mut kept = self.film_cache.lock().unwrap();
        let old = kept.iter().position(|e| e.slot == request.slot).map(|i| kept.remove(i));
        if let Some(entry) = old.as_ref()
            && entry.signature == signature
            && entry.buffer.size() == bytes
        {
            let buffer = entry.buffer.clone();
            kept.extend(old);
            self.film_cache_hits.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
            tracing::debug!(slot = request.slot, "film cache hit");
            return (Some(buffer), None);
        }
        let others: u64 = kept.iter().map(|e| e.buffer.size()).sum();
        if bytes + others > self.film_cache_budget {
            if let Some(old) = old {
                release(&old.buffer);
            }
            tracing::debug!(slot = request.slot, bytes, "film cache: over budget, not kept");
            return (None, None);
        }
        let buffer = match old {
            Some(old) if old.buffer.size() == bytes => old.buffer,
            old => {
                if let Some(old) = old {
                    release(&old.buffer);
                }
                // Only ever a copy destination, so wgpu doesn't clear it.
                self.device.create_buffer(&wgpu::BufferDescriptor {
                    label: Some("film_cache"),
                    size: bytes,
                    usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST,
                    mapped_at_creation: false,
                })
            }
        };
        tracing::debug!(slot = request.slot, "film cache miss");
        (None, Some(FilmCacheEntry { slot: request.slot, signature, buffer }))
    }

    /// How many chains reused a kept film side (ticket 41).
    pub fn film_cache_hits(&self) -> u64 {
        self.film_cache_hits.load(std::sync::atomic::Ordering::Relaxed)
    }

    /// The bytes the kept film sides hold now, against `film_cache_budget`.
    pub fn film_cache_bytes(&self) -> u64 {
        self.film_cache.lock().unwrap().iter().map(|e| e.buffer.size()).sum()
    }
}
