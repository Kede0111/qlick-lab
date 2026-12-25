//! Film grain.

use super::*;

/// Pre-built grain passes: upstream experimental's multilayer model.
///
/// CPU equivalent: `spektrafilm_model::grain::apply_grain`. Buffers: `den`
/// (buf_a) holds the density in and out, `layer` (buf_b, free after DIR's
/// final density curve) one sub-layer's draws, `mid` (scratch 0) the blurs'
/// intermediate and `acc` (scratch 1) the sum of the sub-layers. Passes:
///
/// 1. per sub-layer: draw (`grain.wgsl`), then the dye-cloud blur into `acc`
///    (accumulating after the first); without a blur the draw adds itself;
/// 2. micro-structure (`grain_micro.wgsl`), only at very small pixels;
/// 3. the pixel blur `acc` → `layer`;
/// 4. the multiplicative unsharp mask: clamp, blur, combine
///    (`grain_usm.wgsl`), the per-channel sums (`grain_sum_reduce.wgsl`);
/// 5. the renormalization and floor removal into `den` (`grain_finalize.wgsl`).
///
/// The renormalization sums the whole image, as upstream's does.
/// Qlick Lab: what the random draws' shaders name a pixel by (`draw_index` in
/// grain.wgsl, grain_micro.wgsl and glare_gen.wgsl): the image's width, its
/// frame's width, and the image's first pixel in the frame. Without a window
/// the image is the frame, and the name is the pixel's index.
pub(super) fn draw_place(width: u32, window: Option<crate::ChainWindow>) -> [u32; 4] {
    match window {
        Some(crate::ChainWindow { x, y, frame_width }) => [width, frame_width, x, y],
        None => [width, width, 0, 0],
    }
}

pub(super) struct GrainState {
    pub(super) _buffers: Vec<wgpu::Buffer>,
    pub(super) passes: Vec<GrainPass>,
}

pub(super) enum GrainPass {
    /// A per-pixel dispatch over `n` threads at the pipeline's group size.
    Linear(DispatchJob, u32),
    /// One 256-thread workgroup per 2048-value block.
    Blocks(DispatchJob, u32),
    Blur(RefBlur),
}

