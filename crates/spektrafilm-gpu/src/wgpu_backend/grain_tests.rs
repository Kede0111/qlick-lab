use super::*;
use wgpu::util::DeviceExt;

#[test]
fn image_pool_preserves_small_reuse_but_evicts_before_oversized_renders() {
    let pool = ImagePool::default();
    let set = |size, generation| ImageSet { size, generation, free: Vec::new(), used: Vec::new() };
    pool.0.lock().unwrap().extend([set((100, 100), 1), set((200, 200), 2)]);
    let small = pool.take((100, 100), 100 * 100 * 48);
    assert_eq!(small.size, (100, 100));
    assert_eq!(pool.0.lock().unwrap().len(), 1, "other small size remains reusable");
    let large = pool.take((4242, 2828), 4242 * 2828 * 48);
    assert_eq!(large.size, (4242, 2828));
    assert!(pool.0.lock().unwrap().is_empty(), "old sizes gone before large buffers allocate");
    pool.0.lock().unwrap().push(set((200, 200), 3));
    pool.clear();
    assert!(pool.0.lock().unwrap().is_empty(), "forget clears the pool too");
}

#[test]
fn image_pool_keeps_partial_oversized_sets_within_budget() {
    let Some(backend) = WgpuBackend::new() else { return };
    let buffer = |label: &str, size| (label.to_owned(), backend.device.create_buffer(&wgpu::BufferDescriptor {
        label: Some(label), size, usage: wgpu::BufferUsages::STORAGE, mapped_at_creation: false,
    }));
    let large = ImageSet { size: (4242, 2828), generation: 9, free: Vec::new(),
        used: ["img_a", "img_b", "effect_scratch_0", "effect_scratch_1"].map(|l| buffer(l, 144)).into() };
    let small = ImageSet { size: (100, 100), generation: 10, free: Vec::new(), used: vec![buffer("img_b", 64)] };
    let pool = ImagePool::default();
    pool.0.lock().unwrap().extend([large, small]);
    ImagePool::trim(&mut pool.0.lock().unwrap(), 512);
    assert_eq!(pool.0.lock().unwrap().iter().flat_map(|s| &s.used).map(|(_, b)| b.size()).sum::<u64>(), 496);
    assert!(pool.scan(9, (4242, 2828)).is_some(), "retained scan still supports Post");
    let next = pool.take((4242, 2828), MAX_POOLED_BYTES + 1);
    assert_eq!(next.free.len(), 3, "large render reuses its partial set");
    assert!(pool.0.lock().unwrap().is_empty(), "other size evicted before allocating");
}

#[test]
fn linear_dispatch_grid_covers_every_thread_within_limits() {
    // Up to 150 MP, and the 3-values-per-pixel highlight-boost pass at
    // 100 MP. The overshoot is less than one row of workgroups.
    for wg in [1, GRAIN_WORKGROUP_SIZE, LINEAR_WORKGROUP_SIZE] {
        for n in [0, 1, 255, 256, 257, 24_337_152, 60_318_720, 67_107_840, 67_108_865, 100_663_296, 150_000_000, 301_989_888] {
            let (x, y) = linear_dispatch_grid(n, wg);
            assert!((1..=65535).contains(&x) && (1..=65535).contains(&y), "{n}/{wg}: {x} × {y}");
            let threads = x as u64 * y as u64 * wg as u64;
            assert!(threads >= n as u64, "{n}/{wg}: {x} × {y}");
            assert!(threads < n as u64 + x as u64 * wg as u64 + wg as u64, "{n}/{wg}: {x} × {y}");
        }
    }
}

/// The Metal threadgroup query must agree with what Apple GPUs are known
/// to run: each single-entry compute shader's default size. (The earlier single-pass grain shader
/// could not run 1024 threads, hence grain's default of 256; the
/// per-sub-layer shader that replaced it can, and keeps 256.)
#[cfg(target_os = "macos")]
#[test]
fn metal_threadgroup_limits_match_apple_gpus() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let Some(device) = metal_threadgroups::raw_device(&backend.device) else { return };
    if !metal_threadgroups::is_apple_gpu(&device) {
        eprintln!("not an Apple GPU; skipping");
        return;
    }
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../spektrafilm-shaders/wgsl");
    let mut paths: Vec<_> = std::fs::read_dir(dir).unwrap().map(|e| e.unwrap().path()).collect();
    paths.sort();
    for path in paths {
        let mut source = std::fs::read_to_string(&path).unwrap();
        let name = path.file_name().unwrap().to_string_lossy().into_owned();
        // Post is a shared fragment, not a standalone shader. Assemble
        // its callers exactly as the production display pipelines do.
        if name == "display_post.wgsl" {
            continue;
        }
        if name == "display_rgba8.wgsl" {
            source.push_str(include_str!("../../../spektrafilm-shaders/wgsl/display_post.wgsl"));
        }
        // This query mirrors the single `main` compute pipeline helper.
        // Display shaders also contain render/multiple named entries,
        // which use their own pipeline layouts and are not this helper.
        let module = wgpu::naga::front::wgsl::parse_str(&source).unwrap();
        if !matches!(module.entry_points.as_slice(), [entry] if entry.stage == wgpu::naga::ShaderStage::Compute && entry.name == "main") {
            continue;
        }
        let entries = layout_from_wgsl(&source);
        let declared = declared_workgroup_size(&source);
        let limit = metal_threadgroups::max_threads(&device, &source, &entries, declared)
            .unwrap_or_else(|e| panic!("{name}: {e}"));
        let threads = declared.or_else(|| fixed_workgroup_threads(&source)).unwrap();
        eprintln!("{name:32} {threads:5} threads, pipeline limit {limit}");
        assert!(threads <= limit, "{name}: {threads} threads > limit {limit}");
    }
}

