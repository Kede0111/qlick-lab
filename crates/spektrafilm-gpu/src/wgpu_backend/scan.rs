//! From density to light and out: the scan, the glare, the unsharp mask and the gamut.

use super::*;

// Qlick Lab: the lab scanner's pass, from Negs 0.22.1.
pub(super) struct LabScanState {
    _lut_buf: wgpu::Buffer,
    _guide_buf: wgpu::Buffer,
    _color_lut_buf: wgpu::Buffer,
    pub(super) job: DispatchJob,
}

impl LabScanState {
    pub(super) fn encode_passes(&self, encoder: &mut wgpu::CommandEncoder, n_pixels: u32) {
        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
            label: Some("lab_scan"),
            timestamp_writes: None,
        });
        pass.set_pipeline(&self.job.pipeline.pipeline);
        pass.set_bind_group(0, &self.job.bg, &[]);
        dispatch_linear(&mut pass, n_pixels, self.job.pipeline.workgroup_size);
    }
}

#[allow(clippy::too_many_arguments)]
pub(super) fn build_lab_scan_state(
    device: &wgpu::Device,
    width: u32,
    height: u32,
    ls: &crate::LabScanGpuParams<'_>,
    clamp_output: bool,
    src: &wgpu::Buffer,
    dst: &wgpu::Buffer,
    backend: &WgpuBackend,
) -> LabScanState {
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct LabScanUniform {
        dims: [u32; 4],
        tile_flags: [u32; 4],
        guide_dims: [u32; 4],
        lut_min_mid: [f32; 4],
        lut_inv_ht: [f32; 4],
        offset_gamma: [f32; 4],
        curve: [f32; 4],
        // [midtone_contrast, white, black, subtractive_sat]
        tone_sat: [f32; 4],
        // [sat_damping, skin_protect, blue_protect, shadow_desat]
        protect_drain: [f32; 4],
        // [highlight_desat, 0, 0, 0]
        extra: [f32; 4],
        matrix: [[f32; 4]; 3],
        shadow_tint: [f32; 4],
        midtone_tint: [f32; 4],
        highlight_tint: [f32; 4],
        bw_tint: [f32; 4],
        to_output: [[f32; 4]; 3],
    }
    let pad3 = |v: [f32; 3]| [v[0], v[1], v[2], 0.0];
    let flags = u32::from(ls.is_slide)
        | (u32::from(clamp_output) << 1)
        | (u32::from(ls.sat_in_film) << 2)
        | (u32::from(ls.is_bw) << 3)
        | (u32::from(ls.has_color_lut) << 4);
    let color_lut_steps = ls.color_lut_steps.max(2);
    let color_lut_emax = ls.color_lut_emax.max(1e-6);
    let color_lut_scale = (color_lut_steps - 1) as f32 / color_lut_emax;
    let uniform = LabScanUniform {
        dims: [width, height, ls.full_w, ls.full_h],
        tile_flags: [ls.tile_ox, ls.tile_oy, ls.lut_steps.max(2), flags],
        guide_dims: [ls.guide_w, ls.guide_h, color_lut_steps, 0],
        lut_min_mid: [ls.lut_min[0], ls.lut_min[1], ls.lut_min[2], ls.guide_mid],
        lut_inv_ht: [ls.lut_inv[0], ls.lut_inv[1], ls.lut_inv[2], ls.hypertone],
        offset_gamma: [ls.total_offset[0], ls.total_offset[1], ls.total_offset[2], ls.gamma],
        curve: [ls.s_white, ls.s_black, ls.p_s, ls.p_t],
        tone_sat: [ls.midtone_contrast, ls.white, ls.black, ls.subtractive_sat],
        protect_drain: [ls.sat_damping, ls.skin_protect, ls.blue_protect, ls.shadow_desat],
        extra: [ls.highlight_desat, color_lut_emax, color_lut_scale, 0.0],
        matrix: [pad3(ls.matrix[0]), pad3(ls.matrix[1]), pad3(ls.matrix[2])],
        shadow_tint: pad3(ls.shadow_tint),
        midtone_tint: pad3(ls.midtone_tint),
        highlight_tint: pad3(ls.highlight_tint),
        bw_tint: pad3(ls.bw_tint),
        to_output: [pad3(ls.to_output[0]), pad3(ls.to_output[1]), pad3(ls.to_output[2])],
    };

    let pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/lab_scan.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: true },
        ],
    );
    let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("lab_scan_params"),
        contents: bytemuck::bytes_of(&uniform),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let lut_slice = if ls.lut_rgba.is_empty() { &[0.0f32; 4][..] } else { ls.lut_rgba };
    let lut_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("lab_scan_lut"),
        contents: bytemuck::cast_slice(lut_slice),
        usage: wgpu::BufferUsages::STORAGE,
    });
    let guide_slice = if ls.guide.is_empty() { &[0.0f32; 1][..] } else { ls.guide };
    let guide_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("lab_scan_guide"),
        contents: bytemuck::cast_slice(guide_slice),
        usage: wgpu::BufferUsages::STORAGE,
    });
    let color_lut_slice = if ls.color_lut_rgba.is_empty() { &[0.0f32; 4][..] } else { ls.color_lut_rgba };
    let color_lut_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("lab_scan_color_lut"),
        contents: bytemuck::cast_slice(color_lut_slice),
        usage: wgpu::BufferUsages::STORAGE,
    });
    let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("lab_scan_bg"),
        layout: &pipe.layout,
        entries: &[
            wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 1, resource: src.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 2, resource: dst.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 3, resource: lut_buf.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 4, resource: guide_buf.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 5, resource: color_lut_buf.as_entire_binding() },
        ],
    });
    LabScanState {
        _lut_buf: lut_buf,
        _guide_buf: guide_buf,
        _color_lut_buf: color_lut_buf,
        job: DispatchJob {
            _params_buf: params_buf,
            pipeline: pipe,
            bg,
        },
    }
}

