//! The diffusion filters, convolved through an FFT.

use super::*;

/// Smallest n ≥ `target` whose only prime factors are 2, 3 and 5 (the
/// radices `fft_stage.wgsl` implements).
pub(super) fn fft_size(target: u32) -> u32 {
    let mut n = target.max(1);
    loop {
        let mut m = n;
        for p in [2, 3, 5] {
            while m % p == 0 {
                m /= p;
            }
        }
        if m == 1 {
            return n;
        }
        n += 1;
    }
}

/// Radices for an n-point Stockham FFT, 4 first.
pub(super) fn fft_radices(mut n: u32) -> Vec<u32> {
    let mut out = Vec::new();
    for p in [4, 2, 3, 5] {
        while n % p == 0 {
            out.push(p);
            n /= p;
        }
    }
    assert_eq!(n, 1, "FFT length must be 2·3·5-smooth");
    out
}

/// A 2D complex FFT over an `n1 × n2` grid held in one of two ping-pong
/// buffers: rows (length n2) then columns (length n1), all stages
/// pre-built. [`Self::encode`] returns which buffer holds the result.
struct Fft2d {
    /// (pipeline bind group, workgroups) per stage; `from_a` stages read A.
    stages: Vec<(wgpu::BindGroup, (u32, u32), bool)>,
    pub(super) pipeline: CachedPipelineRef,
    pub(super) _owned: Vec<wgpu::Buffer>,
}

impl Fft2d {
    /// Stages for a transform starting in A (`start_in_a`) or B.
    #[allow(clippy::too_many_arguments)]
    pub(super) fn new(
        device: &wgpu::Device,
        backend: &WgpuBackend,
        n1: u32,
        n2: u32,
        a: &wgpu::Buffer,
        b: &wgpu::Buffer,
        tw1: &wgpu::Buffer,
        tw2: &wgpu::Buffer,
        inverse: bool,
        start_in_a: bool,
    ) -> Self {
        let pipeline = backend.cached_pipeline(
            include_str!("../../../spektrafilm-shaders/wgsl/fft_stage.wgsl"),
            &[
                wgpu::BufferBindingType::Uniform,
                wgpu::BufferBindingType::Storage { read_only: true },
                wgpu::BufferBindingType::Storage { read_only: false },
                wgpu::BufferBindingType::Storage { read_only: true },
            ],
        );
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct Params {
            n: u32,
            radix: u32,
            ns: u32,
            lines: u32,
            elem_stride: u32,
            line_stride: u32,
            inverse: u32,
            line_fastest: u32,
        }
        let mut stages = Vec::new();
        let mut owned = Vec::new();
        let mut in_a = start_in_a;
        // Rows: n2-point transforms, n1 lines. Columns: n1-point, n2 lines.
        for (n, lines, elem_stride, line_stride, line_fastest, tw) in
            [(n2, n1, 1u32, n2, 0u32, tw2), (n1, n2, n2, 1u32, 1u32, tw1)]
        {
            let mut ns = 1;
            for radix in fft_radices(n) {
                let params = Params { n, radix, ns, lines, elem_stride, line_stride, inverse: inverse as u32, line_fastest };
                let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
                    label: Some("fft_stage_params"),
                    contents: bytemuck::bytes_of(&params),
                    usage: wgpu::BufferUsages::UNIFORM,
                });
                let (src, dst) = if in_a { (a, b) } else { (b, a) };
                let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
                    label: Some("fft_stage_bg"),
                    layout: &pipeline.layout,
                    entries: &[
                        wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() },
                        wgpu::BindGroupEntry { binding: 1, resource: src.as_entire_binding() },
                        wgpu::BindGroupEntry { binding: 2, resource: dst.as_entire_binding() },
                        wgpu::BindGroupEntry { binding: 3, resource: tw.as_entire_binding() },
                    ],
                });
                stages.push((bg, linear_dispatch_grid((n / radix) * lines, pipeline.workgroup_size), in_a));
                owned.push(params_buf);
                in_a = !in_a;
                ns *= radix;
            }
        }
        Self { stages, pipeline, _owned: owned }
    }

    /// Encodes the stages; true if the result is in A.
    pub(super) fn encode(&self, encoder: &mut wgpu::CommandEncoder) -> bool {
        for (bg, (x, y), _) in &self.stages {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor { label: Some("fft_stage"), timestamp_writes: None });
            pass.set_pipeline(&self.pipeline.pipeline);
            pass.set_bind_group(0, bg, &[]);
            pass.dispatch_workgroups(*x, *y, 1);
        }
        // The last stage read from `from_a` and wrote the other buffer.
        !self.stages.last().map_or(false, |s| s.2)
    }
}