/// One bind group of buffers as the shader declares them.
#[cfg(target_os = "macos")]
fn layout_from_wgsl(source: &str) -> Vec<wgpu::BindGroupLayoutEntry> {
    use wgpu::naga;
    let module = naga::front::wgsl::parse_str(source).unwrap();
    let mut bindings: Vec<_> = module
        .global_variables
        .iter()
        .filter_map(|(_, var)| {
            let ty = match var.space {
                naga::AddressSpace::Uniform => wgpu::BufferBindingType::Uniform,
                naga::AddressSpace::Storage { access } => wgpu::BufferBindingType::Storage {
                    read_only: !access.contains(naga::StorageAccess::STORE),
                },
                _ => return None,
            };
            Some((var.binding.as_ref()?.binding, ty))
        })
        .collect();
    bindings.sort_by_key(|&(binding, _)| binding);
    bindings
        .into_iter()
        .map(|(binding, ty)| wgpu::BindGroupLayoutEntry {
            binding,
            visibility: wgpu::ShaderStages::COMPUTE,
            ty: wgpu::BindingType::Buffer { ty, has_dynamic_offset: false, min_binding_size: None },
            count: None,
        })
        .collect()
}

/// The front pass agrees with the CPU at the spectral boundary: negative
/// coordinates, x + y > 1, x > 1, no light and above-one values.
#[test]
fn front_pass_boundary_matches_cpu() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    use spektrafilm_math::precision::{from_f64, to_f64};
    // A smooth synthetic table, so the comparison tests the guard and not
    // the LUT's contents.
    let size = 33;
    let mut data = Vec::with_capacity(size * size * 3);
    for i in 0..size {
        for j in 0..size {
            let (u, v) = (i as f64 / 32.0, j as f64 / 32.0);
            data.extend([0.2 + 0.5 * u, 0.3 + 0.4 * v * u, 0.6 - 0.3 * v]);
        }
    }
    let lut = spektrafilm_math::spectral::TcLut { size, channels: 3, data };
    let pixels: [[f64; 3]; 9] = [
        [0.18, 0.18, 0.18],
        [4.0, 3.5, 2.0],
        [-0.2247, 1.0420, -0.0786],
        [1.0, -0.3, -0.4],
        [-0.05, -0.02, 0.9],
        [0.0, 0.0, 0.0],
        [-0.1, -0.1, -0.1],
        [0.9, 0.0, -0.5],
        [0.02, -0.01, 0.0],
    ];
    let image = ImageBuf::from_data(pixels.len() as u32, 1, pixels.iter().flatten().map(|&v| from_f64(v)).collect());
    let illuminant = spektrafilm_math::spectral::ILLUMINANT_D55.to_vec();
    for guard in [true, false] {
        let cpu = spektrafilm_math::spectral::hanatos2025_rgb_to_raw(&image, &lut, "sRGB", &illuminant, false, guard);
        let gpu = backend.hanatos2025_rgb_to_raw(&image, &lut, "sRGB", &illuminant, false, guard);
        for (i, (c, g)) in cpu.data.iter().zip(&gpu.data).enumerate() {
            let (c, g) = (to_f64(*c), to_f64(*g));
            assert!(g.is_finite(), "guard {guard}, pixel {}: {g}", i / 3);
            // f32 maths and the GPU's fused matrix against the CPU's f64.
            assert!((c - g).abs() <= 2e-4 * c.abs().max(1.0), "guard {guard}, pixel {}: cpu {c} gpu {g}", i / 3);
        }
    }
}

/// Render a cheap flat shader over a grid that is forced to wrap into y
/// (as every pass does above 67 MP) and check each pixel is written
/// exactly once: `dst += 1 · src` with src = 1 leaves 0 where a thread
/// was missed and 2 where one ran twice.
#[test]
fn wrapped_linear_dispatch_writes_every_pixel_once() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/add_scaled.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    let n_pixels = 10 * pipe.workgroup_size + 5; // 11 groups
    let (x, y) = linear_dispatch_grid_capped(n_pixels, pipe.workgroup_size, 4);
    assert_eq!((x, y), (4, 3), "test must exercise an overshooting 2D grid");
    let n_values = n_pixels as usize * 3;
    // One spare pixel past the end must stay untouched too.
    let ones = vec![1.0f32; n_values + 3];
    let src = backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("wrap_src"),
        contents: bytemuck::cast_slice(&ones),
        usage: wgpu::BufferUsages::STORAGE,
    });
    let dst = backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("wrap_dst"),
        contents: bytemuck::cast_slice(&vec![0.0f32; n_values + 3]),
        usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC,
    });
    let params: [u32; 4] = [n_pixels, 1.0f32.to_bits(), 0, 0];
    let params = backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("wrap_params"),
        contents: bytemuck::cast_slice(&params),
        usage: wgpu::BufferUsages::UNIFORM,
    });
    let bg = backend.device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: Some("wrap_bg"),
        layout: &pipe.layout,
        entries: &[
            wgpu::BindGroupEntry { binding: 0, resource: params.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 1, resource: src.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 2, resource: dst.as_entire_binding() },
        ],
    });
    let out = run_and_read(&backend, &dst, (n_values + 3) * 4, |encoder| {
        let mut pass = encoder.begin_compute_pass(&Default::default());
        pass.set_pipeline(&pipe.pipeline);
        pass.set_bind_group(0, &bg, &[]);
        pass.dispatch_workgroups(x, y, 1);
    });
    let wrong: Vec<usize> = (0..n_values).filter(|&i| out[i] != 1.0).collect();
    assert!(wrong.is_empty(), "{} values not written exactly once, first at {:?}", wrong.len(), wrong.first());
    assert_eq!(&out[n_values..], &[0.0; 3], "wrote past n_pixels");
}