pub(super) struct InplaceUnaryState {
    pub(super) job: DispatchJob,
}

impl InplaceUnaryState {
    pub(super) fn encode_passes(&self, encoder: &mut wgpu::CommandEncoder, n_pixels: u32) {
        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
            label: Some("inplace_unary"),
            timestamp_writes: None,
        });
        pass.set_pipeline(&self.job.pipeline.pipeline);
        pass.set_bind_group(0, &self.job.bg, &[]);
        dispatch_linear(&mut pass, n_pixels, self.job.pipeline.workgroup_size);
    }
}

pub(super) fn build_log_to_linear_state(
    device: &wgpu::Device,
    n_pixels: u32,
    scale: f32,
    img: &wgpu::Buffer,
    backend: &WgpuBackend,
) -> InplaceUnaryState {
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct Params {
        n_pixels: u32,
        scale: f32,
        _pad: [u32; 2],
    }
    let pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/log_to_linear_scaled.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("print_log_to_linear_params"),
        contents: bytemuck::bytes_of(&Params {
            n_pixels,
            scale,
            _pad: [0; 2],
        }),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("print_log_to_linear_bg"),
        layout: &pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: params_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: img.as_entire_binding(),
            },
        ],
    });
    InplaceUnaryState {
        job: DispatchJob {
            _params_buf: params_buf,
            pipeline: pipe,
            bg,
        },
    }
}

pub(super) fn build_linear_to_log_state(
    device: &wgpu::Device,
    n_pixels: u32,
    img: &wgpu::Buffer,
    backend: &WgpuBackend,
) -> InplaceUnaryState {
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct Params {
        n_pixels: u32,
        _pad: [u32; 7],
    }
    let pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/linear_to_log10_outer.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("print_linear_to_log_params"),
        contents: bytemuck::bytes_of(&Params {
            n_pixels,
            _pad: [0; 7],
        }),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("print_linear_to_log_bg"),
        layout: &pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: params_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: img.as_entire_binding(),
            },
        ],
    });
    InplaceUnaryState {
        job: DispatchJob {
            _params_buf: params_buf,
            pipeline: pipe,
            bg,
        },
    }
}

