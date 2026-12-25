//! Pipelines, workgroup sizes, and how a pass over an image is dispatched within the device's limits.

use super::*;

/// Borrow a `&[Scalar]` as `&[f32]` for GPU upload.
/// Zero-copy in f32 mode; allocates a converted Vec in f64 mode.
#[cfg(all(feature = "wgpu-backend", not(feature = "precision-f64")))]
#[inline]
pub(super) fn scalars_to_f32(v: &[spektrafilm_math::precision::Scalar]) -> std::borrow::Cow<'_, [f32]> {
    std::borrow::Cow::Borrowed(v)
}

/// Default `WORKGROUP_SIZE` of the flat per-pixel shaders (one thread per
/// pixel or value, `idx = gid.y * groups.x * WORKGROUP_SIZE + gid.x`). Each
/// pipeline's actual size is [`WgpuBackend::workgroup_size`].
#[cfg(all(feature = "wgpu-backend", test))]
pub(super) const LINEAR_WORKGROUP_SIZE: u32 = 1024;

/// Default `WORKGROUP_SIZE` of grain.wgsl.
#[cfg(all(feature = "wgpu-backend", test))]
pub(super) const GRAIN_WORKGROUP_SIZE: u32 = 256;

/// WebGPU's default (and Metal's actual) limit on workgroups per dispatch
/// dimension.
const MAX_WORKGROUPS_PER_DIMENSION: u32 = 65535;

/// Workgroup grid for `n_threads` threads in groups of `workgroup_size`.
/// Wraps into y so neither dimension exceeds the 65535 limit: 1024-thread
/// groups in x alone stop at 67.1 M threads, 256-thread groups at 16.7 M.
/// The grid can overshoot `n_threads` by up to one row; shaders guard with
/// `idx >= n`.
pub(super) fn linear_dispatch_grid(n_threads: u32, workgroup_size: u32) -> (u32, u32) {
    linear_dispatch_grid_capped(n_threads, workgroup_size, MAX_WORKGROUPS_PER_DIMENSION)
}

/// [`linear_dispatch_grid`] with an explicit per-dimension cap, so tests can
/// force the wrapped (y > 1) layout at small sizes.
pub(super) fn linear_dispatch_grid_capped(n_threads: u32, workgroup_size: u32, max_per_dim: u32) -> (u32, u32) {
    let groups = n_threads.div_ceil(workgroup_size).max(1);
    let y = groups.div_ceil(max_per_dim);
    (groups.div_ceil(y), y)
}

/// Shaders built without naga's loop bounding, which makes every loop
/// iteration touch a volatile local; it cost the blurs about a fifth of
/// their time. Their loops all have finite bounds.
fn relaxed_loop_bounding(shader_source: &str) -> bool {
    [
        include_str!("../../../spektrafilm-shaders/wgsl/ref_blur_fir_rows.wgsl"),
        include_str!("../../../spektrafilm-shaders/wgsl/ref_blur_fir_cols.wgsl"),
        include_str!("../../../spektrafilm-shaders/wgsl/ref_blur_iir_rows.wgsl"),
        include_str!("../../../spektrafilm-shaders/wgsl/ref_blur_iir_cols.wgsl"),
    ]
    .iter()
    .any(|s| std::ptr::eq(s.as_ptr(), shader_source.as_ptr()))
}

/// Dispatch a flat per-pixel shader over `n_threads` threads in groups of
/// the pipeline's `workgroup_size`.
pub(super) fn dispatch_linear(pass: &mut wgpu::ComputePass<'_>, n_threads: u32, workgroup_size: u32) {
    let (x, y) = linear_dispatch_grid(n_threads, workgroup_size);
    pass.dispatch_workgroups(x, y, 1);
}

/// The default of a shader's `override WORKGROUP_SIZE: u32 = N;`, or `None`
/// for shaders with a fixed `@workgroup_size`.
pub(super) fn declared_workgroup_size(shader_source: &str) -> Option<u32> {
    let rest = shader_source.split_once("override WORKGROUP_SIZE: u32 = ")?.1;
    rest.split_once("u;")?.0.parse().ok()
}