/// The highlight-boost max reduction over a wrapped grid of blocks (it
/// wraps above 134 M values, i.e. 45 MP) must still find the maximum,
/// wherever it sits.
#[test]
fn wrapped_max_reduce_finds_the_maximum() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let n_values: u32 = 2048 * 10 + 7; // 11 blocks
    let blocks = n_values.div_ceil(2048);
    let (x, y) = linear_dispatch_grid_capped(blocks, 1, 4);
    assert_eq!((x, y), (4, 3));
    let pipe = backend.cached_pipeline(
        include_str!("../../../spektrafilm-shaders/wgsl/max_reduce.wgsl"),
        &[
            wgpu::BufferBindingType::Uniform,
            wgpu::BufferBindingType::Storage { read_only: true },
            wgpu::BufferBindingType::Storage { read_only: false },
        ],
    );
    for peak_at in [0, 2048 * 5 + 3, n_values - 1] {
        let data: Vec<f32> = (0..n_values).map(|i| if i == peak_at { 7.5 } else { (i % 97) as f32 * 0.01 }).collect();
        let input = backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("reduce_in"),
            contents: bytemuck::cast_slice(&data),
            usage: wgpu::BufferUsages::STORAGE,
        });
        // One sentinel slot past the last block must survive.
        let output = backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("reduce_out"),
            contents: bytemuck::cast_slice(&vec![-1.0f32; blocks as usize + 1]),
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC,
        });
        let params: [u32; 8] = [n_values, 0, 0, 0, 0, 0, 0, 0];
        let params = backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
            label: Some("reduce_params"),
            contents: bytemuck::cast_slice(&params),
            usage: wgpu::BufferUsages::UNIFORM,
        });
        let bg = backend.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("reduce_bg"),
            layout: &pipe.layout,
            entries: &[
                wgpu::BindGroupEntry { binding: 0, resource: params.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 1, resource: input.as_entire_binding() },
                wgpu::BindGroupEntry { binding: 2, resource: output.as_entire_binding() },
            ],
        });
        let out = run_and_read(&backend, &output, (blocks as usize + 1) * 4, |encoder| {
            let mut pass = encoder.begin_compute_pass(&Default::default());
            pass.set_pipeline(&pipe.pipeline);
            pass.set_bind_group(0, &bg, &[]);
            pass.dispatch_workgroups(x, y, 1);
        });
        for b in 0..blocks as usize {
            let lo = b * 2048;
            let hi = (lo + 2048).min(n_values as usize);
            let expected = data[lo..hi].iter().cloned().fold(f32::MIN, f32::max);
            assert_eq!(out[b], expected, "block {b}, peak at {peak_at}");
        }
        assert_eq!(out[blocks as usize], -1.0, "wrote past the last block");
    }
}

/// The cascade multiplies back out to the direct form's polynomial for
/// every σ the reference filters recursively.
#[test]
fn iir_cascade_factors_the_young_van_vliet_filter() {
    let mut sigma = 3.0f64;
    while sigma < 2000.0 {
        let (b1, b2, b3) = young_van_vliet_b(sigma);
        let k = IirCascade::young_van_vliet(sigma);
        // (z − p)(z² − c1·z − c2) = z³ − (p + c1)·z² + (p·c1 − c2)·z + p·c2
        assert!((k.p + k.c1 - b1).abs() < 1e-12, "σ {sigma}");
        assert!((-(k.p * k.c1 - k.c2) - b2).abs() < 1e-12, "σ {sigma}");
        assert!((-k.p * k.c2 - b3).abs() < 1e-12, "σ {sigma}");
        assert!((k.g1 * k.g2 - (1.0 - b1 - b2 - b3)).abs() < 1e-12, "σ {sigma}: gain");
        assert!(k.p > 0.0 && k.p < 1.0 && k.c2 < 0.0 && k.c2 > -1.0, "σ {sigma}: stable");
        sigma *= 1.07;
    }
}

