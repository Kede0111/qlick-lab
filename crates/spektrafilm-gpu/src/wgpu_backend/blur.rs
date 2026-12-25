//! Gaussian and exponential blurs matching the reference: recursive for wide sigmas, a kernel for narrow ones.

use super::*;

/// One dispatch of a [`RefBlur`].
pub(super) struct RefBlurPass {
    pub(super) _params_buf: wgpu::Buffer,
    _kernel_buf: Option<wgpu::Buffer>,
    pub(super) pipeline: CachedPipelineRef,
    pub(super) bg: wgpu::BindGroup,
    pub(super) workgroups: (u32, u32),
}

/// Per-channel separable Gaussian that reproduces the CPU reference
/// `spektrafilm_math::gaussian::gaussian_blur_channel`: FIR with
/// `radius = int(3σ + 0.5)` below σ = 3, Young–van Vliet IIR from σ = 3 on.
/// Writes `out[c] = scale[c] * blur(src[c], σ[c])`, or adds it to `out` when
/// `accumulate` is set. `mid` must differ from `src` and `out`; `out` may be
/// `src` (an in-place blur), since each dispatch binds only the buffers it
/// uses and every pass reads `src` before the last one writes `out`.
pub(super) struct RefBlur {
    pub(super) passes: Vec<RefBlurPass>,
}

/// Amplitude and σ/λ ratio of the three Gaussians that approximate an
/// exponential PSF. Same table as `exponential_filter_channel` (Python
/// `_EXPONENTIAL_GAUSSIAN_FITS[3]`).
const EXPONENTIAL_GAUSSIAN_FIT: [(f64, f64); 3] = [(0.1633, 0.5360), (0.6496, 1.5236), (0.1870, 2.7684)];

#[allow(clippy::too_many_arguments)]
pub(super) fn build_ref_blur(
    device: &wgpu::Device,
    backend: &WgpuBackend,
    width: u32,
    height: u32,
    src: &wgpu::Buffer,
    mid: &wgpu::Buffer,
    out: &wgpu::Buffer,
    sigma: [f32; 3],
    scale: [f32; 3],
    accumulate: bool,
    label: &str,
) -> RefBlur {
    build_ref_blur_channels(device, backend, width, height, src, mid, out, sigma, scale, accumulate, [true; 3], label)
}

