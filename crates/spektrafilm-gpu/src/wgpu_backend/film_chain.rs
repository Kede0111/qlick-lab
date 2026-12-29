//! The whole film chain encoded as one submission, and its readback.

use super::*;

/// A submitted resident film chain whose output is being mapped.
pub struct FilmChainReadback {
    pub(super) device: wgpu::Device,
    pub(super) buffer: wgpu::Buffer,
    pub(super) output: crate::ChainOutput,
    mapped: std::sync::mpsc::Receiver<Result<(), wgpu::BufferAsyncError>>,
    /// The render's full-image buffers, back to the pool once read.
    pub(super) pool: ImagePool,
    images: ImageSet,
    pub(super) width: u32,
    pub(super) height: u32,
    pub(super) t_start: web_time::Instant,
    cpu_setup_ms: f32,
}

impl FilmChainReadback {
    /// The chain's output. Waits for the GPU natively; a browser maps buffers
    /// only between tasks, so there call it after `on_mapped` has run.
    pub fn finish(self) -> crate::ChainResult {
        let (width, height, buffer) = (self.width, self.height, &self.buffer);
        self.device.poll(wgpu::Maintain::Wait);
        self.mapped.recv().unwrap().unwrap();
        let gpu_wait_ms = self.t_start.elapsed().as_secs_f32() * 1000.0 - self.cpu_setup_ms;
        let data = buffer.slice(..).get_mapped_range();
        let out = match self.output {
            crate::ChainOutput::Scan => {
                let out_f32: Vec<f32> = bytemuck::cast_slice(&data).to_vec();
                crate::ChainResult::Scan(ImageBuf::from_data(width, height, f32_to_scalars(out_f32)))
            }
            crate::ChainOutput::Rgba8 { .. } => crate::ChainResult::Rgba8 { width, height, rgba: data.to_vec() },
        };
        drop(data);
        buffer.unmap();
        self.pool.put(self.images);
        tracing::debug!(
            cpu_setup_ms = format!("{:.1}", self.cpu_setup_ms),
            gpu_wait_ms = format!("{gpu_wait_ms:.1}"),
            readback_ms = format!(
                "{:.1}",
                self.t_start.elapsed().as_secs_f32() * 1000.0 - self.cpu_setup_ms - gpu_wait_ms
            ),
            "film chain timings"
        );
        out
    }
}

impl crate::PendingFilmChain for FilmChainReadback {
    fn finish(self: Box<Self>) -> crate::ChainResult {
        FilmChainReadback::finish(*self)
    }
}

/// Per-stage GPU timing for the resident chain, enabled with
/// `SPEKTRAFILM_GPU_PROFILE=1`: each `mark` submits the work encoded since
/// the previous mark and waits for it, so the stage's wall time is mostly GPU
/// time (plus ~0.1 ms of submit overhead). Changes nothing when disabled.
struct GpuStageProfiler<'a> {
    pub(super) device: &'a wgpu::Device,
    pub(super) queue: &'a wgpu::Queue,
    enabled: bool,
    pub(super) last: web_time::Instant,
    pub(super) rows: Vec<(&'static str, f64)>,
}

impl<'a> GpuStageProfiler<'a> {
    pub(super) fn new(device: &'a wgpu::Device, queue: &'a wgpu::Queue) -> Self {
        let enabled = std::env::var_os("SPEKTRAFILM_GPU_PROFILE").is_some();
        Self { device, queue, enabled, last: web_time::Instant::now(), rows: Vec::new() }
    }

    fn mark(&mut self, name: &'static str, encoder: &mut wgpu::CommandEncoder) {
        if !self.enabled {
            return;
        }
        let done = std::mem::replace(encoder, self.device.create_command_encoder(&Default::default()));
        self.queue.submit(Some(done.finish()));
        self.device.poll(wgpu::Maintain::Wait);
        let now = web_time::Instant::now();
        self.rows.push((name, (now - self.last).as_secs_f64() * 1e3));
        self.last = now;
    }

    fn report(&self) {
        if !self.enabled {
            return;
        }
        let total: f64 = self.rows.iter().skip(1).map(|r| r.1).sum();
        for (name, ms) in &self.rows {
            eprintln!("gpu stage {name:<20} {ms:8.1} ms");
        }
        eprintln!("gpu stages total (without upload) {total:.1} ms");
    }
}

impl WgpuBackend {
    /// GPU-resident pipeline: runs the front pass (tc LUT lookup),
    /// highlight boost, camera diffusion/lens blur,
    /// halation, density curves, DIR, grain, print spectral, enlarger
    /// diffusion, scan spectral, glare, gamut compression, scanner lens blur,
    /// and unsharp as a single command buffer with ping-pong image storage.
    /// Only one upload at the start and one readback at the end.
    pub fn run_film_chain(&self, p: &crate::FilmChainParams<'_>) -> ImageBuf {
        match self.start_film_chain(p, crate::ChainOutput::Scan, Box::new(|| {})).finish() {
            crate::ChainResult::Scan(image) => image,
            _ => unreachable!("a scan was asked for"),
        }
    }

