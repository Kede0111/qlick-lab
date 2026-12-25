//! DIR couplers: inhibition between the layers.

use super::*;

/// Pre-built DIR coupler passes — owns scratch buffers, kernel buffers,
/// and bind groups so they live for the encoder.
///
/// CPU equivalent: `spektrafilm_model::couplers::apply_density_correction`.
/// Encodes per-pixel donor saturation and matmul → the Gaussian and
/// exponential blurs of the correction, weighted → in-place subtract from
/// log_raw via `add_scaled(scale=-1)`, or with the receiver saturation via
/// `dir_receiver_subtract` (positives) → re-interpolation of
/// `density_curves_0`.
pub(super) struct DirState {
    _buf_correction: wgpu::Buffer, // matmul output (S0)
    _buf_diffused: wgpu::Buffer,   // diffused correction (S1)
    matmul: DispatchJob,
    pub(super) blurs: Vec<RefBlur>,          // S0 → S1: (1-w)·Gaussian + w·exponential
    subtract: DispatchJob,        // buf_b -= correction
    density_curve_0: DispatchJob, // re-interp density curves
    /// Buffers we own that the bind groups reference (log_exp, curves) —
    /// kept alive for the encoder's lifetime.
    pub(super) _owned: Vec<wgpu::Buffer>,
}

pub(super) fn build_dir_state(
    device: &wgpu::Device,
    dp: &crate::DirCouplersGpuParams<'_>,
    width: u32,
    height: u32,
    buf_a: &wgpu::Buffer,
    buf_b: &wgpu::Buffer,
    scratch: &[wgpu::Buffer],
    backend: &WgpuBackend,
) -> DirState {
    let n_pixels = (width as usize) * (height as usize);
    let buf_correction = scratch[0].clone();
    let buf_diffused = scratch[1].clone();

    // ── 1. dir_matmul ─────────────────────────────────────────────────
    let matmul_pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/dir_matmul.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct DirMatmulParams {
        n_pixels: u32,
        positive: u32,
        _pad0: u32,
        _pad1: u32,
        density_max: [f32; 4],
        m_row0: [f32; 4],
        m_row1: [f32; 4],
        m_row2: [f32; 4],
        donor: LangmuirUniform,
    }
    let m = &dp.couplers_matrix_scaled;
    let matmul_params = DirMatmulParams {
        n_pixels: n_pixels as u32,
        positive: if dp.is_positive { 1 } else { 0 },
        _pad0: 0,
        _pad1: 0,
        density_max: [dp.density_max[0], dp.density_max[1], dp.density_max[2], 0.0],
        m_row0: [m[0][0], m[0][1], m[0][2], 0.0],
        m_row1: [m[1][0], m[1][1], m[1][2], 0.0],
        m_row2: [m[2][0], m[2][1], m[2][2], 0.0],
        donor: LangmuirUniform::new(dp.donor.as_ref()),
    };
    let matmul_params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("dir_matmul_params"),
        contents: bytemuck::bytes_of(&matmul_params),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let matmul_bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("dir_matmul_bg"),
        layout: &matmul_pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: matmul_params_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: buf_a.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 2,
                resource: buf_correction.as_entire_binding(),
            },
        ],
    });
    let matmul = DispatchJob {
        _params_buf: matmul_params_buf,
        pipeline: matmul_pipe,
        bg: matmul_bg,
    };

    // ── 2. Diffuse the correction (S0) into S1 ───────────────────────
    // CPU: `(1-w)·G(σ_size) + w·exp_filter(λ_tail)` per channel, only when
    // σ_size > 0; otherwise the correction is used undiffused. A is the
    // blur intermediate now that the matmul has consumed the density.
    let w = dp.diffusion_tail_weight;
    let diffuse = dp.diffusion_size_px > 0.0;
    let blurs = if diffuse {
        let mut blurs = vec![build_ref_blur(
            device,
            backend,
            width,
            height,
            &buf_correction,
            buf_a,
            &buf_diffused,
            [dp.diffusion_size_px; 3],
            [1.0 - w; 3],
            false,
            "dir_size",
        )];
        blurs.extend(build_ref_exponential_blur(
            device,
            backend,
            width,
            height,
            &buf_correction,
            buf_a,
            &buf_diffused,
            [dp.diffusion_tail_px; 3],
            [w; 3],
            true,
            "dir_tail",
        ));
        blurs
    } else {
        Vec::new()
    };
    let correction = if diffuse { &buf_diffused } else { &buf_correction };

    let add_scaled_pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/add_scaled.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct AddScaledParams {
        n_pixels: u32,
        scale: f32,
        clear_first: u32,
        _pad: u32,
    }

    // ── 3. Subtract: buf_b -= correction, or the receiver-saturated
    //    correction for positives ─────────────────────────────────────
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct ReceiverSubtractParams {
        n_pixels: u32,
        _pad: [u32; 3],
        receiver: LangmuirUniform,
    }
    let (subtract_pipe, subtract_params) = match dp.receiver.as_ref() {
        Some(receiver) => (
            backend.cached_pipeline(
                include_str!("../../../spektrafilm-shaders/wgsl/dir_receiver_subtract.wgsl"),
                &[
                    wgpu::BufferBindingType::Uniform,
                    wgpu::BufferBindingType::Storage { read_only: true },
                    wgpu::BufferBindingType::Storage { read_only: false },
                ],
            ),
            backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
                label: Some("dir_receiver_subtract_params"),
                contents: bytemuck::bytes_of(&ReceiverSubtractParams {
                    n_pixels: n_pixels as u32,
                    _pad: [0; 3],
                    receiver: LangmuirUniform::new(Some(receiver)),
                }),
                usage: wgpu::BufferUsages::UNIFORM,
            }),
        ),
        None => (
            add_scaled_pipe,
            backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
                label: Some("dir_subtract_params"),
                contents: bytemuck::bytes_of(&AddScaledParams {
                    n_pixels: n_pixels as u32,
                    scale: -1.0,
                    clear_first: 0,
                    _pad: 0,
                }),
                usage: wgpu::BufferUsages::UNIFORM,
            }),
        ),
    };
    let subtract_bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("dir_subtract_bg"),
        layout: &subtract_pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: subtract_params.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: correction.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 2,
                resource: buf_b.as_entire_binding(),
            },
        ],
    });
    let subtract = DispatchJob {
        _params_buf: subtract_params,
        pipeline: subtract_pipe,
        bg: subtract_bg,
    };

    // ── 4. Final density curve re-interp using density_curves_0 ───────
    let density_pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/density_curve_interp.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    let log_exp_f32: Vec<f32> = dp.log_exposure.iter().map(|&v| v as f32).collect();
    let curves_f32: Vec<f32> = dp
        .density_curves_0
        .iter()
        .flat_map(|r| r.iter().map(|&v| if v.is_nan() { 0.0 } else { v as f32 }))
        .collect();
    let log_exp_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("dir_density_log_exp"),
        contents: bytemuck::cast_slice(&log_exp_f32),
        usage: wgpu::BufferUsages::STORAGE,
    });
    let curves_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("dir_density_curves_0"),
        contents: bytemuck::cast_slice(&curves_f32),
        usage: wgpu::BufferUsages::STORAGE,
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
    let density_params = DensityParams {
        width,
        height,
        k: dp.log_exposure.len() as u32,
        uniform_grid: if is_uniform(dp.log_exposure) { 1 } else { 0 },
        gamma_inv: [1.0; 3],
        _pad: 0.0,
    };
    let density_params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("dir_density_params"),
        contents: bytemuck::bytes_of(&density_params),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let density_bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("dir_density_bg"),
        layout: &density_pipe.layout,
        entries: &[
            wgpu::BindGroupEntry {
                binding: 0,
                resource: density_params_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 1,
                resource: buf_b.as_entire_binding(),
            }, // input: corrected log_raw
            wgpu::BindGroupEntry {
                binding: 2,
                resource: log_exp_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 3,
                resource: curves_buf.as_entire_binding(),
            },
            wgpu::BindGroupEntry {
                binding: 4,
                resource: buf_a.as_entire_binding(),
            }, // output: corrected density_cmy
        ],
    });
    // Keep log_exp_buf / curves_buf alive via the DispatchJob's
    // _params_buf isn't ideal — pack them into the state instead.
    let density_curve_0 = DispatchJob {
        _params_buf: density_params_buf,
        pipeline: density_pipe,
        bg: density_bg,
    };

    // The two storage buffers (log_exp, curves) need to outlive the
    // encoder. Stuff them somewhere — extend DirState with a small
    // owner Vec.
    DirState {
        _buf_correction: buf_correction,
        _buf_diffused: buf_diffused,
        matmul,
        blurs,
        subtract,
        density_curve_0,
        _owned: vec![log_exp_buf, curves_buf],
    }
}