/// `RefBlur` on the GPU against the CPU's recursion (`iir_filter_row`,
/// rows then columns) run in f64, at a small, a medium and the largest
/// σ the pipeline uses (the DIR tail on a 100 MP frame). Simulated in
/// numpy, the f32 direct form drifted by up to 40% of the mean on image
/// columns at σ = 190; the cascade measures about 1.5e-6 here.
#[test]
fn ref_blur_iir_matches_f64_recursion() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let (w, h) = (2048usize, 700usize);
    let sigma = [3.0f32, 40.0, 190.0];
    // A smooth random walk plus edges, values 0.05..~2 like raw exposure.
    let mut state = 0x9e3779b97f4a7c15u64;
    let mut rnd = || {
        state ^= state << 13;
        state ^= state >> 7;
        state ^= state << 17;
        (state >> 11) as f64 / (1u64 << 53) as f64
    };
    let mut src = vec![0.0f64; w * h * 3];
    for c in 0..3 {
        for y in 0..h {
            let mut v = 0.5 + 0.3 * rnd();
            for x in 0..w {
                v = (v + 0.02 * (rnd() - 0.5)).clamp(0.05, 1.5);
                let edge = if (x / 300 + y / 200) % 2 == 0 { 0.4 } else { 0.0 };
                src[(y * w + x) * 3 + c] = v + edge;
            }
        }
    }
    // f64 reference: direct form, exactly as iir_filter_row.
    let filter = |line: &mut Vec<f64>, b: (f64, f64, f64)| {
        let (b1, b2, b3) = b;
        let a = 1.0 - b1 - b2 - b3;
        let n = line.len();
        let (mut w1, mut w2, mut w3) = (line[0], line[0], line[0]);
        for j in 0..n {
            let v = a * line[j] + b1 * w1 + b2 * w2 + b3 * w3;
            line[j] = v;
            (w3, w2, w1) = (w2, w1, v);
        }
        let xn = line[n - 1];
        (w1, w2, w3) = (xn, xn, xn);
        for j in (0..n).rev() {
            let v = a * line[j] + b1 * w1 + b2 * w2 + b3 * w3;
            line[j] = v;
            (w3, w2, w1) = (w2, w1, v);
        }
    };
    let mut expected = src.clone();
    for c in 0..3 {
        let b = young_van_vliet_b(sigma[c] as f64);
        for y in 0..h {
            let mut line: Vec<f64> = (0..w).map(|x| expected[(y * w + x) * 3 + c]).collect();
            filter(&mut line, b);
            for x in 0..w {
                expected[(y * w + x) * 3 + c] = line[x];
            }
        }
        for x in 0..w {
            let mut line: Vec<f64> = (0..h).map(|y| expected[(y * w + x) * 3 + c]).collect();
            filter(&mut line, b);
            for y in 0..h {
                expected[(y * w + x) * 3 + c] = line[y];
            }
        }
    }
    let src_f32: Vec<f32> = src.iter().map(|&v| v as f32).collect();
    let usage = wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST;
    let src_buf = backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor {
        label: Some("iir_test_src"),
        contents: bytemuck::cast_slice(&src_f32),
        usage,
    });
    let mk = |label| {
        backend.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some(label),
            size: (w * h * 3 * 4) as u64,
            usage,
            mapped_at_creation: false,
        })
    };
    let (mid, out) = (mk("iir_test_mid"), mk("iir_test_out"));
    let blur = build_ref_blur(&backend.device, &backend, w as u32, h as u32, &src_buf, &mid, &out, sigma, [1.0; 3], false, "iir_test");
    let got = run_and_read(&backend, &out, w * h * 3 * 4, |encoder| blur.encode(encoder));
    for c in 0..3 {
        let err = (0..w * h).map(|i| (got[i * 3 + c] as f64 - expected[i * 3 + c]).abs()).fold(0.0, f64::max);
        eprintln!("σ {}: max |GPU − f64| = {err:.2e}", sigma[c]);
        assert!(err < 2e-5, "σ {}: max error {err}", sigma[c]);
    }
}

/// In place (`out` = `src`) gives the same result as into a separate
/// buffer, for FIR and IIR channels together, and inactive channels are
/// left alone.
#[test]
fn ref_blur_in_place_and_channel_mask() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let (w, h) = (300usize, 200usize);
    let data: Vec<f32> = (0..w * h * 3).map(|i| ((i * 7919) % 1000) as f32 / 1000.0).collect();
    let usage = wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST;
    let mk = |label: &str, init: &[f32]| {
        backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: Some(label), contents: bytemuck::cast_slice(init), usage })
    };
    let bytes = w * h * 3 * 4;
    let sigma = [1.3f32, 4.0, 0.7];
    let (src, mid, out) = (mk("src", &data), mk("mid", &data), mk("out", &data));
    let separate = build_ref_blur(&backend.device, &backend, w as u32, h as u32, &src, &mid, &out, sigma, [1.0; 3], false, "sep");
    let expected = run_and_read(&backend, &out, bytes, |e| separate.encode(e));
    let inplace_buf = mk("inplace", &data);
    let inplace = build_ref_blur(&backend.device, &backend, w as u32, h as u32, &inplace_buf, &mid, &inplace_buf, sigma, [1.0; 3], false, "inplace");
    let got = run_and_read(&backend, &inplace_buf, bytes, |e| inplace.encode(e));
    assert_eq!(got, expected);
    let masked_buf = mk("masked", &data);
    let masked = build_ref_blur_channels(&backend.device, &backend, w as u32, h as u32, &masked_buf, &mid, &masked_buf, sigma, [1.0; 3], false, [true, false, true], "masked");
    let got = run_and_read(&backend, &masked_buf, bytes, |e| masked.encode(e));
    for i in 0..w * h {
        assert_eq!(got[i * 3], expected[i * 3]);
        assert_eq!(got[i * 3 + 1], data[i * 3 + 1], "inactive channel changed");
        assert_eq!(got[i * 3 + 2], expected[i * 3 + 2]);
    }
}