/// [`build_ref_blur`] for the channels set in `active` only; the others are
/// left as they are in `out`.
#[allow(clippy::too_many_arguments)]
pub(super) fn build_ref_blur_channels(
    device: &wgpu::Device,
    backend: &WgpuBackend,
    width: u32,
    height: u32,
    src: &wgpu::Buffer,
    mid: &wgpu::Buffer,
    out: &wgpu::Buffer,
    sigma: [f32; 3],
    scale: [f32; 3],
    accumulate: bool,
    active: [bool; 3],
    label: &str,
) -> RefBlur {
    let fir_layout = [
        wgpu::BufferBindingType::Uniform,
        wgpu::BufferBindingType::Storage { read_only: true },
        wgpu::BufferBindingType::Storage { read_only: true },
        wgpu::BufferBindingType::Storage { read_only: false },
    ];
    // Separate shaders per direction, so the row pass reserves only the
    // workgroup memory it needs.
    let fir_rows_pipe = backend.cached_pipeline(include_str!("../../../spektrafilm-shaders/wgsl/ref_blur_fir_rows.wgsl"), &fir_layout);
    let fir_cols_pipe = backend.cached_pipeline(include_str!("../../../spektrafilm-shaders/wgsl/ref_blur_fir_cols.wgsl"), &fir_layout);
    let iir_layout = [
        wgpu::BufferBindingType::Uniform,
        wgpu::BufferBindingType::Storage { read_only: true },
        wgpu::BufferBindingType::Storage { read_only: false },
        wgpu::BufferBindingType::Storage { read_only: false },
    ];
    // Rows: segmented (ref_blur_iir_rows.wgsl). Columns: one invocation per
    // channel of a column.
    let iir_rows_pipe = backend.cached_pipeline(include_str!("../../../spektrafilm-shaders/wgsl/ref_blur_iir_rows.wgsl"), &iir_layout);
    let iir_cols_pipe = backend.cached_pipeline(include_str!("../../../spektrafilm-shaders/wgsl/ref_blur_iir_cols.wgsl"), &iir_layout);
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct FirParams {
        width: u32,
        height: u32,
        accumulate: u32,
        radius: u32,
        mask: [u32; 4],
        scale: [f32; 4],
    }
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct IirParams {
        width: u32,
        height: u32,
        vertical: u32,
        accumulate: u32,
        mask: [u32; 4],
        scale: [f32; 4],
        g1: [f32; 4],
        g2: [f32; 4],
        c2: [f32; 4],
    }
    // Channels at σ ≥ 3 share one IIR job (one thread per line filters all of
    // them); the rest share one FIR job per direction.
    let mut iir = IirParams {
        width,
        height,
        vertical: 0,
        accumulate: accumulate as u32,
        mask: [0; 4],
        scale: [scale[0], scale[1], scale[2], 0.0],
        g1: [0.0; 4],
        g2: [0.0; 4],
        c2: [0.0; 4],
    };
    let mut passes = Vec::with_capacity(4);
    // Channels below σ = 3 share one FIR job per direction, each with its
    // own kernel (`fir_kernels`, padded to the largest radius below).
    let mut fir = FirParams {
        width,
        height,
        accumulate: 0,
        radius: 0,
        mask: [0; 4],
        scale: [1.0; 4],
    };
    let mut fir_kernels: [Vec<f32>; 3] = Default::default();
    for c in 0..3u32 {
        if !active[c as usize] {
            continue;
        }
        let s = sigma[c as usize] as f64;
        if s < 3.0 {
            // Same kernel as `make_gaussian_kernel`, built in f64.
            // σ ≤ 0 is the identity (the CPU's `gaussian_blur_channel`
            // copies), so one channel can stay unblurred among others.
            let radius = if s > 0.0 { (3.0 * s + 0.5) as u32 } else { 0 };
            let s2 = 2.0 * s * s;
            let kernel: Vec<f64> = (0..=2 * radius)
                .map(|i| {
                    let x = i as f64 - radius as f64;
                    if s > 0.0 { (-x * x / s2).exp() } else { 1.0 }
                })
                .collect();
            let sum: f64 = kernel.iter().sum();
            let ci = c as usize;
            fir.mask[ci] = 1;
            fir.radius = fir.radius.max(radius);
            fir.scale[ci] = scale[ci];
            fir_kernels[ci] = kernel.iter().map(|v| (v / sum) as f32).collect();
        } else {
            // The same filter as `iir_blur_1d`, factored into a first- and a
            // second-order section (see `IirCascade`).
            let k = IirCascade::young_van_vliet(s);
            let ci = c as usize;
            iir.mask[ci] = 1;
            iir.g1[ci] = k.g1 as f32;
            iir.g2[ci] = k.g2 as f32;
            iir.c2[ci] = k.c2 as f32;
        }
    }
    if fir.mask.iter().any(|&m| m != 0) {
        // Rows of 2·r_max + 1 taps, each kernel centred, zeros around it.
        let taps = 2 * fir.radius as usize + 1;
        let mut padded = vec![0.0f32; 3 * taps];
        for (c, k) in fir_kernels.iter().enumerate() {
            let start = c * taps + (taps - k.len()) / 2;
            padded[start..start + k.len()].copy_from_slice(k);
        }
        let kernel_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some(&format!("{label}_fir_kernels")),
            contents: bytemuck::cast_slice(&padded),
            usage: wgpu::BufferUsages::STORAGE,
        });
        for vertical in [0u32, 1] {
            let (input, output) = if vertical == 0 { (src, mid) } else { (mid, out) };
            let params = FirParams {
                accumulate: if vertical == 0 { 0 } else { accumulate as u32 },
                scale: if vertical == 0 { [1.0; 4] } else { fir.scale },
                ..fir
            };
            let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
                label: Some(&format!("{label}_fir_params_{vertical}")),
                contents: bytemuck::bytes_of(&params),
                usage: wgpu::BufferUsages::UNIFORM,
            });
            let pipeline = if vertical == 0 { &fir_rows_pipe } else { &fir_cols_pipe };
            let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some(&format!("{label}_fir_bg_{vertical}")),
                layout: &pipeline.layout,
                entries: &[
                    wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 1, resource: input.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 2, resource: kernel_buf.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 3, resource: output.as_entire_binding() },
                ],
            });
            // 256-pixel row segments (numbered row by row, wrapped into
            // y), or 16 × 32 blocks.
            let workgroups = if vertical == 0 {
                linear_dispatch_grid(width.div_ceil(256) * height, 1)
            } else {
                (width.div_ceil(16), height.div_ceil(32))
            };
            passes.push(RefBlurPass {
                _params_buf: params_buf,
                _kernel_buf: Some(kernel_buf.clone()),
                pipeline: pipeline.clone(),
                bg,
                workgroups,
            });
        }
    }
    if iir.mask.iter().any(|&m| m != 0) {
        // The row passes read src and write mid; the column pass filters mid
        // and writes out. The column pass binds a placeholder for src, so out
        // may alias src.
        let placeholder = backend.transient(device.create_buffer(&wgpu::BufferDescriptor {
            label: Some(&format!("{label}_iir_unused")),
            size: 16,
            usage: wgpu::BufferUsages::STORAGE,
            mapped_at_creation: false,
        }));
        // Rows: six dispatches of the segmented recursion (zero-state runs,
        // scan over segments, final runs; forward then backward).
        let segments = width.div_ceil(IIR_ROW_SEGMENT).clamp(1, 64);
        let seg_len = width.div_ceil(segments);
        let segments = width.div_ceil(seg_len);
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct RowParams {
            width: u32,
            height: u32,
            segments: u32,
            seg_len: u32,
            mode: u32,
            _pad: [u32; 3],
            mask: [u32; 4],
            g1: [f32; 4],
            g2: [f32; 4],
            c2: [f32; 4],
            a: [[f32; 4]; 9],
        }
        let mut a = [[0.0f32; 4]; 9];
        for c in 0..3 {
            if iir.mask[c] != 0 {
                let m = iir_step_matrix(iir.g1[c], iir.g2[c], iir.c2[c]);
                let p = mat3_pow(m, seg_len);
                for r in 0..3 {
                    a[3 * c + r] = [p[r][0] as f32, p[r][1] as f32, p[r][2] as f32, 0.0];
                }
            }
        }
        let state_buf = backend.transient(device.create_buffer(&wgpu::BufferDescriptor {
            label: Some(&format!("{label}_iir_row_state")),
            size: (height as u64) * (segments as u64) * 9 * 4,
            usage: wgpu::BufferUsages::STORAGE,
            mapped_at_creation: false,
        }));
        for mode in 0..6u32 {
            let params = RowParams {
                width,
                height,
                segments,
                seg_len,
                mode,
                _pad: [0; 3],
                mask: iir.mask,
                g1: iir.g1,
                g2: iir.g2,
                c2: iir.c2,
                a,
            };
            let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
                label: Some(&format!("{label}_iir_row_params_{mode}")),
                contents: bytemuck::bytes_of(&params),
                usage: wgpu::BufferUsages::UNIFORM,
            });
            let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
                label: Some(&format!("{label}_iir_row_bg_{mode}")),
                layout: &iir_rows_pipe.layout,
                entries: &[
                    wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 1, resource: src.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 2, resource: mid.as_entire_binding() },
                    wgpu::BindGroupEntry { binding: 3, resource: state_buf.as_entire_binding() },
                ],
            });
            // Phase 1: one invocation per row and channel; phases 0 and 2:
            // one workgroup per segment of 32 rows.
            let workgroups = if mode % 3 == 1 {
                linear_dispatch_grid(3 * height, 96)
            } else {
                linear_dispatch_grid(segments * height.div_ceil(32), 1)
            };
            passes.push(RefBlurPass {
                _params_buf: params_buf,
                _kernel_buf: Some(state_buf.clone()),
                pipeline: iir_rows_pipe.clone(),
                bg,
                workgroups,
            });
        }
        // Columns: mid filtered in place, written to out.
        let params = IirParams { vertical: 1, ..iir };
        let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some(&format!("{label}_iir_params_1")),
            contents: bytemuck::bytes_of(&params),
            usage: wgpu::BufferUsages::UNIFORM,
        });
        let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some(&format!("{label}_iir_bg_1")),
            layout: &iir_cols_pipe.layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 1, resource: placeholder.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 2, resource: mid.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 3, resource: out.as_entire_binding() },
            ],
        });
        passes.push(RefBlurPass {
            _params_buf: params_buf,
            _kernel_buf: Some(placeholder.clone()),
            pipeline: iir_cols_pipe.clone(),
            bg,
            workgroups: linear_dispatch_grid(3 * width, iir_cols_pipe.workgroup_size),
        });
    }
    RefBlur { passes }
}