/// Threads per workgroup of a fixed `@workgroup_size(x[, y[, z]])`.
#[cfg(all(feature = "wgpu-backend", target_os = "macos"))]
pub(super) fn fixed_workgroup_threads(shader_source: &str) -> Option<u32> {
    let dims = shader_source.split_once("@workgroup_size(")?.1.split_once(')')?.0;
    dims.split(',').map(|d| d.trim().parse::<u32>().ok()).product()
}

/// `maxTotalThreadsPerThreadgroup` of compiled Metal pipelines. It depends
/// on the GPU and on each shader's register use, and Metal drops a larger
/// dispatch without an error (grain.wgsl hit this on Apple GPUs at 1024).
#[cfg(all(feature = "wgpu-backend", target_os = "macos"))]
pub(super) mod metal_threadgroups {
    use wgpu::naga;

    pub(in crate::wgpu_backend) fn raw_device(device: &wgpu::Device) -> Option<metal::Device> {
        // SAFETY: only clones the retained MTLDevice handle out of wgpu.
        unsafe {
            device.as_hal::<wgpu::hal::api::Metal, _, _>(|d| d.map(|d| d.raw_device().lock().clone()))
        }
    }

    /// Apple-designed GPUs; Intel and AMD GPUs in Macs are only `Mac2`.
    pub(in crate::wgpu_backend) fn is_apple_gpu(device: &metal::Device) -> bool {
        device.supports_family(metal::MTLGPUFamily::Apple1)
    }