/// `RefBlur` at the image borders against an f64 reference of the CPU
/// blur: the FIR (σ < 3) reflected with the edge sample repeated (Python's
/// `_reflect`), the IIR from the edge samples. Bright pixels sit on every
/// edge and in the corners; the small fields are narrower than the FIR
/// kernels, and 300 px spans two row segments of the row pass.
#[test]
fn ref_blur_borders_match_f64_reference() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    // Python `_reflect`, written out independently of `reflect_index`.
    let reflect = |i: isize, n: usize| -> usize {
        let n = n as isize;
        let mut i = i;
        while i < 0 || i >= n {
            i = if i < 0 { -i - 1 } else { 2 * n - 1 - i };
        }
        i as usize
    };
    let fir = |line: &mut Vec<f64>, s: f64| {
        let r = (3.0 * s + 0.5) as isize;
        let k: Vec<f64> = (-r..=r).map(|x| (-(x * x) as f64 / (2.0 * s * s)).exp()).collect();
        let sum: f64 = k.iter().sum();
        let src = line.clone();
        for (j, out) in line.iter_mut().enumerate() {
            *out = (-r..=r).map(|d| src[reflect(j as isize + d, src.len())] * k[(d + r) as usize]).sum::<f64>() / sum;
        }
    };
    let iir = |line: &mut Vec<f64>, s: f64| {
        let (b1, b2, b3) = young_van_vliet_b(s);
        let a = 1.0 - b1 - b2 - b3;
        let n = line.len();
        let (mut w1, mut w2, mut w3) = (line[0], line[0], line[0]);
        for j in 0..n {
            let v = a * line[j] + b1 * w1 + b2 * w2 + b3 * w3;
            line[j] = v;
            (w3, w2, w1) = (w2, w1, v);
        }
        let xn = line[n - 1];
        (w1, w2, w3) = (xn, xn, xn);
        for j in (0..n).rev() {
            let v = a * line[j] + b1 * w1 + b2 * w2 + b3 * w3;
            line[j] = v;
            (w3, w2, w1) = (w2, w1, v);
        }
    };
    let usage = wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST;
    // FIR and IIR channels mixed in one blur, as halation and DIR do.
    let sigmas = [[0.75f32, 1.7, 2.99], [0.3, 2.5, 3.0], [4.5, 9.0, 1.0]];
    for (w, h) in [(300usize, 37usize), (23, 17), (5, 3), (1, 9), (9, 1)] {
        let mut src = vec![0.0f64; w * h * 3];
        for y in 0..h {
            for x in 0..w {
                for c in 0..3 {
                    let v = 0.2 + 0.1 * (0.7 * x as f64 + 0.3 * y as f64 + c as f64).sin();
                    let edge = x == 0 || y == 0 || x == w - 1 || y == h - 1;
                    let corner = (x == 0 || x == w - 1) && (y == 0 || y == h - 1);
                    let bright = if corner { 6.0 } else if edge && (x + y) % 3 == 0 { 3.0 } else { 0.0 };
                    src[(y * w + x) * 3 + c] = v + bright;
                }
            }
        }
        let src_f32: Vec<f32> = src.iter().map(|&v| v as f32).collect();
        let mk = |label: &str| {
            backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: Some(label), contents: bytemuck::cast_slice(&src_f32), usage })
        };
        for sigma in sigmas {
            let mut expected = src.clone();
            for c in 0..3 {
                let s = sigma[c] as f64;
                let blur = |line: &mut Vec<f64>| if s < 3.0 { fir(line, s) } else { iir(line, s) };
                for y in 0..h {
                    let mut line: Vec<f64> = (0..w).map(|x| expected[(y * w + x) * 3 + c]).collect();
                    blur(&mut line);
                    for x in 0..w {
                        expected[(y * w + x) * 3 + c] = line[x];
                    }
                }
                for x in 0..w {
                    let mut line: Vec<f64> = (0..h).map(|y| expected[(y * w + x) * 3 + c]).collect();
                    blur(&mut line);
                    for y in 0..h {
                        expected[(y * w + x) * 3 + c] = line[y];
                    }
                }
            }
            let (src_buf, mid, out) = (mk("border_src"), mk("border_mid"), mk("border_out"));
            let blur = build_ref_blur(&backend.device, &backend, w as u32, h as u32, &src_buf, &mid, &out, sigma, [1.0; 3], false, "border_test");
            let got = run_and_read(&backend, &out, w * h * 3 * 4, |encoder| blur.encode(encoder));
            for c in 0..3 {
                let err = (0..w * h).map(|i| (got[i * 3 + c] as f64 - expected[i * 3 + c]).abs()).fold(0.0, f64::max);
                eprintln!("{w}×{h} σ {}: max |GPU − f64| = {err:.1e}", sigma[c]);
                assert!(err < 5e-6, "{w}×{h} σ {}: max error {err}", sigma[c]);
            }
        }
    }
}