/// Pre-built diffusion-filter passes (camera or enlarger) for the resident
/// chain, in place on `buf_b`. Reproduces `apply_diffusion_filter_um`: each
/// channel is reflect-padded by the PSF radius r, convolved with the exact
/// exponential PSF (normalized to unit sum over its (2r+1)² square) by FFT,
/// cropped, and mixed `(1 − p_s)·x + p_s·blurred`. The FFT runs in f32 on an
/// n1 × n2 grid (2·3·5-smooth, ≥ h + 2r by ≥ w + 2r), so the circular
/// convolution equals the linear one on the output window. An earlier
/// version blurred a copy downsampled by up to 10× with three Gaussians per
/// exponential (worst pixel ΔE00 7–16 against the reference).
pub(super) struct DiffusionState {
    /// Per channel: PSF fill, kernel FFT, spectrum, pad, image FFT,
    /// multiply, inverse FFT, extract. Built for the buffer each lands in.
    pub(super) channels: Vec<DiffusionChannel>,
    pub(super) pipeline: CachedPipelineRef,
    n_full: u32,
    buf_mix: wgpu::Buffer,
    pub(super) _owned: Vec<wgpu::Buffer>,
}

pub(super) struct DiffusionChannel {
    pub(super) psf: (wgpu::BindGroup, (u32, u32)),
    kernel_fft: Fft2d,
    kspec: (wgpu::BindGroup, (u32, u32)),
    pad: (wgpu::BindGroup, (u32, u32)),
    image_fft: Fft2d,
    pub(super) mul: (wgpu::BindGroup, (u32, u32)),
    inverse_fft: Fft2d,
    extract: (wgpu::BindGroup, (u32, u32)),
}

/// Discrete 2D exponential's mass relative to its continuum integral.
/// Reducing lambda without this correction overweights subpixel cores:
/// their central sample stays 1 while a broad component loses k² samples.
pub(super) fn exponential_sampling_moments(lambda: f64) -> (f64, f64) {
    if lambda >= 8.0 {
        // Poisson summation: first lattice correction, residual O(lambda^-5).
        // Broad components have negligible response at the pixel Nyquist.
        return (1.0 + 0.036414 / lambda.powi(3), 0.0);
    }
    let r = (20.0 * lambda).ceil() as i32;
    let (mut sum, mut nyquist) = (0.0, 0.0);
    for y in -r..=r {
        for x in -r..=r {
            let v = (-((x * x + y * y) as f64).sqrt() / lambda).exp();
            sum += v;
            nyquist += if x % 2 == 0 { v } else { -v };
        }
    }
    (sum / (2.0 * std::f64::consts::PI * lambda * lambda), nyquist)
}