    /// The limit of the pipeline wgpu 24's Metal backend builds for
    /// `shader_source`'s `main` with one bind group of `entries` and
    /// `WORKGROUP_SIZE` set to `workgroup_size`. Mirrors wgpu-hal's
    /// `load_shader`, `create_pipeline_layout` and `create_compute_pipeline`:
    /// the same MSL (version, bounds checks, binding slots, sizes buffer) and
    /// the same pipeline descriptor (immutable read-only buffers), since a
    /// different compilation may allow more threads than the real pipeline.
    pub(in crate::wgpu_backend) fn max_threads(
        device: &metal::Device,
        shader_source: &str,
        entries: &[wgpu::BindGroupLayoutEntry],
        workgroup_size: Option<u32>,
    ) -> Result<u32, String> {
        let module = naga::front::wgsl::parse_str(shader_source).map_err(|e| e.to_string())?;
        let info = naga::valid::Validator::new(
            naga::valid::ValidationFlags::all(),
            naga::valid::Capabilities::all(),
        )
        .validate(&module)
        .map_err(|e| e.to_string())?;
        let constants: std::collections::HashMap<String, f64> = workgroup_size
            .map(|size| ("WORKGROUP_SIZE".to_string(), size as f64))
            .into_iter()
            .collect();
        let (module, info) =
            naga::back::pipeline_constants::process_overrides(&module, &info, &constants)
                .map_err(|e| e.to_string())?;

        // Buffer slots in layout order; storage buffers get a sizes buffer.
        let mut resources = naga::back::msl::EntryPointResources::default();
        let mut slot = 0u8;
        let mut needs_sizes = false;
        for entry in entries {
            let wgpu::BindingType::Buffer { ty, .. } = entry.ty else {
                return Err("only buffer bindings are mirrored".into());
            };
            let mutable = matches!(ty, wgpu::BufferBindingType::Storage { read_only: false });
            needs_sizes |= matches!(ty, wgpu::BufferBindingType::Storage { .. });
            let target = naga::back::msl::BindTarget { buffer: Some(slot), mutable, ..Default::default() };
            resources.resources.insert(naga::ResourceBinding { group: 0, binding: entry.binding }, target);
            slot += 1;
        }
        resources.sizes_buffer = needs_sizes.then_some(slot);

        // Buffers the entry point uses but never stores to are immutable.
        let ep_info = info.get_entry_point(0);
        let mut immutable_slots = Vec::new();
        for (handle, var) in module.global_variables.iter() {
            let stores = match var.space {
                naga::AddressSpace::Uniform => false,
                naga::AddressSpace::Storage { access } => access.contains(naga::StorageAccess::STORE),
                _ => continue,
            };
            let Some(binding) = &var.binding else { continue };
            if !ep_info[handle].is_empty() && !stores {
                let target = resources.resources.get(binding).ok_or("binding missing from layout")?;
                immutable_slots.extend(target.buffer);
            }
        }

        let checks = naga::proc::BoundsCheckPolicy::Restrict;
        let options = naga::back::msl::Options {
            // wgpu-hal uses MSL 3.1 from macOS 14, the oldest we deploy to.
            lang_version: (3, 1),
            per_entry_point_map: [("main".to_string(), resources)].into(),
            bounds_check_policies: naga::proc::BoundsCheckPolicies {
                index: checks,
                buffer: checks,
                image_load: checks,
                binding_array: naga::proc::BoundsCheckPolicy::Unchecked,
            },
            zero_initialize_workgroup_memory: false, // as in `build_pipeline`
            force_loop_bounding: !super::relaxed_loop_bounding(shader_source),
            fake_missing_bindings: false,
            ..Default::default()
        };
        let pipeline_options = naga::back::msl::PipelineOptions {
            vertex_pulling_transform: true,
            ..Default::default()
        };
        let (msl, translation) =
            naga::back::msl::write_string(&module, &info, &options, &pipeline_options)
                .map_err(|e| e.to_string())?;
        let entry = translation
            .entry_point_names
            .first()
            .and_then(|name| name.as_ref().ok())
            .ok_or("no entry point")?;
        let compile = metal::CompileOptions::new();
        compile.set_language_version(metal::MTLLanguageVersion::V3_1);
        compile.set_preserve_invariance(true);
        let library = device.new_library_with_source(&msl, &compile)?;
        let function = library.get_function(entry, None)?;
        let descriptor = metal::ComputePipelineDescriptor::new();
        descriptor.set_compute_function(Some(&function));
        let buffers = descriptor.buffers().ok_or("no buffer descriptors")?;
        for slot in immutable_slots {
            let buffer = buffers.object_at(slot as u64).ok_or("no buffer descriptor")?;
            buffer.set_mutability(metal::MTLMutability::Immutable);
        }
        let pipeline = device.new_compute_pipeline_state(&descriptor)?;
        Ok(pipeline.max_total_threads_per_threadgroup() as u32)
    }
}

#[cfg(all(feature = "wgpu-backend", feature = "precision-f64"))]
#[inline]
pub(super) fn scalars_to_f32(v: &[spektrafilm_math::precision::Scalar]) -> std::borrow::Cow<'static, [f32]> {
    std::borrow::Cow::Owned(v.iter().map(|&s| s as f32).collect())
}

/// Convert a `Vec<f32>` from GPU readback into `Vec<Scalar>`.
/// Zero-copy (identity) in f32 mode; allocates in f64 mode.
#[cfg(all(feature = "wgpu-backend", not(feature = "precision-f64")))]
#[inline]
pub(super) fn f32_to_scalars(v: Vec<f32>) -> Vec<spektrafilm_math::precision::Scalar> {
    v
}

#[cfg(all(feature = "wgpu-backend", feature = "precision-f64"))]
#[inline]
pub(super) fn f32_to_scalars(v: Vec<f32>) -> Vec<spektrafilm_math::precision::Scalar> {
    v.into_iter().map(|x| x as f64).collect()
}

pub(super) struct CachedPipeline {
    bind_group_layout: wgpu::BindGroupLayout,
    pub(super) pipeline: wgpu::ComputePipeline,
    /// `WORKGROUP_SIZE` the pipeline was built with; 0 for shaders with a
    /// fixed `@workgroup_size`.
    pub(super) workgroup_size: u32,
}