/// Time of each blur pass at 24 MP with the default halation and DIR
/// sizes; run with `cargo test --release -p spektrafilm-gpu
/// bench_ref_blur_passes -- --ignored --nocapture`. Each pass is submitted
/// ten times and waited for; the median of a few runs is printed. This is
/// amortized wall time, and a pass repeated alone works on its own output
/// rather than on what the passes before it would leave, so compare
/// whole renders (`spektrafilm-native`) before trusting a gain.
#[test]
#[ignore]
fn bench_ref_blur_passes() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let (w, h) = (6048u32, 4024u32);
    let n = (w * h * 3) as usize;
    let data: Vec<f32> = (0..n).map(|i| ((i as u64 * 7919) % 1000) as f32 / 1000.0).collect();
    let usage = wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST;
    let mk = |label: &str| {
        backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: Some(label), contents: bytemuck::cast_slice(&data), usage })
    };
    let (src, mid, out) = (mk("src"), mk("mid"), mk("out"));
    let time = |encode: &dyn Fn(&mut wgpu::CommandEncoder)| {
        let mut ms = Vec::new();
        for i in 0..7 {
            // Ten in one submission: waiting is only accurate to ~1.3 ms.
            let mut encoder = backend.device.create_command_encoder(&Default::default());
            for _ in 0..10 {
                encode(&mut encoder);
            }
            let t = web_time::Instant::now();
            backend.queue.submit(Some(encoder.finish()));
            backend.device.poll(wgpu::Maintain::Wait);
            if i >= 2 {
                ms.push(t.elapsed().as_secs_f64() * 1e2);
            }
        }
        ms.sort_by(f64::total_cmp);
        ms[ms.len() / 2]
    };
    // BLUR_BENCH_PASS=name:i runs only pass i of that blur, for about a
    // second (to sample GPU counters with Instruments).
    let only = std::env::var("BLUR_BENCH_PASS").ok();
    // The bandwidth floor: one read and one write of the image.
    const COPY: &str = "@group(0) @binding(0) var<storage, read> a: array<vec4<f32>>;
            @group(0) @binding(1) var<storage, read_write> b: array<vec4<f32>>;
            @compute @workgroup_size(256) fn main(@builtin(global_invocation_id) g: vec3<u32>, @builtin(num_workgroups) n: vec3<u32>) {
                let i = g.y * n.x * 256u + g.x;
                if i < arrayLength(&a) { b[i] = a[i]; }
            }";
    let copy = backend.cached_pipeline(COPY, &[wgpu::BufferBindingType::Storage { read_only: true }, wgpu::BufferBindingType::Storage { read_only: false }]);
    let copy_bg = backend.device.create_bind_group(&wgpu::BindGroupDescriptor {
        label: None,
        layout: &copy.layout,
        entries: &[
            wgpu::BindGroupEntry { binding: 0, resource: src.as_entire_binding() },
            wgpu::BindGroupEntry { binding: 1, resource: out.as_entire_binding() },
        ],
    });
    let ms = if only.is_some() { 0.0 } else { time(&|e| {
        let mut pass = e.begin_compute_pass(&Default::default());
        pass.set_pipeline(&copy.pipeline);
        pass.set_bind_group(0, &copy_bg, &[]);
        dispatch_linear(&mut pass, (n / 4) as u32, 256);
    }) };
    eprintln!("copy {:.0} MB: {ms:.1} ms", (n * 4) as f64 / 1e6);
    let configs: [(&str, [f32; 3], bool); 7] = [
        ("scatter core", [0.37, 0.34, 0.27], false),
        ("scatter tail 0", [0.84, 0.87, 0.82], false),
        ("scatter tail 1", [2.4, 2.5, 2.3], true),
        ("scatter tail 2", [4.3, 4.5, 4.2], true),
        ("bounce 0", [10.9; 3], false),
        ("bounce 2", [18.9; 3], true),
        ("dir tail 2", [93.0; 3], true),
    ];
    for (name, sigma, accumulate) in configs {
        let blur = build_ref_blur(&backend.device, &backend, w, h, &src, &mid, &out, sigma, [0.5; 3], accumulate, name);
        if let Some((only_name, i)) = only.as_deref().and_then(|o| o.split_once(':')) {
            if only_name != name {
                continue;
            }
            let p = &blur.passes[i.parse::<usize>().unwrap()];
            for _ in 0..10 {
                let mut e = backend.device.create_command_encoder(&Default::default());
                for _ in 0..10 {
                    let mut pass = e.begin_compute_pass(&Default::default());
                    pass.set_pipeline(&p.pipeline.pipeline);
                    pass.set_bind_group(0, &p.bg, &[]);
                    pass.dispatch_workgroups(p.workgroups.0, p.workgroups.1, 1);
                }
                backend.queue.submit(Some(e.finish()));
                backend.device.poll(wgpu::Maintain::Wait);
            }
            continue;
        }
        let total = time(&|e| blur.encode(e));
        let passes: Vec<String> = (0..blur.passes.len())
            .map(|i| {
                let p = &blur.passes[i];
                let ms = time(&|e| {
                    let mut pass = e.begin_compute_pass(&Default::default());
                    pass.set_pipeline(&p.pipeline.pipeline);
                    pass.set_bind_group(0, &p.bg, &[]);
                    pass.dispatch_workgroups(p.workgroups.0, p.workgroups.1, 1);
                });
                format!("{ms:.1}")
            })
            .collect();
        eprintln!("{name:<16} σ {:>5.2}: {total:6.1} ms, passes {} (wg {:?})", sigma[0], passes.join(" "), blur.passes.iter().map(|p| p.pipeline.workgroup_size).collect::<Vec<_>>());
    }
}



#[test]
fn fft_sizes_are_smooth() {
    assert_eq!(fft_size(1), 1);
    assert_eq!(fft_size(7), 8);
    assert_eq!(fft_size(6624), 6750);
    for n in [97u32, 1000, 6061, 13540] {
        let m = fft_size(n);
        assert!(m >= n && fft_radices(m).iter().product::<u32>() == m);
    }
}