    /// [`Self::run_film_chain`] up to the readback, made into `output`:
    /// submits the chain and starts mapping its output, calling `on_mapped`
    /// once [`FilmChainReadback::finish`] can read it without waiting.
    pub fn start_film_chain(
        &self,
        p: &crate::FilmChainParams<'_>,
        output: crate::ChainOutput,
        on_mapped: Box<dyn FnOnce() + Send>,
    ) -> FilmChainReadback {
        let t_start = web_time::Instant::now();
        // Pull all references into locals so the existing body below
        // doesn't need a rewrite — only the param sources change.
        let image = p.image;
        let film_log_exposure = p.film_log_exposure;
        let film_density_curves_normalized = p.film_density_curves_normalized;
        let film_channel_density = p.film_channel_density;
        let film_base_density = p.film_base_density;
        let print_illuminant = p.print_illuminant;
        let print_sensitivity = p.print_sensitivity;
        let print_normalization_factor = p.print_normalization_factor;
        let print_log_exposure = p.print_log_exposure;
        let print_density_curves = p.print_density_curves;
        let preflash = p.preflash;
        let print_channel_density = p.print_channel_density;
        let print_base_density = p.print_base_density;
        let viewing_illuminant = p.viewing_illuminant;
        let scan_normalization = p.scan_normalization;
        let scan_xyz_to_rgb = p.scan_xyz_to_rgb;

        let n_pixels = image.pixel_count() as u32;
        let img_bytes = n_pixels as usize * 3 * 4;

        // The film side kept from an earlier chain with the same inputs
        // (`kept_film`): the stages up to grain are skipped and print spectral
        // (or the film scan) reads it instead of buf_a. Otherwise `film_store`
        // is where this chain's film side is kept, copied from buf_a.
        let (kept_film, film_store) = self.film_cache_lookup(p, img_bytes as u64);
        let film_side = kept_film.is_none();

        // Effects share up to two full-image scratch buffers. Plan these
        // before taking the pool: a render already too large to retain must
        // evict old sizes BEFORE allocating its buffers, not after its peak.
        let scratch_count = if (film_side
            && (p.dir_couplers.is_some() || p.halation.is_some() || p.grain.is_some()))
            || p.unsharp.is_some()
        {
            2
        } else if p.glare.is_some()
            || (film_side && p.diffusion.is_some())
            || (!p.scan_film && p.enlarger_diffusion.is_some())
        {
            1
        } else {
            0
        };
        // Ping-pong image buffers (each holds H*W*3 f32 values), the last
        // render's in browsers (see `ImagePool`).
        let minimum_bytes = img_bytes as u64 * (2 + scratch_count as u64);
        let mut images = self.image_pool.take((image.width, image.height), minimum_bytes);
        let mut make_img_buf = |label: &str| {
            images.buffer(
                &self.device,
                label,
                img_bytes as u64,
                wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::COPY_SRC,
            )
        };
        let mappable = self
            .device
            .features()
            .contains(wgpu::Features::MAPPABLE_PRIMARY_BUFFERS);

        // buf_a is the input/ping-pong buffer. The dominant per-frame cost was
        // the input upload: `queue.write_buffer` stages CPU→GPU through a slow
        // (~0.5 GB/s) blit on this unified-memory GPU. With
        // MAPPABLE_PRIMARY_BUFFERS we create buf_a already mapped (MAP_WRITE)
        // and memcpy the input straight into its (shared) memory — no staging.
        let input_f32 = || scalars_to_f32(&image.data);
        // A keyed input stays uploaded for the next chain with its key, and
        // is copied to buf_a on the GPU first thing (see `input_copy`).
        let mut resident_input = None;
        let buf_a = if !film_side {
            // A kept film side needs no input.
            make_img_buf("img_a")
        } else if mappable {
            let buf = self.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("img_a"),
                size: img_bytes as u64,
                usage: wgpu::BufferUsages::STORAGE
                    | wgpu::BufferUsages::COPY_DST
                    | wgpu::BufferUsages::COPY_SRC
                    | wgpu::BufferUsages::MAP_WRITE,
                mapped_at_creation: true,
            });
            buf.slice(..)
                .get_mapped_range_mut()
                .copy_from_slice(bytemuck::cast_slice(&input_f32()));
            buf.unmap();
            buf
        } else if let Some(key) = p.image_key {
            resident_input = Some(self.resident_input(key, img_bytes as u64, || input_f32()));
            make_img_buf("img_a")
        } else {
            let buf = make_img_buf("img_a");
            self.queue
                .write_buffer(&buf, 0, bytemuck::cast_slice(&input_f32()));
            buf
        };

        // buf_b holds the final RGB. With MAPPABLE_PRIMARY_BUFFERS we add
        // MAP_READ so it can be mapped directly for a zero-copy readback,
        // skipping the slow Private→Shared blit on unified memory.
        let buf_b = if mappable {
            self.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("img_b"),
                size: img_bytes as u64,
                usage: wgpu::BufferUsages::STORAGE
                    | wgpu::BufferUsages::COPY_DST
                    | wgpu::BufferUsages::COPY_SRC
                    | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            })
        } else {
            make_img_buf("img_b")
        };

        // Static (LUT) buffers — uploaded once.
        let mk_storage = |label: &str, bytes: &[u8]| {
            self
                .create_buffer_init(&wgpu::util::BufferInitDescriptor {
                    label: Some(label),
                    contents: bytes,
                    usage: wgpu::BufferUsages::STORAGE,
                })
        };
        let mk_uniform = |label: &str, bytes: &[u8]| {
            self
                .create_buffer_init(&wgpu::util::BufferInitDescriptor {
                    label: Some(label),
                    contents: bytes,
                    usage: wgpu::BufferUsages::UNIFORM,
                })
        };

        // ── Pre-compute every static GPU-side buffer ─────────────────────
        // Filming density curves — already normalized by caller.
        let film_log_exp_f32: Vec<f32> = film_log_exposure.iter().map(|&v| v as f32).collect();
        let film_curves_f32: Vec<f32> = film_density_curves_normalized
            .iter()
            .flat_map(|r| r.iter().map(|&v| if v.is_nan() { 0.0 } else { v as f32 }))
            .collect();
        let film_log_exp_buf = mk_storage("film_log_exp", bytemuck::cast_slice(&film_log_exp_f32));
        let film_curves_buf = mk_storage("film_curves", bytemuck::cast_slice(&film_curves_f32));

        // Film spectral data (for printing pass).
        let (film_cd_f32, mut film_bd_f32) = sanitize_spectral_inputs(
            film_channel_density,
            film_base_density,
            film_channel_density.len(),
        );
        film_bd_f32.resize(film_channel_density.len(), 0.0);
        let film_cd_buf = mk_storage("film_cd", bytemuck::cast_slice(&film_cd_f32));
        let film_bd_buf = mk_storage("film_bd", bytemuck::cast_slice(&film_bd_f32));

        let print_illu_f32: Vec<f32> = print_illuminant.iter().map(|&v| v as f32).collect();
        let print_sens_f32: Vec<f32> = print_sensitivity
            .iter()
            .flat_map(|r| r.iter().map(|&v| if v.is_nan() { 0.0 } else { v as f32 }))
            .collect();
        let print_illu_buf = mk_storage("print_illu", bytemuck::cast_slice(&print_illu_f32));
        let print_sens_buf = mk_storage("print_sens", bytemuck::cast_slice(&print_sens_f32));

        // Print density curves (RAW, no normalization for print path).
        let print_log_exp_f32: Vec<f32> = print_log_exposure.iter().map(|&v| v as f32).collect();
        let print_curves_f32: Vec<f32> = print_density_curves
            .iter()
            .flat_map(|r| r.iter().map(|&v| if v.is_nan() { 0.0 } else { v as f32 }))
            .collect();
        let print_log_exp_buf =
            mk_storage("print_log_exp", bytemuck::cast_slice(&print_log_exp_f32));
        let print_curves_buf = mk_storage("print_curves", bytemuck::cast_slice(&print_curves_f32));

        // Spectral dye-density data for the scanning pass. For scan_film we
        // scan the developed film directly, so feed the film's spectral
        // densities; otherwise the print's. (print_spectral uses
        // sensitivity, not these — this buffer feeds only scan_spectral.)
        let (scan_cd_src, scan_bd_src): (&[[f64; 3]], &[f64]) = if p.scan_film {
            (film_channel_density, film_base_density)
        } else {
            (print_channel_density, print_base_density)
        };
        let (scan_cd_f32, mut scan_bd_f32) =
            sanitize_spectral_inputs(scan_cd_src, scan_bd_src, scan_cd_src.len());
        scan_bd_f32.resize(scan_cd_src.len(), 0.0);
        let scan_cd_buf = mk_storage("scan_cd", bytemuck::cast_slice(&scan_cd_f32));
        let scan_bd_buf = mk_storage("scan_bd", bytemuck::cast_slice(&scan_bd_f32));

        let view_illu_f32: Vec<f32> = viewing_illuminant.iter().map(|&v| v as f32).collect();
        let view_illu_buf = mk_storage("view_illu", bytemuck::cast_slice(&view_illu_f32));
        let cmf_x_buf = mk_storage(
            "cmf_x",
            bytemuck::cast_slice(&spektrafilm_math::spectral::CMF_X_F32),
        );
        let cmf_y_buf = mk_storage(
            "cmf_y",
            bytemuck::cast_slice(&spektrafilm_math::spectral::CMF_Y_F32),
        );
        let cmf_z_buf = mk_storage(
            "cmf_z",
            bytemuck::cast_slice(&spektrafilm_math::spectral::CMF_Z_F32),
        );

        // ── Param structs ────────────────────────────────────────────────
        // Front pass (tc LUT lookup).
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct FrontParams {
            width: u32,
            height: u32,
            lut_size: u32,
            _pad: u32,
            col0: [f32; 4],
            col1: [f32; 4],
            col2: [f32; 4],
        }
        let (m, front_lut_size, guard) = match &p.front {
            crate::FrontPass::Hanatos2025 {
                tc_lut,
                rgb_to_adapted_xyz,
                guard,
            } => (rgb_to_adapted_xyz, tc_lut.size as u32, *guard),
        };
        let front_params = FrontParams {
            width: image.width,
            height: image.height,
            lut_size: front_lut_size,
            _pad: 0,
            col0: [m[0][0] as f32, m[1][0] as f32, m[2][0] as f32, 0.0],
            col1: [m[0][1] as f32, m[1][1] as f32, m[2][1] as f32, 0.0],
            col2: [m[0][2] as f32, m[1][2] as f32, m[2][2] as f32, 0.0],
        };
        let front_params_buf = mk_uniform("front_params", bytemuck::bytes_of(&front_params));
        // The spectral boundary guard rewrites input outside the xy triangle
        // in place on buf_a before the front pass, which stays upstream's
        // arithmetic.
        let guard_params_buf = guard.then(|| {
            mk_uniform("guard_params", bytemuck::bytes_of(&SpectralGuardParams::new(n_pixels, m)))
        });

        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct DensityParams {
            width: u32,
            height: u32,
            k: u32,
            uniform_grid: u32,
            gamma_inv: [f32; 3],
            _pad: f32,
        }
        let film_density_params = DensityParams {
            width: image.width,
            height: image.height,
            k: film_log_exposure.len() as u32,
            uniform_grid: if is_uniform(film_log_exposure) { 1 } else { 0 },
            // Unit gamma: Film Curves is baked into the curves.
            gamma_inv: [1.0; 3],
            _pad: 0.0,
        };
        let film_density_params_buf =
            mk_uniform("film_dens_params", bytemuck::bytes_of(&film_density_params));

        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct PrintParams {
            width: u32,
            height: u32,
            n_wavelengths: u32,
            normalization_factor: f32,
            preflash: [f32; 3],
            _pad: f32,
        }
        let has_enlarger_diffusion = p.enlarger_diffusion.is_some();
        let print_exposure_scale = p.print_exposure_scale as f32;
        // CPU order: (raw × factor + preflash) × print_exposure × bw. Without
        // enlarger diffusion the exposure scale is folded into the shader's
        // normalization, so the preflash must carry it too.
        let (print_norm_for_shader, preflash_scale) =
            if has_enlarger_diffusion && print_exposure_scale != 0.0 {
                ((print_normalization_factor / p.print_exposure_scale) as f32, 1.0)
            } else {
                (print_normalization_factor as f32, p.print_exposure_scale)
            };
        let print_params = PrintParams {
            width: image.width,
            height: image.height,
            n_wavelengths: film_channel_density.len() as u32,
            normalization_factor: print_norm_for_shader,
            preflash: preflash.map(|v| (v * preflash_scale) as f32),
            _pad: 0.0,
        };
        let print_params_buf = mk_uniform("print_params", bytemuck::bytes_of(&print_params));

        let print_density_params = DensityParams {
            width: image.width,
            height: image.height,
            k: print_log_exposure.len() as u32,
            uniform_grid: if is_uniform(print_log_exposure) { 1 } else { 0 },
            gamma_inv: [1.0; 3],
            _pad: 0.0,
        };
        let print_density_params_buf = mk_uniform(
            "print_dens_params",
            bytemuck::bytes_of(&print_density_params),
        );

        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct ScanParams {
            width: u32,
            height: u32,
            n_wavelengths: u32,
            normalization: f32,
            col0: [f32; 4],
            col1: [f32; 4],
            col2: [f32; 4],
            bw: [f32; 4],
        }
        let s = scan_xyz_to_rgb;
        // B&W/slide luminance remap (m, q); z=1 enables it in the shader.
        // w=1 skips the shader's [0,1] clamp: glare, gamut compression and
        // the scanner unsharp mask see the unclamped scan RGB, as on the CPU
        // and upstream, and the output stays unclamped like theirs.
        let bw = match p.bw_xyz_remap {
            Some((m, q)) => [m as f32, q as f32, 1.0, 1.0],
            None => [1.0, 0.0, 0.0, 1.0],
        };
        let scan_params = ScanParams {
            width: image.width,
            height: image.height,
            n_wavelengths: scan_cd_src.len() as u32,
            normalization: scan_normalization as f32,
            col0: [s[0][0] as f32, s[1][0] as f32, s[2][0] as f32, 0.0],
            col1: [s[0][1] as f32, s[1][1] as f32, s[2][1] as f32, 0.0],
            col2: [s[0][2] as f32, s[1][2] as f32, s[2][2] as f32, 0.0],
            bw,
        };
        let scan_params_buf = mk_uniform("scan_params", bytemuck::bytes_of(&scan_params));

        // ── Pre-compile pipelines (cached after first call) ──────────────
        // Each shader's bindings layout is fixed and known here.
        let density_pipe = self.cached_pipeline(
            include_str!("../../../spektrafilm-shaders/wgsl/density_curve_interp.wgsl"),
            &[
                wgpu::BufferBindingType::Uniform,
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: false },
            ],
        );
        let print_pipe = self.cached_pipeline(
            include_str!("../../../spektrafilm-shaders/wgsl/print_spectral.wgsl"),
            &[
                wgpu::BufferBindingType::Uniform,
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: false },
            ],
        );
        let scan_pipe = self.cached_pipeline(
            include_str!("../../../spektrafilm-shaders/wgsl/scan_spectral.wgsl"),
            &[
                wgpu::BufferBindingType::Uniform,
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: false },
            ],
        );

        // ── Build bind groups (per dispatch, but no buffer creation) ─────

        // Front pass: params + rgb_in + tc_lut + raw_out. The tc_lut buffer
        // rides along in the tuple to outlive the encoder.
        let (front_pipe, bg_front, _front_tc_lut) = match &p.front {
            crate::FrontPass::Hanatos2025 { tc_lut, .. } => {
                let tc_lut_buf = self.tc_lut_buffer(tc_lut);
                let pipe = self.cached_pipeline(
                    include_str!("../../../spektrafilm-shaders/wgsl/hanatos2025_rgb_to_raw.wgsl"),
                    &[
                        wgpu::BufferBindingType::Uniform,
                        wgpu::BufferBindingType::Storage { read_only: true },
                        wgpu::BufferBindingType::Storage { read_only: true },
                        wgpu::BufferBindingType::Storage { read_only: false },
                    ],
                );
                let bg = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("bg_hanatos"),
                    layout: &pipe.layout,
                    entries: &[
                        wgpu::BindGroupEntry {
                            binding: 0,
                            resource: front_params_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 1,
                            resource: buf_a.as_entire_binding(),
                        }, // rgb_in
                        wgpu::BindGroupEntry {
                            binding: 2,
                            resource: tc_lut_buf.as_entire_binding(),
                        },
                        wgpu::BindGroupEntry {
                            binding: 3,
                            resource: buf_b.as_entire_binding(),
                        }, // raw_out
                    ],
                });
                (pipe, bg, tc_lut_buf)
            }
        };
        let guard_pass = guard_params_buf.as_ref().map(|params| {
            let pipe = self.cached_pipeline(
                SPECTRAL_GUARD_WGSL,
                &[wgpu::BufferBindingType::Uniform, wgpu::BufferBindingType::Storage { read_only: false }],
            );
            let bg = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("bg_spectral_guard"),
                layout: &pipe.layout,
                entries: &[
                    wgpu::BindGroupEntry { binding: 0, resource: params.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 1, resource: buf_a.as_entire_binding() },
                ],
            });
            (pipe, bg)
        });
        // After the front pass: log10 + density curve interp into normalized
        // film curves. The front pass outputs raw (not log_raw), so a small
        // log10 shader transforms buf_b in-place, then density_curve_interp
        // reads buf_b → buf_a.

        let bg_log10 = {
            let pipe = self.cached_pipeline(
                include_str!("../../../spektrafilm-shaders/wgsl/log10_inplace.wgsl"),
                &[
                    wgpu::BufferBindingType::Uniform,
                    wgpu::BufferBindingType::Storage { read_only: false },
                ],
            );
            #[repr(C)]
            #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
            struct Log10Params {
                // WGSL struct: `n: u32 + _pad: vec3<u32>`. vec3 has 16-byte alignment,
                // so the struct is 32 bytes total. We pad on the Rust side accordingly.
                n_pixels: u32,
                _pad: [u32; 7],
            }
            let log10_params_buf = mk_uniform(
                "log10_params",
                bytemuck::bytes_of(&Log10Params {
                    n_pixels,
                    _pad: [0; 7],
                }),
            );
            let bg = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("bg_log10"),
                layout: &pipe.layout,
                entries: &[
                    wgpu::BindGroupEntry {
                        binding: 0,
                        resource: log10_params_buf.as_entire_binding(),
                    },
                    wgpu::BindGroupEntry {
                        binding: 1,
                        resource: buf_b.as_entire_binding(),
                    },
                ],
            });
            // Return both the buffer (to keep it alive) and the bind group.
            (pipe, bg, log10_params_buf)
        };

        let bg_density_film = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("bg_density_film"),
            layout: &density_pipe.layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: film_density_params_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: buf_b.as_entire_binding(),
                }, // log_raw
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: film_log_exp_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: film_curves_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: buf_a.as_entire_binding(),
                }, // density_cmy
            ],
        });
        // The developed film density, the print's (or the film scan's) input.
        let film_density = kept_film.as_ref().unwrap_or(&buf_a);
        let bg_print = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("bg_print"),
            layout: &print_pipe.layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: print_params_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: film_density.as_entire_binding(),
                }, // density_cmy
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: film_cd_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: film_bd_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: print_illu_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: print_sens_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: buf_b.as_entire_binding(),
                }, // log_raw_print
            ],
        });
        let bg_density_print = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("bg_density_print"),
            layout: &density_pipe.layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: print_density_params_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: buf_b.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: print_log_exp_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: print_curves_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: buf_a.as_entire_binding(),
                },
            ],
        });
        // Qlick Lab: the print's tone, in place on the print density (buf_a).
        let print_tone_pass = p.print_tone.filter(|t| !p.scan_film && t.offsets.len() >= 2).map(|tone| {
            #[repr(C)]
            #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
            struct PrintToneParams {
                n_pixels: u32,
                count: u32,
                start: f32,
                end: f32,
            }
            let params_buf = mk_uniform(
                "print_tone_params",
                bytemuck::bytes_of(&PrintToneParams {
                    n_pixels,
                    count: tone.offsets.len() as u32,
                    start: tone.start as f32,
                    end: tone.end as f32,
                }),
            );
            let offsets: Vec<f32> = tone.offsets.iter().map(|&v| v as f32).collect();
            let offsets_buf = mk_storage("print_tone_offsets", bytemuck::cast_slice(&offsets));
            let pipe = self.cached_pipeline(
                include_str!("../../../spektrafilm-shaders/wgsl/print_tone.wgsl"),
                &[
                    wgpu::BufferBindingType::Uniform,
                    wgpu::BufferBindingType::Storage { read_only: true },
                    wgpu::BufferBindingType::Storage { read_only: false },
                ],
            );
            let bg = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("bg_print_tone"),
                layout: &pipe.layout,
                entries: &[
                    wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 1, resource: offsets_buf.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 2, resource: buf_a.as_entire_binding() },
                ],
            });
            (pipe, bg, params_buf, offsets_buf)
        });
        // Qlick Lab: dodging and burning, on the print's log exposure (buf_b).
        let print_local_pass = p.print_local.filter(|l| !p.scan_film && !l.gain.is_empty()).map(|local| {
            #[repr(C)]
            #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
            struct PrintLocalParams {
                width: u32,
                height: u32,
                map_width: u32,
                map_height: u32,
                frame_width: u32,
                frame_height: u32,
                left: u32,
                top: u32,
                graded: u32,
                _pad: [u32; 3],
            }
            let params_buf = mk_uniform(
                "print_local_params",
                bytemuck::bytes_of(&PrintLocalParams {
                    width: image.width,
                    height: image.height,
                    map_width: local.map_width,
                    map_height: local.map_height,
                    frame_width: local.frame_width.max(1),
                    frame_height: local.frame_height.max(1),
                    left: local.left,
                    top: local.top,
                    graded: u32::from(local.contrast.len() == local.gain.len()),
                    _pad: [0; 3],
                }),
            );
            let gain_buf = mk_storage("print_local_gain", bytemuck::cast_slice(local.gain));
            // Without grades the gains stand in for the contrast: the shader doesn't read it.
            let graded = local.contrast.len() == local.gain.len();
            let contrast_buf =
                mk_storage("print_local_contrast", bytemuck::cast_slice(if graded { local.contrast } else { &local.gain[..1] }));
            let pipe = self.cached_pipeline(
                include_str!("../../../spektrafilm-shaders/wgsl/print_local.wgsl"),
                &[
                    wgpu::BufferBindingType::Uniform,
                    wgpu::BufferBindingType::Storage { read_only: true },
                    wgpu::BufferBindingType::Storage { read_only: false },
                    wgpu::BufferBindingType::Storage { read_only: true },
                ],
            );
            let bg = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some("bg_print_local"),
                layout: &pipe.layout,
                entries: &[
                    wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 1, resource: gain_buf.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 2, resource: buf_b.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 3, resource: contrast_buf.as_entire_binding() },
                ],
            });
            (pipe, bg, params_buf, (gain_buf, contrast_buf))
        });
        let bg_scan = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("bg_scan"),
            layout: &scan_pipe.layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: scan_params_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: if p.scan_film { film_density } else { &buf_a }.as_entire_binding(),
                }, // density_print, or the film's
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: scan_cd_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 3,
                    resource: scan_bd_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 4,
                    resource: view_illu_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 5,
                    resource: cmf_x_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 6,
                    resource: cmf_y_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 7,
                    resource: cmf_z_buf.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 8,
                    resource: buf_b.as_entire_binding(),
                }, // final rgb
            ],
        });


        // Effects execute sequentially in separate compute passes. Share their
        // full-image storage, but keep every input/output of a dispatch distinct.
        // See the upstream note memory-scratch-reuse.md (docs/README.md) for the pass/lifetime table.
        // This pool is per-render: no full images enter the backend cache.
        let scratch: Vec<_> = (0..scratch_count)
            .map(|i| make_img_buf(&format!("effect_scratch_{i}")))
            .collect();

        // Readback buffer (for the final image only) — only needed when we
        // can't map buf_b directly. Skipping it on the mappable path also
        // avoids allocating a second full-image buffer per frame.
        let readback = (!mappable && output == crate::ChainOutput::Scan).then(|| {
            images.buffer(
                &self.device,
                "readback",
                img_bytes as u64,
                wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
            )
        });

        // ── Halation auxiliary buffers + bind groups (only if active) ────
        // The two ping-pong buffers are reused as blur input/mid; shared
        // `buf_c` and `buf_d` hold the scatter outputs and the halation
        // accumulator. None of this is touched when `p.halation` is `None`.
        let halation_state = p.halation.as_ref().filter(|_| film_side).map(|hp| {
            build_halation_state(
                &self.device,
                hp,
                image.width,
                image.height,
                &buf_a,
                &buf_b,
                &scratch,
                self,
            )
        });

        // ── Highlight boost state ────────────────────────────────────────
        // Runs on raw film exposure immediately after the front pass.
        let highlight_state = p
            .highlight_boost
            .as_ref()
            .filter(|_| film_side)
            .map(|hp| build_highlight_boost_state(&self.device, hp, n_pixels, &buf_b, self));

        // ── Camera diffusion filter state ────────────────────────────────
        // Applied on the raw film exposure (buf_b) right after hanatos and
        // before halation, matching the CPU filming order.
        let diffusion_state = p.diffusion.as_ref().filter(|_| film_side).map(|plan| {
            build_diffusion_state(
                &self.device,
                plan,
                image.width,
                image.height,
                &buf_b,
                &scratch,
                &mut |label, bytes| images.buffer(&self.device, &format!("camera_{label}"), bytes, wgpu::BufferUsages::STORAGE),
                self,
            )
        });

        let camera_lens_blur_state = p.camera_lens_blur_px.filter(|_| film_side).and_then(|sigma| {
            (sigma > 0.0).then(|| {
                build_simple_blur_state(
                    &self.device,
                    sigma,
                    image.width,
                    image.height,
                    &buf_b,
                    &buf_a,
                    "camera_lens",
                    self,
                )
            })
        });

        // ── Unsharp mask state ───────────────────────────────────────────
        // Last pass before readback. Blurs buf_b → buf_c (via buf_a mid),
        // then combines: buf_b_out = (1+amount)*buf_b - amount*buf_c.
        // Since the combine writes back to buf_b in-place we need to
        // route via a temporary buffer to satisfy wgpu aliasing rules.
        let unsharp_state = p.unsharp.as_ref().map(|up| {
            build_unsharp_state(
                &self.device,
                up,
                image.width,
                image.height,
                &buf_a,
                &buf_b,
                &scratch,
                self,
            )
        });

        // ── Output gamut compression state ───────────────────────────────
        // Single per-pixel dispatch in place on buf_b, after glare and
        // before unsharp (the CPU scanning order). The C_max table is
        // baked once at pipeline construction; only the upload happens here.
        let gamut_state = p
            .gamut
            .as_ref()
            .map(|gp| build_gamut_state(&self.device, gp, &buf_b, n_pixels, self));

        // ── Glare state ──────────────────────────────────────────────────
        // Applied in place on buf_b (the scan_spectral output) just before
        // readback. Generates per-pixel lognormal noise into a scratch
        // buffer, optionally blurs it, then adds `g * rgb_offset[c]` to
        // the image. Uses buf_a (free after scan_spectral consumed
        // density_cmy) and one shared scratch buffer.
        let glare_state = p.glare.as_ref().map(|gp| {
            build_glare_state(
                &self.device,
                gp,
                image.width,
                image.height,
                p.window,
                &buf_a,
                &buf_b,
                &scratch,
                self,
            )
        });

        let scanner_lens_blur_state = p.scanner_lens_blur_px.and_then(|sigma| {
            (sigma > 0.0).then(|| {
                build_simple_blur_state(
                    &self.device,
                    sigma,
                    image.width,
                    image.height,
                    &buf_b,
                    &buf_a,
                    "scanner_lens",
                    self,
                )
            })
        });

        // ── Grain state ──────────────────────────────────────────────────
        // Applied to buf_a (density_cmy) after DIR couplers, before
        // print_spectral. Uses buf_b (log_raw_corrected is no longer needed
        // after DIR's final density_curve_0) and both scratch buffers.
        let grain_state = p.grain.as_ref().filter(|_| film_side).map(|gp| {
            build_grain_state(
                &self.device,
                gp,
                image.width,
                image.height,
                p.window,
                &buf_a,
                &buf_b,
                &scratch[0],
                &scratch[1],
                self,
            )
        });

        // ── DIR couplers state ────────────────────────────────────────────
        // Allocated lazily when the DIR stage is active. Reads buf_a
        // (density_cmy from film density curve) and buf_b (log_raw),
        // produces a corrected buf_a via re-interpolation of
        // `density_curves_0` against `log_raw - correction`. Uses two
        // shared scratch buffers (correction, gaussian). After matmul
        // consumes density_cmy, buf_a serves as blur mid and then as the
        // weighted mix destination. The final density curve overwrites it.
        let dir_state = p.dir_couplers.as_ref().filter(|_| film_side).map(|dp| {
            build_dir_state(
                &self.device,
                dp,
                image.width,
                image.height,
                &buf_a,
                &buf_b,
                &scratch,
                self,
            )
        });

        let enlarger_log_to_linear_state = p.enlarger_diffusion.as_ref().map(|_| {
            build_log_to_linear_state(&self.device, n_pixels, print_exposure_scale, &buf_b, self)
        });
        let enlarger_diffusion_state =
            p.enlarger_diffusion
                .as_ref()
                .filter(|_| !p.scan_film)
                .map(|plan| {
                    build_diffusion_state(
                        &self.device,
                        plan,
                        image.width,
                        image.height,
                        &buf_b,
                        &scratch,
                        &mut |label, bytes| images.buffer(&self.device, &format!("enlarger_{label}"), bytes, wgpu::BufferUsages::STORAGE),
                        self,
                    )
                });
        let enlarger_linear_to_log_state = p
            .enlarger_diffusion
            .as_ref()
            .map(|_| build_linear_to_log_state(&self.device, n_pixels, &buf_b, self));
        // Qlick Lab: the lab scanner reads the film's density in place of the spectral scan (Negs 0.22.1).
        let lab_scan_state = p.lab_scan.as_ref().filter(|_| p.scan_film).map(|ls| {
            build_lab_scan_state(&self.device, image.width, image.height, ls, p.gamut.is_none(), film_density, &buf_b, self)
        });
        let post_scan_state = p.output_cctf_encoding.then(|| {
            build_post_scan_state(
                &self.device,
                n_pixels,
                p.output_cctf_encoding,
                p.output_encode_delta(),
                &buf_b,
                self,
            )
        });

        // ── Single command buffer chaining everything ────────────────────
        let mut encoder = self.device.create_command_encoder(&Default::default());
        let dispatch = |encoder: &mut wgpu::CommandEncoder,
                        pipe: &CachedPipelineRef,
                        bg: &wgpu::BindGroup,
                        n: u32| {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: None,
                timestamp_writes: None,
            });
            pass.set_pipeline(&pipe.pipeline);
            pass.set_bind_group(0, bg, &[]);
            dispatch_linear(&mut pass, n, pipe.workgroup_size);
        };

        if let Some(input) = &resident_input {
            encoder.copy_buffer_to_buffer(input, 0, &buf_a, 0, img_bytes as u64);
        }
        let mut profiler = GpuStageProfiler::new(&self.device, &self.queue);
        profiler.mark("upload", &mut encoder);
        if film_side {
            // 1. Front pass (tc LUT lookup): buf_a (rgb in) → buf_b (raw), after
            // the spectral boundary guard in place on buf_a.
            if let Some((pipe, bg)) = guard_pass.as_ref() {
                dispatch(&mut encoder, pipe, bg, n_pixels);
            }
            dispatch(&mut encoder, &front_pipe, &bg_front, n_pixels);
            profiler.mark("front", &mut encoder);
            // 1a. Highlight boost on raw, before optical scatter.
            if let Some(hs) = highlight_state.as_ref() {
                hs.encode_passes(&mut encoder);
                profiler.mark("highlight_boost", &mut encoder);
            }
            // 1a. Camera diffusion filter in-place on buf_b (raw), before
            //     halation — mirrors the CPU filming order.
            if let Some(ds) = diffusion_state.as_ref() {
                ds.encode_passes(&mut encoder, &buf_b);
                profiler.mark("camera_diffusion", &mut encoder);
            }
            // 1b. Camera lens blur on raw, after camera diffusion and before halation.
            if let Some(bs) = camera_lens_blur_state.as_ref() {
                bs.encode_passes(&mut encoder);
                profiler.mark("camera_lens_blur", &mut encoder);
            }
            // 1b. Halation in-place on buf_b. Uses buf_a as blur scratch (the
            //     input RGB image is no longer needed), buf_c / buf_d for the
            //     scatter outputs and halation accumulator.
            if let Some(hs) = halation_state.as_ref() {
                hs.encode_passes(&mut encoder, n_pixels);
                profiler.mark("halation", &mut encoder);
            }
            // 2. log10 in-place on buf_b: raw → log_raw (3 channels per thread).
            let (log10_pipe, log10_bg, _keepalive) = &bg_log10;
            dispatch(&mut encoder, &log10_pipe, log10_bg, n_pixels);
            // 3. Density curve (film, normalized): buf_b (log_raw) → buf_a (density_cmy)
            dispatch(
                &mut encoder,
                &density_pipe,
                &bg_density_film,
                n_pixels,
            );
            profiler.mark("log10_density", &mut encoder);
            // 3b. DIR couplers (operates on buf_a, mutates buf_b → log_raw_corrected,
            //     re-interps density curve back into buf_a).
            if let Some(ds) = dir_state.as_ref() {
                ds.encode_passes(&mut encoder, n_pixels);
                profiler.mark("dir_couplers", &mut encoder);
            }
            // 3c. Grain (buf_a in and out, via buf_b and both scratch buffers).
            if let Some(gs) = grain_state.as_ref() {
                gs.encode_passes(&mut encoder);
                profiler.mark("grain", &mut encoder);
            }
            // 3d. Keep the film side for the next chain with these inputs.
            if let Some(entry) = film_store.as_ref() {
                encoder.copy_buffer_to_buffer(&buf_a, 0, &entry.buffer, 0, img_bytes as u64);
                profiler.mark("film_cache_store", &mut encoder);
            }
        }
        // 4 + 5. Printing: print_spectral (buf_a → buf_b) then the print
        //     density curve (buf_b → buf_a). Skipped for scan_film — the
        //     scan pass consumes the film density already in buf_a.
        if !p.scan_film {
            // 4. Print spectral: buf_a → buf_b (log_raw_print)
            dispatch(&mut encoder, &print_pipe, &bg_print, n_pixels);
            profiler.mark("print_spectral", &mut encoder);
            // 4a. Dodging and burning, before the enlarger's diffusion as on the CPU.
            if let Some((pipe, bg, _, _)) = print_local_pass.as_ref() {
                dispatch(&mut encoder, pipe, bg, n_pixels);
                profiler.mark("print_local", &mut encoder);
            }
            if let (Some(l2l), Some(ds), Some(l2g)) = (
                enlarger_log_to_linear_state.as_ref(),
                enlarger_diffusion_state.as_ref(),
                enlarger_linear_to_log_state.as_ref(),
            ) {
                l2l.encode_passes(&mut encoder, n_pixels);
                ds.encode_passes(&mut encoder, &buf_b);
                l2g.encode_passes(&mut encoder, n_pixels);
                profiler.mark("enlarger_diffusion", &mut encoder);
            }
            // 5. Density curve (print, raw curves): buf_b → buf_a (density_print)
            dispatch(
                &mut encoder,
                &density_pipe,
                &bg_density_print,
                n_pixels,
            );
            profiler.mark("print_density", &mut encoder);
            if let Some((pipe, bg, _, _)) = print_tone_pass.as_ref() {
                dispatch(&mut encoder, pipe, bg, n_pixels);
                profiler.mark("print_tone", &mut encoder);
            }
        }
        // 6. Scan spectral: buf_a → buf_b (linear rgb, unclamped), or the lab scanner.
        if let Some(ls) = lab_scan_state.as_ref() {
            ls.encode_passes(&mut encoder, n_pixels);
            profiler.mark("lab_scan", &mut encoder);
        } else {
            dispatch(&mut encoder, &scan_pipe, &bg_scan, n_pixels);
            profiler.mark("scan_spectral", &mut encoder);
        }
        // 6b. Glare (in place on buf_b).
        if let Some(gs) = glare_state.as_ref() {
            gs.encode_passes(&mut encoder, n_pixels);
            profiler.mark("glare", &mut encoder);
        }
        // 6c. Output gamut compression (in place on buf_b) — after glare,
        //     before unsharp, mirroring the CPU scanning order.
        if let Some(gs) = gamut_state.as_ref() {
            gs.encode_passes(&mut encoder, n_pixels);
            profiler.mark("gamut", &mut encoder);
        }
        // 6d. Scanner lens blur — after glare/gamut, before unsharp.
        if let Some(bs) = scanner_lens_blur_state.as_ref() {
            bs.encode_passes(&mut encoder);
            profiler.mark("scanner_lens_blur", &mut encoder);
        }
        // 6d. Unsharp mask — last in-flight pass. Writes the final image
        //     back to buf_b so the readback path below is unchanged.
        if let Some(us) = unsharp_state.as_ref() {
            us.encode_passes(&mut encoder, n_pixels, &buf_b, img_bytes as u64);
            profiler.mark("unsharp", &mut encoder);
        }
        // 6e. The sRGB encoding, unclipped, when the output is encoded. This
        // mirrors Pipeline::apply_post_scan so the resident WGSL path needs no
        // CPU full-frame post pass.
        if let Some(ps) = post_scan_state.as_ref() {
            ps.encode_passes(&mut encoder, n_pixels);
            profiler.mark("post_scan", &mut encoder);
        }

        // Zero-copy path: when buf_b is mappable, skip the blit and map it
        // directly below. Otherwise stage it into the MAP_READ readback buffer.
        if let Some(rb) = readback.as_ref() {
            encoder.copy_buffer_to_buffer(&buf_b, 0, rb, 0, img_bytes as u64);
        }
        // Display output: made into bytes and read back.
        let rgba_readback = match output {
            crate::ChainOutput::Rgba8 { encoded, ref post } => {
                let bytes = n_pixels as u64 * 4;
                let rgba = images.buffer(&self.device, "rgba", bytes, wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC);
                let rgba_readback =
                    images.buffer(&self.device, "rgba_readback", bytes, wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST);
                self.encode_display_rgba8(&mut encoder, &buf_b, &rgba, n_pixels, encoded, post.as_deref());
                encoder.copy_buffer_to_buffer(&rgba, 0, &rgba_readback, 0, bytes);
                Some(rgba_readback)
            }
            _ => None,
        };
        // Everything since function entry: CPU-side param prep, buffer
        // creation/uploads, and command encoding.
        let cpu_setup_ms = t_start.elapsed().as_secs_f32() * 1000.0;
        self.queue.submit(Some(encoder.finish()));
        self.release_transient();
        if let Some(entry) = film_store {
            self.film_cache.lock().unwrap().push(entry);
        }

        profiler.report();
        // Persist only when new pipelines were compiled. The helper can be
        // terminated by its UI, so also save after a successful resident render
        // rather than relying solely on Drop at a graceful process exit.
        if let Some(cache) = &self.disk_pipeline_cache {
            cache.flush();
        }

        // Single sync point at the end. Map buf_b directly on the zero-copy
        // path, or the staging buffer otherwise.
        let buffer = rgba_readback.or(readback).unwrap_or_else(|| buf_b.clone());
        let (tx, rx) = std::sync::mpsc::channel();
        buffer.slice(..).map_async(wgpu::MapMode::Read, move |r| {
            // The receiver is gone when a browser caller gave up on the render.
            let _ = tx.send(r);
            on_mapped();
        });
        FilmChainReadback {
            device: self.device.clone(),
            buffer,
            output,
            mapped: rx,
            pool: self.image_pool.clone(),
            images,
            width: image.width,
            height: image.height,
            t_start,
            cpu_setup_ms,
        }
    }

    /// Encode `rgb`'s display bytes into `rgba`, packed RGBA8
    /// (`ChainOutput::Rgba8`).
    fn encode_display_rgba8(
        &self,
        encoder: &mut wgpu::CommandEncoder,
        rgb: &wgpu::Buffer,
        rgba: &wgpu::Buffer,
        n_pixels: u32,
        encoded: bool,
        post: Option<&crate::DisplayPost>,
    ) {
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct Params {
            n_pixels: u32,
            encoded: u32,
            _pad: [u32; 2],
        }
        let pipe = self.cached_pipeline(
            concat!(
                include_str!("../../../spektrafilm-shaders/wgsl/display_rgba8.wgsl"),
                include_str!("../../../spektrafilm-shaders/wgsl/display_post.wgsl"),
            ),
            &[
                wgpu::BufferBindingType::Uniform,
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: false },
                wgpu::BufferBindingType::Uniform,
                wgpu::BufferBindingType::Storage { read_only: true },
            ],
        );
        let (post, tables) = self.post_buffers(post);
        let params = self.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("display_rgba8_params"),
            contents: bytemuck::bytes_of(&Params { n_pixels, encoded: encoded as u32, _pad: [0; 2] }),
            usage: wgpu::BufferUsages::UNIFORM,
        });
        let bg = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("bg_display_rgba8"),
            layout: &pipe.layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: params.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 1, resource: rgb.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 2, resource: rgba.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 3, resource: post.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 4, resource: tables.as_entire_binding() },
            ],
        });
        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor { label: Some("display_rgba8"), timestamp_writes: None });
        pass.set_pipeline(&pipe.pipeline);
        pass.set_bind_group(0, &bg, &[]);
        dispatch_linear(&mut pass, n_pixels, pipe.workgroup_size);
    }

    /// The display shaders' `post` uniform and `post_tables` for `post`;
    /// inactive, with a placeholder table, for none.
    fn post_buffers(&self, post: Option<&crate::DisplayPost>) -> (wgpu::Buffer, wgpu::Buffer) {
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct Post {
            on: u32,
            encoded: u32,
            saturation: f32,
            _pad: u32,
            luma: [f32; 4],
        }
        let uniform = match post {
            Some(p) => Post {
                on: 1,
                encoded: p.encoded as u32,
                saturation: p.saturation,
                _pad: 0,
                luma: [p.luma[0], p.luma[1], p.luma[2], 0.0],
            },
            None => Post { on: 0, encoded: 0, saturation: 0.0, _pad: 0, luma: [0.0; 4] },
        };
        let tables: Vec<f32> = match post {
            Some(p) => [&p.decode[0], &p.decode[1], &p.decode[2], &p.encode, &p.tone].into_iter().flatten().copied().collect(),
            None => vec![0.0; 4],
        };
        let uniform = self.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("display_post"),
            contents: bytemuck::bytes_of(&uniform),
            usage: wgpu::BufferUsages::UNIFORM,
        });
        let tables = self.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("display_post_tables"),
            contents: bytemuck::cast_slice(&tables),
            usage: wgpu::BufferUsages::STORAGE,
        });
        (uniform, tables)
    }
}