#[derive(Clone)]
pub(super) struct CachedPipelineRef {
    pub(super) pipeline: wgpu::ComputePipeline,
    pub(super) layout: wgpu::BindGroupLayout,
    /// See [`CachedPipeline::workgroup_size`].
    pub(super) workgroup_size: u32,
}

pub(super) struct GpuBuffer {
    pub(super) data: Vec<u8>,
    binding_type: wgpu::BufferBindingType,
    pub(super) usage: wgpu::BufferUsages,
}

impl GpuBuffer {
    pub(super) fn uniform(data: &[u8]) -> Self {
        Self {
            data: data.to_vec(),
            binding_type: wgpu::BufferBindingType::Uniform,
            usage: wgpu::BufferUsages::UNIFORM,
        }
    }
    pub(super) fn storage_ro(data: &[u8]) -> Self {
        Self {
            data: data.to_vec(),
            binding_type: wgpu::BufferBindingType::Storage { read_only: true },
            usage: wgpu::BufferUsages::STORAGE,
        }
    }
    pub(super) fn storage_rw(data: &[u8]) -> Self {
        Self {
            data: data.to_vec(),
            binding_type: wgpu::BufferBindingType::Storage { read_only: false },
            usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_SRC,
        }
    }
}

pub(super) struct DispatchJob {
    pub(super) _params_buf: wgpu::Buffer,
    pub(super) pipeline: CachedPipelineRef,
    pub(super) bg: wgpu::BindGroup,
}

impl WgpuBackend {
    /// `WORKGROUP_SIZE` for `shader_source`: its default, lowered to the
    /// largest power of two this GPU runs for the compiled pipeline. 0 for
    /// shaders with a fixed `@workgroup_size`, which are only checked.
    ///
    /// Apple GPUs run every default (grain.wgsl already asks for 256), so
    /// only other GPUs are queried, once per pipeline.
    // TODO(intel): on Intel (Iris/UHD) and AMD Radeon Macs, run with
    // RUST_LOG=spektrafilm_gpu=debug and record which shaders are lowered,
    // check none of the fixed-size shaders warn, and compare a render with
    // Apple silicon's.
    pub(super) fn workgroup_size(&self, shader_source: &str, entries: &[wgpu::BindGroupLayoutEntry]) -> u32 {
        let floor_pow2 = |n: u32| 1u32 << (31 - n.max(1).leading_zeros());
        let declared = declared_workgroup_size(shader_source);
        let mut size = declared.map_or(0, |d| floor_pow2(d.min(self.max_workgroup_size)));
        #[cfg(target_os = "macos")]
        if let Some(device) = &self.threadgroup_probe {
            let query = |size: Option<u32>| {
                metal_threadgroups::max_threads(device, shader_source, entries, size)
                    .unwrap_or_else(|error| {
                        // Unexpected; a 64-thread group runs on every Mac GPU.
                        tracing::warn!(%error, "could not query the Metal threadgroup limit");
                        64
                    })
            };
            if declared.is_none() {
                let threads = fixed_workgroup_threads(shader_source).unwrap_or(1);
                let limit = query(None);
                tracing::debug!(threads, limit, "Metal threadgroup limit");
                if threads > limit {
                    tracing::warn!(
                        threads,
                        limit,
                        "fixed workgroup exceeds the GPU's limit; its dispatches may be dropped"
                    );
                }
                return 0;
            }
            // The limit is of the pipeline specialized to `size`, so step
            // down until the specialization that will be built fits.
            loop {
                let limit = query(Some(size));
                tracing::debug!(size, limit, "Metal threadgroup limit");
                if size <= limit || size == 1 {
                    break;
                }
                size = floor_pow2(limit.min(size / 2));
            }
        }
        #[cfg(not(target_os = "macos"))]
        let _ = entries;
        size
    }