#[test]
fn reduced_diffusion_preserves_component_mass_ratios() {
    let discrete_sum = |lambda: f64| {
        let r = (20.0 * lambda).ceil() as i32;
        let mut sum = 0.0;
        for y in -r..=r {
            for x in -r..=r {
                sum += (-((x * x + y * y) as f64).sqrt() / lambda).exp();
            }
        }
        sum
    };
    for lambda in [0.2, 0.7, 3.0, 8.0, 16.0] {
        for k in [2.0, 3.0, 4.0] {
            let reduced = lambda / k;
            let corrected_mass = discrete_sum(reduced) * k * k
                * exponential_sampling_moments(lambda).0 / exponential_sampling_moments(reduced).0;
            let exact_mass = discrete_sum(lambda);
            let error = (corrected_mass / exact_mass - 1.0).abs();
            assert!(error < 2e-7, "lambda {lambda}, k {k}: mass error {error}");
        }
    }
}

/// The GPU diffusion filter against the CPU's reflect-padded FFT
/// convolution in f64 (`convolve2d_reflect`) and its mix, on odd sizes
/// that need radix 2, 3, 4 and 5 stages, for each channel's own PSF.
#[test]
fn diffusion_fft_matches_cpu_reflect_convolution() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    for (w, h, r) in [(97usize, 61usize, 12usize), (230, 150, 70)] {
        let p_s = 0.37f32;
        let comps: [Vec<(f64, f64)>; 3] = std::array::from_fn(|c| {
            vec![(1.7, 0.05), (9.0 + c as f64, 0.002), (40.0, 0.0001 * (c + 1) as f64)]
        });
        let plan = crate::DiffusionGpuPlan {
            d: 1,
            small_w: w as u32,
            small_h: h as u32,
            p_s,
            sigmas: vec![],
            coeffs: vec![],
            psf: crate::DiffusionPsf { radius: r as u32, components: comps.clone() },
        };
        let data: Vec<f32> = (0..w * h * 3).map(|i| 0.05 + ((i * 7919 + i / 3 * 31) % 997) as f32 / 500.0).collect();
        let usage = wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC | wgpu::BufferUsages::COPY_DST;
        let img = backend.device.create_buffer_init(&wgpu::util::BufferInitDescriptor { label: Some("img"), contents: bytemuck::cast_slice(&data), usage });
        let scratch = vec![backend.device.create_buffer(&wgpu::BufferDescriptor { label: Some("s"), size: (w * h * 12) as u64, usage, mapped_at_creation: false })];
        let mut grid = |label: &str, size| {
            backend.device.create_buffer(&wgpu::BufferDescriptor { label: Some(label), size, usage: wgpu::BufferUsages::STORAGE, mapped_at_creation: false })
        };
        let state = build_diffusion_state(&backend.device, &plan, w as u32, h as u32, &img, &scratch, &mut grid, &backend);
        let got = run_and_read(&backend, &img, w * h * 12, |e| state.encode_passes(e, &img));
        let k = 2 * r + 1;
        let mut worst = 0.0f64;
        for c in 0..3 {
            let mut psf: Vec<f64> = (0..k * k)
                .map(|p| {
                    let (dx, dy) = ((p % k) as f64 - r as f64, (p / k) as f64 - r as f64);
                    let rr = (dx * dx + dy * dy).sqrt();
                    comps[c].iter().map(|&(l, a)| a * (-rr / l).exp()).sum::<f64>()
                })
                .collect();
            let sum: f64 = psf.iter().sum();
            psf.iter_mut().for_each(|v| *v /= sum);
            let chan: Vec<f64> = (0..w * h).map(|i| data[i * 3 + c] as f64).collect();
            let blurred = spektrafilm_math::fft_conv::convolve2d_reflect(&chan, h, w, &psf, k);
            for i in 0..w * h {
                let expected = (1.0 - p_s as f64) * chan[i] + p_s as f64 * blurred[i];
                worst = worst.max((got[i * 3 + c] as f64 - expected).abs());
            }
        }
        eprintln!("{w}x{h}, r {r}: max |GPU − f64| = {worst:.2e}");
        assert!(worst < 2e-6, "{w}x{h}: {worst}");
    }
}

/// A 100 MP frame needs 1.2 GB per 3-channel f32 image buffer, bound
/// whole. Fails if the device can't bind that, rather than letting a
/// large render fail later.
#[test]
fn device_can_bind_a_100_mp_image() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let limits = backend.device.limits();
    let bytes = 12_288u64 * 8_192 * 3 * 4;
    eprintln!(
        "max_buffer_size {} B, max_storage_buffer_binding_size {} B, 100 MP image {} B",
        limits.max_buffer_size, limits.max_storage_buffer_binding_size, bytes
    );
    assert!(limits.max_buffer_size >= bytes);
    assert!(limits.max_storage_buffer_binding_size as u64 >= bytes);
}

fn run_and_read(
    backend: &WgpuBackend,
    buf: &wgpu::Buffer,
    bytes: usize,
    encode: impl FnOnce(&mut wgpu::CommandEncoder),
) -> Vec<f32> {
    let readback = backend.device.create_buffer(&wgpu::BufferDescriptor {
        label: Some("test_readback"),
        size: bytes as u64,
        usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
        mapped_at_creation: false,
    });
    let mut encoder = backend.device.create_command_encoder(&Default::default());
    encode(&mut encoder);
    encoder.copy_buffer_to_buffer(buf, 0, &readback, 0, bytes as u64);
    backend.queue.submit(Some(encoder.finish()));
    let slice = readback.slice(..);
    slice.map_async(wgpu::MapMode::Read, |r| r.unwrap());
    backend.device.poll(wgpu::Maintain::Wait);
    let out: Vec<f32> = bytemuck::cast_slice(&slice.get_mapped_range()).to_vec();
    out
}