#[allow(clippy::too_many_arguments)]
pub(super) fn build_diffusion_state(
    device: &wgpu::Device,
    plan: &crate::DiffusionGpuPlan,
    width: u32,
    height: u32,
    buf_b: &wgpu::Buffer,
    scratch: &[wgpu::Buffer],
    grid: &mut dyn FnMut(&str, u64) -> wgpu::Buffer,
    backend: &WgpuBackend,
) -> DiffusionState {
    let psf = &plan.psf;
    let (full_w, full_h) = (width, height);
    // Its grid two complex planes and a real one: 20 bytes a cell. Past the
    // backend's budget, the image is shrunk k times for the convolution and
    // the glow drawn back at full size (fft_conv.wgsl's modes 5 and 6).
    let size_at = |k: u32| {
        let (w, h) = (full_w.div_ceil(k), full_h.div_ceil(k));
        let r = psf.radius.div_ceil(k).min(w.min(h).saturating_sub(1));
        (w, h, r, fft_size(h + 2 * r), fft_size(w + 2 * r))
    };
    let budget = backend.diffusion_grid_budget.load(std::sync::atomic::Ordering::Relaxed);
    let fits = |k: u32| {
        let (.., n1, n2) = size_at(k);
        budget == 0 || n1 as u64 * n2 as u64 * 20 <= budget
    };
    let k = (1..=16).find(|&k| fits(k)).unwrap_or(16);
    let (width, height, r, n1, n2) = size_at(k);
    let n_grid = n1 as u64 * n2 as u64;
    let buf_mix = scratch[0].clone();
    // The FFT grids, several times the image, from the render's pooled
    // buffers (`grid`): iOS Safari holds a destroyed buffer's memory until
    // the garbage collector takes it, so new ones each render added up until
    // the tab was killed.
    let grid_a = grid("diffusion_fft_a", n_grid * 8);
    let grid_b = grid("diffusion_fft_b", n_grid * 8);
    let kspec = grid("diffusion_kspec", n_grid * 4);
    // exp(−2πi·m/n), m < n, in f64 then rounded.
    let twiddles = |n: u32| -> Vec<f32> {
        (0..n)
            .flat_map(|m| {
                let a = -2.0 * std::f64::consts::PI * m as f64 / n as f64;
                [a.cos() as f32, a.sin() as f32]
            })
            .collect()
    };
    let storage = |label: &str, data: &[f32]| {
        backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some(label),
            contents: bytemuck::cast_slice(data),
            usage: wgpu::BufferUsages::STORAGE,
        })
    };
    let tw1 = storage("diffusion_tw1", &twiddles(n1));
    let tw2 = storage("diffusion_tw2", &twiddles(n2));
    // Decay lengths in grid pixels. Preserve each component's discrete
    // mass when reducing, rather than overweighting the subpixel cores.
    let mut comps = vec![0.0f32; 3 * 16 * 2];
    let mut masses = std::collections::HashMap::new();
    let mut moments = |lambda: f64| *masses.entry(lambda.to_bits()).or_insert_with(|| exponential_sampling_moments(lambda));
    let mut detail = [0.0f32; 3];
    for c in 0..3 {
        assert!(psf.components[c].len() <= 16, "diffusion PSF has more than 16 exponentials");
        let (mut total_mass, mut nyquist_mass) = (0.0, 0.0);
        for (i, &(lambda, amp)) in psf.components[c].iter().enumerate() {
            let reduced = lambda / k as f64;
            let correction = if k > 1 {
                let (mass, nyquist) = moments(lambda);
                total_mass += amp * mass * 2.0 * std::f64::consts::PI * lambda * lambda;
                nyquist_mass += amp * nyquist;
                mass / moments(reduced).0
            } else { 1.0 };
            comps[(c * 16 + i) * 2] = reduced as f32;
            comps[(c * 16 + i) * 2 + 1] = (amp * correction) as f32;
        }
        if total_mass > 0.0 {
            detail[c] = (nyquist_mass / total_mass).clamp(0.0, 1.0) as f32;
        }
    }
    let comps_buf = storage("diffusion_psf_components", &comps);

    let pipeline = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/fft_conv.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: false },
            wgpu::BufferBindingType::Storage { read_only: false },
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
            wgpu::BufferBindingType::Storage { read_only: true },
        ],
    );
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct Params {
        mode: u32,
        n1: u32,
        n2: u32,
        h: u32,
        w: u32,
        r: u32,
        channel: u32,
        n_comp: u32,
        p_s: f32,
        k: u32,
        full_h: u32,
        full_w: u32,
        detail: f32,
        _pad: [f32; 3],
    }
    let mut owned = vec![grid_a.clone(), grid_b.clone(), kspec.clone(), tw1.clone(), tw2.clone(), comps_buf.clone()];
    let mut job = |mode: u32, channel: u32, grid: &wgpu::Buffer| {
        let params = Params {
            mode,
            n1,
            n2,
            h: height,
            w: width,
            r,
            channel,
            n_comp: psf.components[channel as usize].len() as u32,
            p_s: plan.p_s,
            k,
            full_h,
            full_w,
            detail: detail[channel as usize],
            _pad: [0.0; 3],
        };
        let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("diffusion_fft_conv_params"),
            contents: bytemuck::bytes_of(&params),
            usage: wgpu::BufferUsages::UNIFORM,
        });
        let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("diffusion_fft_conv_bg"),
            layout: &pipeline.layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 1, resource: grid.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 2, resource: kspec.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 3, resource: buf_b.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 4, resource: buf_mix.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 5, resource: comps_buf.as_entire_binding() },
            ],
        });
        owned.push(params_buf);
        let threads = match mode {
            4 => width * height,
            6 => full_w * full_h,
            _ => n_grid as u32,
        };
        (bg, linear_dispatch_grid(threads, pipeline.workgroup_size))
    };
    let grid = |in_a: bool| if in_a { &grid_a } else { &grid_b };
    let mut channels = Vec::new();
    for c in 0..3u32 {
        // Each FFT starts in A; where its result lands is fixed by the
        // number of stages.
        let kernel_fft = Fft2d::new(device, backend, n1, n2, &grid_a, &grid_b, &tw1, &tw2, false, true);
        let k_in_a = kernel_fft.stages.len() % 2 == 0;
        let image_fft = Fft2d::new(device, backend, n1, n2, &grid_a, &grid_b, &tw1, &tw2, false, true);
        let x_in_a = image_fft.stages.len() % 2 == 0;
        let inverse_fft = Fft2d::new(device, backend, n1, n2, &grid_a, &grid_b, &tw1, &tw2, true, x_in_a);
        let y_in_a = x_in_a == (inverse_fft.stages.len() % 2 == 0);
        channels.push(DiffusionChannel {
            psf: job(0, c, &grid_a),
            kernel_fft,
            kspec: job(1, c, grid(k_in_a)),
            pad: job(if k > 1 { 5 } else { 2 }, c, &grid_a),
            image_fft,
            mul: job(3, c, grid(x_in_a)),
            inverse_fft,
            extract: job(if k > 1 { 6 } else { 4 }, c, grid(y_in_a)),
        });
    }
    DiffusionState {
        channels,
        pipeline,
        n_full: full_w * full_h,
        buf_mix,
        _owned: owned,
    }
}

impl DiffusionState {
    /// Encode the diffusion onto `buf_b` (in place: result copied back).
    pub(super) fn encode_passes(&self, encoder: &mut wgpu::CommandEncoder, buf_b: &wgpu::Buffer) {
        let run = |encoder: &mut wgpu::CommandEncoder, job: &(wgpu::BindGroup, (u32, u32))| {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor { label: Some("diffusion_fft_conv"), timestamp_writes: None });
            pass.set_pipeline(&self.pipeline.pipeline);
            pass.set_bind_group(0, &job.0, &[]);
            pass.dispatch_workgroups(job.1 .0, job.1 .1, 1);
        };
        for ch in &self.channels {
            run(encoder, &ch.psf);
            ch.kernel_fft.encode(encoder);
            run(encoder, &ch.kspec);
            run(encoder, &ch.pad);
            ch.image_fft.encode(encoder);
            run(encoder, &ch.mul);
            ch.inverse_fft.encode(encoder);
            run(encoder, &ch.extract);
        }
        encoder.copy_buffer_to_buffer(&self.buf_mix, 0, buf_b, 0, (self.n_full as u64) * 3 * 4);
    }
}