pub(super) fn build_post_scan_state(
    device: &wgpu::Device,
    n_pixels: u32,
    output_cctf_encoding: bool,
    delta: [[f32; 4]; 3],
    img: &wgpu::Buffer,
    backend: &WgpuBackend,
) -> InplaceUnaryState {
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct Params {
        n_pixels: u32,
        output_cctf_encoding: u32,
        _pad: [u32; 2],
        delta: [[f32; 4]; 3],
    }
    let pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/post_scan.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("post_scan_params"),
        contents: bytemuck::bytes_of(&Params {
            n_pixels,
            output_cctf_encoding: u32::from(output_cctf_encoding),
            _pad: [0; 2],
            delta,
        }),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("post_scan_bg"),
        layout: &pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: params_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: img.as_entire_binding(),
            },
        ],
    });
    InplaceUnaryState {
        job: DispatchJob {
            _params_buf: params_buf,
            pipeline: pipe,
            bg,
        },
    }
}

/// Pre-built unsharp mask pass — owns the blur and the combine dispatch.
///
/// CPU equivalent: `spektrafilm_model::diffusion::apply_unsharp_mask`.
/// The combine shader writes to a temp buffer (avoids same-pass
/// aliasing); `encode_passes` then `copy_buffer_to_buffer`s the result
/// back into buf_b so the rest of the pipeline doesn't need to know
/// about the temporary.
pub(super) struct UnsharpState {
    pub(super) blur: RefBlur,
    combine: DispatchJob,
    out_buf: wgpu::Buffer, // combine target; copied back to buf_b at the end
}

#[allow(clippy::too_many_arguments)]
pub(super) fn build_unsharp_state(
    device: &wgpu::Device,
    up: &crate::UnsharpGpuParams,
    width: u32,
    height: u32,
    buf_a: &wgpu::Buffer,
    buf_b: &wgpu::Buffer,
    scratch: &[wgpu::Buffer],
    backend: &WgpuBackend,
) -> UnsharpState {
    let n_pixels = (width as usize) * (height as usize);
    let out_buf = scratch[0].clone();
    let blur_dst = &scratch[1];

    // Blur B → S1 (A as intermediate), then combine B + S1 → S0 and copy
    // S0 → B. CPU: `backend.gaussian_blur` = `gaussian_blur_channel`.
    let blur = build_ref_blur(device, backend, width, height, buf_b, buf_a, blur_dst, [up.sigma_px; 3], [1.0; 3], false, "unsharp");

    // ── Combine: out = (1+amount)*orig - amount*blurred
    let combine_pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/unsharp_combine.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct CombineParams {
        n_pixels: u32,
        amount: f32,
        _pad0: u32,
        _pad1: u32,
    }
    let combine_params = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("unsharp_combine_params"),
        contents: bytemuck::bytes_of(&CombineParams {
            n_pixels: n_pixels as u32,
            amount: up.amount,
            _pad0: 0,
            _pad1: 0,
        }),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let combine_bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("unsharp_combine_bg"),
        layout: &combine_pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: combine_params.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: buf_b.as_entire_binding(),
            }, // a = original
            wgpu::BindGroupEntry {
                binding: 2,
                resource: blur_dst.as_entire_binding(),
            }, // b = blurred
            wgpu::BindGroupEntry {
                binding: 3,
                resource: out_buf.as_entire_binding(),
            }, // out = sharpened
        ],
    });
    let combine = DispatchJob {
        _params_buf: combine_params,
        pipeline: combine_pipe,
        bg: combine_bg,
    };

    UnsharpState {
        blur,
        combine,
        out_buf,
    }
}

impl UnsharpState {
    pub(super) fn encode_passes(
        &self,
        encoder: &mut wgpu::CommandEncoder,
        n_pixels: u32,
        buf_b: &wgpu::Buffer,
        img_bytes: u64,
    ) {
        self.blur.encode(encoder);
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("unsharp_combine"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.combine.pipeline.pipeline);
            pass.set_bind_group(0, &self.combine.bg, &[]);
            dispatch_linear(&mut pass, n_pixels, self.combine.pipeline.workgroup_size);
        }
        // Copy sharpened result back into buf_b so the downstream
        // readback sees it without needing to know we used a temp.
        encoder.copy_buffer_to_buffer(&self.out_buf, 0, buf_b, 0, img_bytes);
    }
}