    /// Compile `shader_source`'s `main` with one bind group of `entries`,
    /// setting its `WORKGROUP_SIZE` override if it has one.
    fn build_pipeline(
        &self,
        shader_source: &'static str,
        entries: &[wgpu::BindGroupLayoutEntry],
    ) -> CachedPipeline {
        // SAFETY: `relaxed_loop_bounding` shaders' loops all have finite
        // bounds; buffer and array accesses stay bounds-checked.
        let shader = unsafe {
            self.device.create_shader_module_trusted(
                wgpu::ShaderModuleDescriptor {
                    label: Some("compute_shader"),
                    source: wgpu::ShaderSource::Wgsl(Cow::Borrowed(shader_source)),
                },
                wgpu::ShaderRuntimeChecks {
                    bounds_checks: true,
                    force_loop_bounding: !relaxed_loop_bounding(shader_source),
                },
            )
        };
        let bind_group_layout =
            self.device
                .create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
                    label: Some("compute_layout"),
                    entries,
                });
        let pipeline_layout = self
            .device
            .create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
                label: Some("compute_pipeline_layout"),
                bind_group_layouts: &[&bind_group_layout],
                push_constant_ranges: &[],
            });
        let workgroup_size = self.workgroup_size(shader_source, entries);
        let constants: std::collections::HashMap<String, f64> = if workgroup_size > 0 {
            [("WORKGROUP_SIZE".to_string(), workgroup_size as f64)].into()
        } else {
            Default::default()
        };
        let pipeline = self
            .device
            .create_compute_pipeline(&wgpu::ComputePipelineDescriptor {
                label: Some("compute_pipeline"),
                layout: Some(&pipeline_layout),
                module: &shader,
                entry_point: Some("main"),
                compilation_options: wgpu::PipelineCompilationOptions {
                    constants: &constants,
                    // naga zeroes workgroup memory from one invocation per
                    // workgroup, which made the tiled blurs several times
                    // slower. Every shader writes what it reads there first.
                    zero_initialize_workgroup_memory: false,
                },
                cache: self.disk_pipeline_cache.as_ref().map(|c| &c.cache),
            });
        if let Some(cache) = &self.disk_pipeline_cache {
            cache.mark_dirty();
        }
        CachedPipeline {
            bind_group_layout,
            pipeline,
            workgroup_size,
        }
    }

    /// Get or compile + cache a pipeline keyed by shader source pointer.
    /// All shader sources come from `include_str!` so the pointer is stable.
    fn get_or_compile_pipeline<F>(
        &self,
        shader_source: &'static str,
        layout_entries_fn: F,
    ) -> std::sync::MutexGuard<'_, std::collections::HashMap<usize, CachedPipeline>>
    where
        F: FnOnce() -> Vec<wgpu::BindGroupLayoutEntry>,
    {
        let key = shader_source.as_ptr() as usize;
        let mut cache = self.pipeline_cache.lock().unwrap();
        if !cache.contains_key(&key) {
            let pipeline = self.build_pipeline(shader_source, &layout_entries_fn());
            cache.insert(key, pipeline);
        }
        cache
    }

    /// Generic GPU compute dispatch helper.
    ///
    /// `shader_source` must be a `'static str` (typically from `include_str!`) so
    /// the cache can key by pointer identity.
    pub(super) fn dispatch_compute(
        &self,
        shader_source: &'static str,
        bindings: &[GpuBuffer],
        n_pixels: u32,
        output_idx: usize,
    ) -> Vec<f32> {
        let t_start = web_time::Instant::now();
        let layout_entries: Vec<wgpu::BindGroupLayoutEntry> = bindings
            .iter()
            .enumerate()
            .map(|(i, b)| wgpu::BindGroupLayoutEntry {
                binding: i as u32,
                visibility: wgpu::ShaderStages::COMPUTE,
                ty: wgpu::BindingType::Buffer {
                    ty: b.binding_type,
                    has_dynamic_offset: false,
                    min_binding_size: None,
                },
                count: None,
            })
            .collect();
        let entries_for_compile = layout_entries.clone();
        let cache = self.get_or_compile_pipeline(shader_source, || entries_for_compile);
        let key = shader_source.as_ptr() as usize;
        let cached = cache.get(&key).expect("pipeline just inserted");
        let pipeline = &cached.pipeline;
        let bind_group_layout = &cached.bind_group_layout;
        let t_compile = t_start.elapsed();

        // Create GPU buffers
        let gpu_buffers: Vec<wgpu::Buffer> = bindings
            .iter()
            .map(|b| {
                self
                    .create_buffer_init(&wgpu::util::BufferInitDescriptor {
                        label: Some("buffer"),
                        contents: &b.data,
                        usage: b.usage,
                    })
            })
            .collect();

        let bind_entries: Vec<wgpu::BindGroupEntry> = gpu_buffers
            .iter()
            .enumerate()
            .map(|(i, buf)| wgpu::BindGroupEntry {
                binding: i as u32,
                resource: buf.as_entire_binding(),
            })
            .collect();

        let bind_group = self.device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("compute_bind_group"),
            layout: &bind_group_layout,
            entries: &bind_entries,
        });

        // Readback buffer
        let output_size = bindings[output_idx].data.len() as u64;
        let readback = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("readback"),
            size: output_size,
            usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        // Dispatch

        let mut encoder = self.device.create_command_encoder(&Default::default());
        {
            let mut pass = encoder.begin_compute_pass(&wgpu::ComputePassDescriptor {
                label: Some("compute_pass"),
                timestamp_writes: None,
            });
            pass.set_pipeline(&pipeline);
            pass.set_bind_group(0, &bind_group, &[]);
            dispatch_linear(&mut pass, n_pixels, cached.workgroup_size);
        }
        encoder.copy_buffer_to_buffer(&gpu_buffers[output_idx], 0, &readback, 0, output_size);
        self.queue.submit(Some(encoder.finish()));

        // Read back
        let slice = readback.slice(..);
        let (tx, rx) = std::sync::mpsc::channel();
        slice.map_async(wgpu::MapMode::Read, move |r| {
            tx.send(r).unwrap();
        });
        self.device.poll(wgpu::Maintain::Wait);
        rx.recv().unwrap().unwrap();

        let data = slice.get_mapped_range();
        let result: Vec<f32> = bytemuck::cast_slice(&data).to_vec();
        drop(data);
        readback.unmap();
        let _t_total = t_start.elapsed();
        let _ = t_compile;
        result
    }

    /// Get-or-compile a pipeline by shader source + binding layout. Cached by
    /// shader source pointer.
    pub(super) fn cached_pipeline(
        &self,
        shader_source: &'static str,
        binding_types: &[wgpu::BufferBindingType],
    ) -> CachedPipelineRef {
        let entries: Vec<wgpu::BindGroupLayoutEntry> = binding_types
            .iter()
            .enumerate()
            .map(|(i, &ty)| wgpu::BindGroupLayoutEntry {
                binding: i as u32,
                visibility: wgpu::ShaderStages::COMPUTE,
                ty: wgpu::BindingType::Buffer {
                    ty,
                    has_dynamic_offset: false,
                    min_binding_size: None,
                },
                count: None,
            })
            .collect();
        let entries_for_compile = entries;
        let mut cache = self.pipeline_cache.lock().unwrap();
        let key = shader_source.as_ptr() as usize;
        if !cache.contains_key(&key) {
            let pipeline = self.build_pipeline(shader_source, &entries_for_compile);
            cache.insert(key, pipeline);
        }
        // Drop the guard but the underlying Arc keeps the entries alive.
        // Return cloned handles.
        let cached = cache.get(&key).unwrap();
        CachedPipelineRef {
            pipeline: cached.pipeline.clone(),
            layout: cached.bind_group_layout.clone(),
            workgroup_size: cached.workgroup_size,
        }
    }
}