#[allow(clippy::too_many_arguments)]
pub(super) fn build_grain_state(
    device: &wgpu::Device,
    gp: &crate::GrainGpuParams,
    width: u32,
    height: u32,
    window: Option<crate::ChainWindow>,
    den: &wgpu::Buffer,
    layer_buf: &wgpu::Buffer,
    mid: &wgpu::Buffer,
    acc: &wgpu::Buffer,
    backend: &WgpuBackend,
) -> GrainState {
    let n_pixels = width * height;
    let n_layers = gp.n_layers();
    let n_samples = gp.interp_x.len();
    let storage = |read_only| wgpu::BufferBindingType::Storage { read_only };
    let uniform = wgpu::BufferBindingType::Uniform;
    let job = |pipe: &CachedPipelineRef, label: &str, params: &[u8], buffers: &[&wgpu::Buffer]| {
        let params_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some(label),
            contents: params,
            usage: wgpu::BufferUsages::UNIFORM,
        });
        let mut entries = vec![wgpu::BindGroupEntry { binding: 0, resource: params_buf.as_entire_binding() }];
        for (i, b) in buffers.iter().enumerate() {
            entries.push(wgpu::BindGroupEntry { binding: i as u32 + 1, resource: b.as_entire_binding() });
        }
        let bg = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some(label),
            layout: &pipe.layout,
            entries: &entries,
        });
        DispatchJob { _params_buf: params_buf, pipeline: pipe.clone(), bg }
    };
    let vec4 = |v: [f32; 3]| [v[0], v[1], v[2], 0.0];
    let mut buffers = Vec::new();
    let mut passes = Vec::new();

    // 1. Sub-layers.
    let draw_pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/grain.wgsl"),
        &[uniform, storage(true), storage(true), storage(false)],
    );
    let mut curves: Vec<f32> = Vec::with_capacity(n_samples * (6 + 3 * n_layers));
    curves.extend(gp.interp_x.iter().flatten());
    curves.extend(gp.interp_inv_dx.iter().flatten());
    curves.extend(gp.curves_layers.iter().flatten());
    let curves_buf = backend.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("grain_curves"),
        contents: bytemuck::cast_slice(&curves),
        usage: wgpu::BufferUsages::STORAGE,
    });
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct DrawParams {
        n_pixels: u32,
        n_samples: u32,
        n_layers: u32,
        layer: u32,
        base_seed: u32,
        monochrome: u32,
        accumulate: u32,
        positive: u32,
        place: [u32; 4],
        density_min: [f32; 4],
        density_max: [f32; 4],
        n_particles_per_pixel: [f32; 4],
        grain_uniformity: [f32; 4],
    }
    for l in 0..n_layers {
        let sigma = gp.dye_cloud_sigma_px[l];
        let blurred = sigma.iter().any(|&s| s > 0.0);
        let params = DrawParams {
            n_pixels,
            n_samples: n_samples as u32,
            n_layers: n_layers as u32,
            layer: l as u32,
            base_seed: gp.base_seed,
            monochrome: gp.monochrome as u32,
            accumulate: (!blurred && l > 0) as u32,
            positive: gp.positive as u32,
            place: draw_place(width, window),
            density_min: vec4(gp.density_min_layers[l]),
            density_max: vec4(gp.density_max_layers[l]),
            n_particles_per_pixel: vec4(gp.n_particles_per_pixel[l]),
            grain_uniformity: vec4(gp.grain_uniformity),
        };
        let out = if blurred { layer_buf } else { acc };
        passes.push(GrainPass::Linear(
            job(&draw_pipe, "grain_draw", bytemuck::bytes_of(&params), &[den, &curves_buf, out]),
            n_pixels,
        ));
        if blurred {
            passes.push(GrainPass::Blur(build_ref_blur(
                device, backend, width, height, layer_buf, mid, acc, sigma, [1.0; 3], l > 0, "grain_dye",
            )));
        }
    }
    buffers.push(curves_buf);

    // 2. Micro-structure.
    if let Some([sigma2, blur_px]) = gp.micro_structure {
        let pipe = backend.cached_pipeline(
            include_str!("../../../spektrafilm-shaders/wgsl/grain_micro.wgsl"),
            &[uniform, storage(false), storage(false)],
        );
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct MicroParams {
            n_pixels: u32,
            base_seed: u32,
            mode: u32,
            monochrome: u32,
            sigma2: f32,
            _pad: [u32; 3],
            place: [u32; 4],
        }
        let params = |mode| MicroParams {
            n_pixels,
            base_seed: gp.base_seed,
            mode,
            monochrome: gp.monochrome as u32,
            sigma2,
            _pad: [0; 3],
            place: draw_place(width, window),
        };
        if blur_px > 0.0 {
            passes.push(GrainPass::Linear(job(&pipe, "grain_micro", bytemuck::bytes_of(&params(0)), &[acc, layer_buf]), n_pixels));
            passes.push(GrainPass::Blur(build_ref_blur(
                device, backend, width, height, layer_buf, mid, layer_buf, [blur_px; 3], [1.0; 3], false, "grain_micro",
            )));
            passes.push(GrainPass::Linear(job(&pipe, "grain_micro", bytemuck::bytes_of(&params(1)), &[acc, layer_buf]), n_pixels));
        } else {
            passes.push(GrainPass::Linear(job(&pipe, "grain_micro", bytemuck::bytes_of(&params(2)), &[acc, layer_buf]), n_pixels));
        }
    }

    // 3. Pixel blur.
    let (cur, other) = if gp.blur_px > 0.0 {
        passes.push(GrainPass::Blur(build_ref_blur(
            device, backend, width, height, acc, mid, layer_buf, [gp.blur_px; 3], [1.0; 3], false, "grain",
        )));
        (layer_buf, acc)
    } else {
        (acc, layer_buf)
    };

    // 4. Multiplicative unsharp mask.
    let finalize_pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/grain_finalize.wgsl"),
        &[uniform, storage(true), storage(true), storage(false)],
    );
    #[repr(C)]
    #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
    struct FinalizeParams {
        n_pixels: u32,
        use_ratio: u32,
        luminance: u32,
        _pad: u32,
        density_min: [f32; 4],
    }
    let finalize = |use_ratio: bool, src: &wgpu::Buffer, sums: &wgpu::Buffer| {
        let params = FinalizeParams {
            n_pixels,
            use_ratio: use_ratio as u32,
            luminance: (gp.luminance_only && !gp.monochrome) as u32,
            _pad: 0,
            density_min: vec4(gp.density_min),
        };
        GrainPass::Linear(job(&finalize_pipe, "grain_finalize", bytemuck::bytes_of(&params), &[src, sums, den]), n_pixels)
    };
    if let Some([sigma, amount]) = gp.mult_usm {
        let usm_pipe = backend.cached_pipeline(
            include_str!("../../../spektrafilm-shaders/wgsl/grain_usm.wgsl"),
            &[uniform, storage(false), storage(false)],
        );
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct UsmParams {
            n_pixels: u32,
            mode: u32,
            amount: f32,
            _pad: u32,
        }
        let usm = |mode| UsmParams { n_pixels, mode, amount, _pad: 0 };
        passes.push(GrainPass::Linear(job(&usm_pipe, "grain_usm_clamp", bytemuck::bytes_of(&usm(0)), &[cur, other]), n_pixels));
        passes.push(GrainPass::Blur(build_ref_blur(
            device, backend, width, height, cur, mid, other, [sigma; 3], [1.0; 3], false, "grain_usm",
        )));
        passes.push(GrainPass::Linear(job(&usm_pipe, "grain_usm_combine", bytemuck::bytes_of(&usm(1)), &[cur, other]), n_pixels));

        // Sums of `cur` (before) and `other` (after), level by level.
        let reduce_pipe = backend.cached_pipeline(
            include_str!("../../../spektrafilm-shaders/wgsl/grain_sum_reduce.wgsl"),
            &[uniform, storage(true), storage(true), storage(false)],
        );
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct ReduceParams {
            n_values: u32,
            mode: u32,
            _pad: [u32; 2],
        }
        let mut values = n_pixels;
        let mut level = 0;
        loop {
            let blocks = values.div_ceil(2048).max(1);
            let out = backend.transient(device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(&format!("grain_sums_{level}")),
                size: blocks as u64 * 6 * 4,
                usage: wgpu::BufferUsages::STORAGE,
                mapped_at_creation: false,
            }));
            let params = ReduceParams { n_values: values, mode: (level > 0) as u32, _pad: [0; 2] };
            let reduce = if level == 0 {
                job(&reduce_pipe, "grain_sum_reduce", bytemuck::bytes_of(&params), &[cur, other, &out])
            } else {
                let prev = buffers.last().expect("previous level");
                job(&reduce_pipe, "grain_sum_reduce", bytemuck::bytes_of(&params), &[prev, prev, &out])
            };
            passes.push(GrainPass::Blocks(reduce, blocks));
            buffers.push(out);
            if blocks == 1 {
                break;
            }
            values = blocks;
            level += 1;
        }
        // 5. Renormalize and remove the floor.
        passes.push(finalize(true, other, buffers.last().expect("sums")));
    } else {
        let unused = backend.transient(device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("grain_sums_unused"),
            size: 32,
            usage: wgpu::BufferUsages::STORAGE,
            mapped_at_creation: false,
        }));
        passes.push(finalize(false, cur, &unused));
        buffers.push(unused);
    }

    GrainState { _buffers: buffers, passes }
}