/// Pre-built glare pass — owns the noise-gen dispatch, optional blur,
/// and the additive RGB apply.
///
/// CPU equivalent:
/// `spektrafilm_model::glare::{compute_random_glare_amount,
/// add_glare_with_amount}`. Operates on buf_b (the RGB output of
/// scan_spectral) in place; the lognormal noise is held in a shared
/// scratch buffer, blurred via the existing 3-channel separable
/// Gaussian.
pub(super) struct GlareState {
    _scratch: wgpu::Buffer,
    gen_dispatch: DispatchJob,
    pub(super) blur: Option<RefBlur>,
    apply_dispatch: DispatchJob,
}

pub(super) fn build_glare_state(
    device: &wgpu::Device,
    gp: &crate::GlareGpuParams,
    width: u32,
    height: u32,
    window: Option<crate::ChainWindow>,
    buf_a: &wgpu::Buffer,
    buf_b: &wgpu::Buffer,
    scratch: &[wgpu::Buffer],
    backend: &WgpuBackend,
) -> GlareState {
    let n_pixels = (width as usize) * (height as usize);
    let scratch = scratch[0].clone();

    // ── Noise generation ──────────────────────────────────────────────
    let gen_pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/glare_gen.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct GenParams {
        n_pixels: u32,
        base_seed: u32,
        mu: f32,
        sigma: f32,
        place: [u32; 4],
    }
    let gen_params = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("glare_gen_params"),
        contents: bytemuck::bytes_of(&GenParams {
            n_pixels: n_pixels as u32,
            base_seed: gp.base_seed,
            mu: gp.mu,
            sigma: gp.sigma,
            place: draw_place(width, window),
        }),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let gen_bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("glare_gen_bg"),
        layout: &gen_pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: gen_params.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: scratch.as_entire_binding(),
            },
        ],
    });
    let gen_dispatch = DispatchJob {
        _params_buf: gen_params,
        pipeline: gen_pipe,
        bg: gen_bg,
    };

    // ── Optional blur, in place on scratch via buf_a ──────────────────
    // CPU: `gaussian_blur_channel` on the single glare field. The field is
    // broadcast to all three channels but the apply pass reads channel 0
    // only, so only that channel is blurred.
    let blur = (gp.blur_px > 0.0).then(|| {
        build_ref_blur_channels(
            device,
            backend,
            width,
            height,
            &scratch,
            buf_a,
            &scratch,
            [gp.blur_px; 3],
            [1.0; 3],
            false,
            [true, false, false],
            "glare",
        )
    });

    // ── Apply: image[c] += glare_amount * rgb_offset[c] ───────────────
    let apply_pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/glare_apply.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct ApplyParams {
        n_pixels: u32,
        _pad0: u32,
        _pad1: u32,
        _pad2: u32,
        offset: [f32; 4],
    }
    let apply_params = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("glare_apply_params"),
        contents: bytemuck::bytes_of(&ApplyParams {
            n_pixels: n_pixels as u32,
            _pad0: 0,
            _pad1: 0,
            _pad2: 0,
            offset: [gp.rgb_offset[0], gp.rgb_offset[1], gp.rgb_offset[2], 0.0],
        }),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let apply_bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("glare_apply_bg"),
        layout: &apply_pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: apply_params.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: scratch.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 2,
                resource: buf_b.as_entire_binding(),
            },
        ],
    });
    let apply_dispatch = DispatchJob {
        _params_buf: apply_params,
        pipeline: apply_pipe,
        bg: apply_bg,
    };

    GlareState {
        _scratch: scratch,
        gen_dispatch,
        blur,
        apply_dispatch,
    }
}