/// The third-order Young–van Vliet recursion of `iir_blur_1d`,
/// `w = a·x + b1·w₁ + b2·w₂ + b3·w₃`, factored into a first-order section
/// (its real pole p) and a second-order section (its complex pole pair),
/// each normalized to unit DC gain:
///
/// ```text
/// u  = u₁ + g1·(x − u₁)                       g1 = 1 − p
/// d  = −c2·d₁ + g2·(u − y₁),  y = y₁ + d      g2 = 1 − c1 − c2
/// ```
///
/// The direct form is ill-conditioned in f32: its poles crowd towards 1 as σ
/// grows (a = 1 − Σb is 1.3e-6 at σ = 150), so each step's rounding error is
/// amplified by up to 1/a. In a numpy simulation on image rows its f32 error
/// relative to f64 was 4e-3 at σ = 20 and 0.3 at σ = 150; the cascade stays
/// at 7e-6 for every σ. With every state set to the first sample, the cascade
/// starts exactly like the CPU's direct form does with w₁ = w₂ = w₃ = x₀.
#[derive(Clone, Copy, Debug)]
pub(super) struct IirCascade {
    pub(super) g1: f64,
    pub(super) g2: f64,
    pub(super) c2: f64,
    /// For tests: the second section's other coefficient and the real pole.
    #[cfg_attr(not(test), allow(dead_code))]
    pub(super) c1: f64,
    #[cfg_attr(not(test), allow(dead_code))]
    pub(super) p: f64,
}