impl GrainState {
    pub(super) fn encode_passes(&self, encoder: &mut wgpu::CommandEncoder) {
        for p in &self.passes {
            match p {
                GrainPass::Blur(b) => b.encode(encoder),
                GrainPass::Linear(job, n) | GrainPass::Blocks(job, n) => {
                    let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                        label: Some("grain"),
                        timestamp_writes: None,
                    });
                    pass.set_pipeline(&job.pipeline.pipeline);
                    pass.set_bind_group(0, &job.bg, &[]);
                    let wg = if matches!(p, GrainPass::Blocks(..)) { 1 } else { job.pipeline.workgroup_size };
                    let (x, y) = linear_dispatch_grid(*n, wg);
                    pass.dispatch_workgroups(x, y, 1);
                }
            }
        }
    }
}

impl WgpuBackend {
    /// The grain passes alone on a density image (the film chain's step 3c),
    /// for tests that check the GPU grain's statistics against the CPU's.
    pub fn run_grain(&self, density: &ImageBuf, gp: &crate::GrainGpuParams) -> ImageBuf {
        let (w, h) = (density.width, density.height);
        let bytes = density.pixel_count() as u64 * 12;
        let usage = wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST;
        let den = self.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("grain_density"),
            contents: bytemuck::cast_slice(&scalars_to_f32(&density.data)),
            usage,
        });
        let scratch: Vec<_> = (0..3)
            .map(|_| {
                self.device.create_buffer(&wgpu::BufferDescriptor {
                    label: Some("grain_scratch"),
                    size: bytes,
                    usage,
                    mapped_at_creation: false,
                })
            })
            .collect();
        let readback = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("grain_readback"),
            size: bytes,
            usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        let state = build_grain_state(&self.device, gp, w, h, None, &den, &scratch[0], &scratch[1], &scratch[2], self);
        let mut encoder = self.device.create_command_encoder(&Default::default());
        state.encode_passes(&mut encoder);
        encoder.copy_buffer_to_buffer(&den, 0, &readback, 0, bytes);
        self.queue.submit(Some(encoder.finish()));
        let slice = readback.slice(..);
        slice.map_async(wgpu::MapMode::Read, |r| r.unwrap());
        self.device.poll(wgpu::Maintain::Wait);
        let out: Vec<f32> = bytemuck::cast_slice(&slice.get_mapped_range()).to_vec();
        ImageBuf::from_data(w, h, f32_to_scalars(out))
    }
}