/// Qlick Lab: colourless grain on the GPU: every channel's change in
/// density is the green one's.
#[test]
fn luminance_grain_changes_every_channel_alike() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let (width, height) = (64u32, 64u32);
    let n = (width * height) as usize;
    let density = [0.3f32, 1.2, 0.8];
    let gp = crate::GrainGpuParams {
        interp_x: vec![[0.0; 3], [3.0; 3]],
        positive: false,
        interp_inv_dx: vec![[1.0 / 3.0; 3], [0.0; 3]],
        curves_layers: vec![[0.0; 3], [3.0; 3]],
        density_min_layers: vec![[0.03; 3]],
        density_max_layers: vec![[2.53; 3]],
        n_particles_per_pixel: vec![[40.0; 3]],
        dye_cloud_sigma_px: vec![[0.0; 3]],
        grain_uniformity: [0.98; 3],
        density_min: [0.03; 3],
        micro_structure: None,
        blur_px: 0.5,
        mult_usm: Some([0.7, 1.5]),
        base_seed: 0,
        monochrome: false,
        luminance_only: true,
    };
    let data: Vec<f32> = (0..n).flat_map(|_| density).collect();
    let out = backend.run_grain(&ImageBuf::from_data(width, height, f32_to_scalars(data)), &gp);
    let mut moved = 0;
    for px in out.data.chunks_exact(3) {
        let change: Vec<f64> = (0..3).map(|c| px[c] as f64 - density[c] as f64).collect();
        assert!((change[0] - change[1]).abs() < 1e-4 && (change[2] - change[1]).abs() < 1e-4, "{change:?}");
        if change[1].abs() > 1e-3 {
            moved += 1;
        }
    }
    assert!(moved > n / 2, "the grain moved {moved} of {n} pixels");
}

/// Poisson(λ) thinned by Binomial(·, p) is Poisson(λp), so on a flat
/// density the GPU grain has a known mean and variance. The three
/// channels exercise every sampler branch: Poisson multiplication (λ < 10)
/// and PTRS, binomial inversion, BTPE, and the p > 0.5 mirror. Catches
/// samplers that are wrong or a dispatch the driver silently drops.
#[test]
fn grain_matches_poisson_binomial_moments() {
    let Some(backend) = WgpuBackend::new() else {
        eprintln!("no GPU adapter; skipping");
        return;
    };
    let (width, height) = (1024u32, 1024u32);
    let n = (width * height) as usize;
    let density = [0.3f32, 1.8, 1.0];
    let density_min = [0.03f32; 3];
    let density_max = [2.5f32 + 0.03; 3];
    let npp = [4.0f32, 40.0, 400.0];
    let uniformity = [0.97f32, 0.99, 0.97];
    // One sub-layer whose curve is the total, so it sees the density as is.
    let gp = crate::GrainGpuParams {
        interp_x: vec![[0.0; 3], [3.0; 3]],
        positive: false,
        interp_inv_dx: vec![[1.0 / 3.0; 3], [0.0; 3]],
        curves_layers: vec![[0.0; 3], [3.0; 3]],
        density_min_layers: vec![density_min],
        density_max_layers: vec![density_max],
        n_particles_per_pixel: vec![npp],
        dye_cloud_sigma_px: vec![[0.0; 3]],
        grain_uniformity: uniformity,
        density_min,
        micro_structure: None,
        blur_px: 0.0,
        mult_usm: None,
        base_seed: 0,
        monochrome: false,
        luminance_only: false,
    };
    let data: Vec<f32> = (0..n).flat_map(|_| density).collect();
    let out = backend.run_grain(&ImageBuf::from_data(width, height, f32_to_scalars(data)), &gp);
    let out: Vec<f32> = out.data.iter().map(|&v| v as f32).collect();

    for c in 0..3 {
        let d_in = (density[c] + density_min[c]) as f64;
        let dmax = density_max[c] as f64;
        let p = (d_in / dmax).clamp(1e-6, 1.0 - 1e-6);
        let sat = 1.0 - p * uniformity[c] as f64 * (1.0 - 1e-6);
        let lambda = npp[c] as f64 / sat;
        let od = dmax / npp[c] as f64;
        let expected_mean = lambda * p * od * sat - density_min[c] as f64;
        let expected_var = lambda * p * (od * sat).powi(2);
        let values: Vec<f64> = out.iter().skip(c).step_by(3).map(|&v| v as f64).collect();
        let mean = values.iter().sum::<f64>() / n as f64;
        let var = values.iter().map(|v| (v - mean).powi(2)).sum::<f64>() / (n - 1) as f64;
        let mean_tol = 5.0 * (expected_var / n as f64).sqrt() + 1e-5;
        assert!(
            (mean - expected_mean).abs() < mean_tol,
            "channel {c}: mean {mean} vs expected {expected_mean}"
        );
        assert!(
            (var / expected_var - 1.0).abs() < 0.02,
            "channel {c}: variance {var} vs expected {expected_var}"
        );
    }
}