impl IirCascade {
    /// Coefficients for σ ≥ 3, from the same b's as `iir_blur_1d`, in f64.
    pub(super) fn young_van_vliet(sigma: f64) -> Self {
        let (b1, b2, b3) = young_van_vliet_b(sigma);
        // f(z) = z³ − b1·z² − b2·z − b3 has f(0) = −b3 < 0 and
        // f(1) = 1 − Σb = a > 0, and its one real root lies in between.
        let f = |z: f64| ((z - b1) * z - b2) * z - b3;
        let (mut lo, mut hi) = (0.0f64, 1.0f64);
        for _ in 0..200 {
            let mid = 0.5 * (lo + hi);
            if f(mid) < 0.0 { lo = mid } else { hi = mid }
        }
        let p = 0.5 * (lo + hi);
        // (z − p)(z² − c1·z − c2) = z³ − b1·z² − b2·z − b3
        let c1 = b1 - p;
        let c2 = -b3 / p;
        assert!(c1 * c1 + 4.0 * c2 < 0.0, "σ = {sigma}: expected one real pole and a complex pair");
        Self { g1: 1.0 - p, g2: 1.0 - c1 - c2, c2, c1, p }
    }
}

/// b1, b2, b3 of `iir_blur_1d` (σ ≥ 2.5 branch), in f64.
pub(super) fn young_van_vliet_b(sigma: f64) -> (f64, f64, f64) {
    let q = 0.98711 * sigma - 0.96330;
    let (q2, q3) = (q * q, q * q * q);
    let b0 = 1.57825 + 2.44413 * q + 1.4281 * q2 + 0.422205 * q3;
    (
        (2.44413 * q + 2.85619 * q2 + 1.26661 * q3) / b0,
        -(1.4281 * q2 + 1.26661 * q3) / b0,
        (0.422205 * q3) / b0,
    )
}