/// A Langmuir term as `dir_matmul.wgsl` and `dir_receiver_subtract.wgsl`
/// read it: `k`, `x_ref` and the per-channel on/off flag, each a vec4.
/// Linear channels get `k = 1` so the unused saturated value stays finite.
#[repr(C)]
#[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
struct LangmuirUniform {
    pub(super) k: [f32; 4],
    pub(super) x_ref: [f32; 4],
    pub(super) saturating: [u32; 4],
}

impl LangmuirUniform {
    pub(super) fn new(langmuir: Option<&crate::LangmuirGpuParams>) -> Self {
        let mut u = Self { k: [1.0; 4], x_ref: [0.0; 4], saturating: [0; 4] };
        if let Some(l) = langmuir {
            for c in 0..3 {
                if l.saturating[c] {
                    u.k[c] = l.k[c];
                    u.x_ref[c] = l.x_ref[c];
                    u.saturating[c] = 1;
                }
            }
        }
        u
    }
}

impl DirState {
    pub(super) fn encode_passes(&self, encoder: &mut wgpu::CommandEncoder, n_pixels: u32) {
        let dispatch_linear = |enc: &mut wgpu::CommandEncoder, job: &DispatchJob| {
            let mut pass = enc.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("dir_linear"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&job.pipeline.pipeline);
            pass.set_bind_group(0, &job.bg, &[]);
            dispatch_linear(&mut pass, n_pixels, job.pipeline.workgroup_size);
        };

        dispatch_linear(encoder, &self.matmul); // buf_a → S0
        for blur in &self.blurs {
            blur.encode(encoder); // S0 → S1
        }
        dispatch_linear(encoder, &self.subtract); // buf_b -= correction
        dispatch_linear(encoder, &self.density_curve_0); // buf_b → buf_a (corrected)
    }
}