impl GlareState {
    pub(super) fn encode_passes(&self, encoder: &mut wgpu::CommandEncoder, n_pixels: u32) {
        // 1. Noise generation.
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("glare_gen"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.gen_dispatch.pipeline.pipeline);
            pass.set_bind_group(0, &self.gen_dispatch.bg, &[]);
            dispatch_linear(&mut pass, n_pixels, self.gen_dispatch.pipeline.workgroup_size);
        }
        // 2. Optional blur.
        if let Some(b) = &self.blur {
            b.encode(encoder);
        }
        // 3. Apply onto buf_b.
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("glare_apply"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&self.apply_dispatch.pipeline.pipeline);
            pass.set_bind_group(0, &self.apply_dispatch.bg, &[]);
            dispatch_linear(&mut pass, n_pixels, self.apply_dispatch.pipeline.workgroup_size);
        }
    }
}

/// Pre-built output gamut compression pass — a single per-pixel dispatch
/// in place on `buf_b` (the scan output), between glare and unsharp,
/// matching the CPU scanning order. Owns the uniform + `C_max` table
/// buffers so they outlive the encoder.
///
/// CPU equivalent: `OutputGamutCompress::compress`.
pub(super) struct GamutState {
    _cmax_buf: wgpu::Buffer,
    pub(super) dispatch: DispatchJob,
}

pub(super) fn build_gamut_state(
    device: &wgpu::Device,
    gp: &crate::GamutGpuParams<'_>,
    buf_b: &wgpu::Buffer,
    n_pixels: u32,
    backend: &WgpuBackend,
) -> GamutState {
    let pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/gamut_compress.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct GamutParams {
        n_pixels: u32,
        mode: u32,
        n_l: u32,
        n_h: u32,
        knee: [f32; 4],
        lightness: [f32; 4],
        lspace: [f32; 4],
        rgb_to_xyz: [[f32; 4]; 3],
        xyz_to_rgb: [[f32; 4]; 3],
        cam16_white: [f32; 4],
    }
    let rows = |m: [[f32; 3]; 3]| m.map(|r| [r[0], r[1], r[2], 0.0]);
    let lightness = match gp.lightness {
        Some([t, l, p]) => [t, l, p, 1.0],
        None => [0.0, 1.0, 1.0, 0.0],
    };
    let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("gamut_params"),
        contents: bytemuck::bytes_of(&GamutParams {
            n_pixels,
            mode: gp.mode,
            n_l: gp.n_l,
            n_h: gp.n_h,
            knee: [gp.knee[0], gp.knee[1], gp.knee[2], 0.0],
            lightness,
            lspace: [gp.l_white, gp.l_min, gp.l_max, 0.0],
            rgb_to_xyz: rows(gp.rgb_to_xyz),
            xyz_to_rgb: rows(gp.xyz_to_rgb),
            cam16_white: [gp.cam16_d_rgb[0], gp.cam16_d_rgb[1], gp.cam16_d_rgb[2], gp.cam16_a_w],
        }),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    // aces_rgc carries no table — bind a 1-element placeholder (the shader
    // never reads it on that mode; wgpu requires a non-empty binding).
    let cmax_f32: Vec<f32> = if gp.cmax.is_empty() {
        vec![0.0]
    } else {
        gp.cmax.iter().map(|&v| v as f32).collect()
    };
    let cmax_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("gamut_cmax"),
        contents: bytemuck::cast_slice(&cmax_f32),
        usage: wgpu::BufferUsages::STORAGE,
    });
    let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("gamut_bg"),
        layout: &pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: params_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: cmax_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 2,
                resource: buf_b.as_entire_binding(),
            },
        ],
    });
    GamutState {
        _cmax_buf: cmax_buf,
        dispatch: DispatchJob {
            _params_buf: params_buf,
            pipeline: pipe,
            bg,
        },
    }
}

impl GamutState {
    pub(super) fn encode_passes(
        &self,
        encoder: &mut wgpu::CommandEncoder,
        n_pixels: u32,
    ) {
        let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
            label: Some("gamut_compress"),
            timestamp_writes: None,
        });
        pass.set_pipeline(&self.dispatch.pipeline.pipeline);
        pass.set_bind_group(0, &self.dispatch.bg, &[]);
        dispatch_linear(&mut pass, n_pixels, self.dispatch.pipeline.workgroup_size);
    }
}