/// Target samples per segment of the segmented row recursion.
const IIR_ROW_SEGMENT: u32 = 256;

/// One step of the cascade recursion as a matrix on the state (u, y, d)
/// without the input term, in f64 for the f32 coefficients the shader uses:
/// u' = (1−g1)·u, d' = g2·u' − g2·y − c2·d, y' = y + d'.
fn iir_step_matrix(g1: f32, g2: f32, c2: f32) -> [[f64; 3]; 3] {
    let (g1, g2, c2) = (g1 as f64, g2 as f64, c2 as f64);
    [
        [1.0 - g1, 0.0, 0.0],
        [g2 * (1.0 - g1), 1.0 - g2, -c2],
        [g2 * (1.0 - g1), -g2, -c2],
    ]
}

fn mat3_pow(m: [[f64; 3]; 3], mut e: u32) -> [[f64; 3]; 3] {
    let mul = |a: [[f64; 3]; 3], b: [[f64; 3]; 3]| {
        std::array::from_fn(|i| std::array::from_fn(|j| (0..3).map(|k| a[i][k] * b[k][j]).sum()))
    };
    let mut result = [[1.0, 0.0, 0.0], [0.0, 1.0, 0.0], [0.0, 0.0, 1.0]];
    let mut base = m;
    while e > 0 {
        if e & 1 == 1 {
            result = mul(result, base);
        }
        base = mul(base, base);
        e >>= 1;
    }
    result
}

/// Blurs for `scale · exponential_filter(src, λ)` per channel: the three
/// Gaussians of [`EXPONENTIAL_GAUSSIAN_FIT`] accumulated into `out`.
#[allow(clippy::too_many_arguments)]
pub(super) fn build_ref_exponential_blur(
    device: &wgpu::Device,
    backend: &WgpuBackend,
    width: u32,
    height: u32,
    src: &wgpu::Buffer,
    mid: &wgpu::Buffer,
    out: &wgpu::Buffer,
    lambda: [f32; 3],
    scale: [f32; 3],
    accumulate: bool,
    label: &str,
) -> Vec<RefBlur> {
    EXPONENTIAL_GAUSSIAN_FIT
        .iter()
        .enumerate()
        .map(|(k, &(amp, ratio))| {
            let sigma = lambda.map(|l| (ratio * l as f64) as f32);
            let s = [0, 1, 2].map(|c| (amp * scale[c] as f64) as f32);
            build_ref_blur(
                device,
                backend,
                width,
                height,
                src,
                mid,
                out,
                sigma,
                s,
                accumulate || k > 0,
                &format!("{label}_exp{k}"),
            )
        })
        .collect()
}

impl RefBlur {
    pub(super) fn encode(&self, encoder: &mut wgpu::CommandEncoder) {
        for p in &self.passes {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("ref_blur"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&p.pipeline.pipeline);
            pass.set_bind_group(0, &p.bg, &[]);
            pass.dispatch_workgroups(p.workgroups.0, p.workgroups.1, 1);
        }
    }
}

/// Camera or scanner lens blur, in place on the image buffer. CPU
/// equivalent: `backend.gaussian_blur` (`gaussian_blur_channel` per channel).
pub(super) struct SimpleBlurState {
    pub(super) blur: RefBlur,
}

#[allow(clippy::too_many_arguments)]
pub(super) fn build_simple_blur_state(
    device: &wgpu::Device,
    sigma: f32,
    width: u32,
    height: u32,
    img: &wgpu::Buffer,
    mid: &wgpu::Buffer,
    label: &str,
    backend: &WgpuBackend,
) -> SimpleBlurState {
    SimpleBlurState {
        blur: build_ref_blur(device, backend, width, height, img, mid, img, [sigma; 3], [1.0; 3], false, label),
    }
}

impl SimpleBlurState {
    pub(super) fn encode_passes(&self, encoder: &mut wgpu::CommandEncoder) {
        self.blur.encode(encoder);
    }
}
