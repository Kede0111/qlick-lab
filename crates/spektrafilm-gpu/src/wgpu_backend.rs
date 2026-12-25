//! wgpu compute backend — dispatches WGSL shaders on GPU via Metal/Vulkan.

#[cfg(feature = "wgpu-backend")]
use std::borrow::Cow;

#[cfg(feature = "wgpu-backend")]
use spektrafilm_math::image::ImageBuf;

#[cfg(feature = "wgpu-backend")]
use crate::{ComputeBackend, Lut3D, cpu_backend};

#[cfg(feature = "wgpu-backend")]
mod dispatch;
#[cfg(feature = "wgpu-backend")]
mod buffers;
#[cfg(feature = "wgpu-backend")]
mod film_cache;
#[cfg(feature = "wgpu-backend")]
mod film_chain;
#[cfg(feature = "wgpu-backend")]
mod blur;
#[cfg(feature = "wgpu-backend")]
mod halation;
#[cfg(feature = "wgpu-backend")]
mod diffusion;
#[cfg(feature = "wgpu-backend")]
mod couplers;
#[cfg(feature = "wgpu-backend")]
mod grain;
#[cfg(feature = "wgpu-backend")]
mod scan;
#[cfg(all(test, feature = "wgpu-backend"))]
mod grain_tests;
#[cfg(all(test, feature = "wgpu-backend"))]
mod film_cache_tests;

#[cfg(feature = "wgpu-backend")]
use dispatch::*;
#[cfg(feature = "wgpu-backend")]
use buffers::*;
#[cfg(feature = "wgpu-backend")]
use film_cache::*;
#[cfg(feature = "wgpu-backend")]
use blur::*;
#[cfg(feature = "wgpu-backend")]
use halation::*;
#[cfg(feature = "wgpu-backend")]
use diffusion::*;
#[cfg(feature = "wgpu-backend")]
use couplers::*;
#[cfg(feature = "wgpu-backend")]
use grain::*;
#[cfg(feature = "wgpu-backend")]
use scan::*;
#[cfg(feature = "wgpu-backend")]
pub use film_chain::FilmChainReadback;

#[cfg(feature = "wgpu-backend")]
const SPECTRAL_GUARD_WGSL: &str = include_str!("../../spektrafilm-shaders/wgsl/spectral_guard.wgsl");

/// `spectral_guard.wgsl`'s uniform: the front pass's RGB → adapted XYZ matrix
/// and its inverse, as std140 columns.
#[cfg(feature = "wgpu-backend")]
#[repr(C)]
#[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
struct SpectralGuardParams {
    n_pixels: u32,
    _pad: [u32; 3],
    rgb_to_xyz: [[f32; 4]; 3],
    xyz_to_rgb: [[f32; 4]; 3],
}

#[cfg(feature = "wgpu-backend")]
impl SpectralGuardParams {
    fn new(n_pixels: u32, rgb_to_xyz: &[[f64; 3]; 3]) -> Self {
        let columns = |m: &[[f64; 3]; 3]| {
            std::array::from_fn(|j| [m[0][j] as f32, m[1][j] as f32, m[2][j] as f32, 0.0])
        };
        Self {
            n_pixels,
            _pad: [0; 3],
            rgb_to_xyz: columns(rgb_to_xyz),
            xyz_to_rgb: columns(&spektrafilm_math::colorspace::mat3_inverse(rgb_to_xyz)),
        }
    }
}

/// Sanitize NaN values in spectral inputs before GPU upload.
///
/// **Why this exists**: profile JSON has NaN values for `channel_density` /
/// `base_density` at UV/IR wavelengths where the dye/base density isn't
/// measured. Python's `density_to_light` zeros NaN values out (correctly
/// excluding those wavelengths from the einsum). WGSL on Metal compiles with
/// fast-math semantics and optimizes away `x != x` NaN checks, so we cannot
/// rely on in-shader NaN handling. We sanitize CPU-side instead:
///
/// - `channel_density` NaN → 0
/// - `base_density` NaN OR any of its row in channel_density is NaN → +1000
///   (so `pow(10, -1000) ≈ 0` zeros the whole wavelength's contribution)
///
/// This preserves Python's wavelength-skipping semantics exactly.
#[cfg(feature = "wgpu-backend")]
fn sanitize_spectral_inputs(
    channel_density: &[[f64; 3]],
    base_density: &[f64],
    n_wl: usize,
) -> (Vec<f32>, Vec<f32>) {
    let mut cd = Vec::with_capacity(n_wl * 3);
    let mut bd = Vec::with_capacity(n_wl);
    for wl in 0..n_wl {
        let r = channel_density[wl][0];
        let g = channel_density[wl][1];
        let b = channel_density[wl][2];
        let base = if wl < base_density.len() {
            base_density[wl]
        } else {
            f64::NAN
        };
        let row_has_nan = r.is_nan() || g.is_nan() || b.is_nan() || base.is_nan();
        cd.push(if r.is_nan() { 0.0 } else { r as f32 });
        cd.push(if g.is_nan() { 0.0 } else { g as f32 });
        cd.push(if b.is_nan() { 0.0 } else { b as f32 });
        bd.push(if row_has_nan { 1000.0 } else { base as f32 });
    }
    (cd, bd)
}

#[cfg(feature = "wgpu-backend")]
pub struct WgpuBackend {
    device: wgpu::Device,
    queue: wgpu::Queue,
    /// Cache compiled compute pipelines keyed by shader source pointer.
    /// `&'static str` is fine because all our shader sources come from `include_str!`.
    pipeline_cache: std::sync::Mutex<std::collections::HashMap<usize, CachedPipeline>>,
    /// Vulkan driver binaries reused between processes (Metal has its own cache).
    disk_pipeline_cache: Option<crate::pipeline_cache::DiskPipelineCache>,
    #[cfg(target_os = "linux")]
    capacity: crate::capacity::CapacityLimits,
    /// Upper bound for `WORKGROUP_SIZE` overrides: the adapter's limit, or
    /// lower with `SPEKTRAFILM_WGPU_WORKGROUP_SIZE` (a diagnostic to exercise
    /// the smaller sizes other GPUs get).
    max_workgroup_size: u32,
    /// The Metal device whose per-pipeline thread limits are queried: GPUs
    /// that are not Apple-designed, or any with
    /// `SPEKTRAFILM_WGPU_PROBE_WORKGROUPS` set.
    #[cfg(target_os = "macos")]
    threadgroup_probe: Option<metal::Device>,
    image_pool: ImagePool,
    /// Keyed inputs (`FilmChainParams::image_key`), newest first.
    resident_inputs: std::sync::Mutex<Vec<(u64, wgpu::Buffer)>>,
    /// The last film chain's TC LUT, by its f64 data.
    tc_lut_cache: std::sync::Mutex<Option<(Vec<f64>, wgpu::Buffer)>>,
    /// The most a diffusion filter's FFT grid may take, in bytes, 0 for no
    /// limit: past it the glow is made from a smaller copy of the image
    /// (`set_diffusion_grid_budget`).
    diffusion_grid_budget: std::sync::atomic::AtomicU64,
    /// Kept film sides (`FilmChainParams::film_cache`), at most one per slot.
    film_cache: std::sync::Mutex<Vec<FilmCacheEntry>>,
    /// The most the kept film sides may take together, in bytes; 0 keeps
    /// none (see `film_cache_budget`).
    film_cache_budget: u64,
    /// Chains that reused a kept film side, for tests and diagnostics.
    film_cache_hits: std::sync::atomic::AtomicU64,
}

#[cfg(feature = "wgpu-backend")]
impl WgpuBackend {
    pub fn new() -> Option<Self> {
        pollster::block_on(Self::new_async())
    }

    /// [`Self::new`], awaited.
    pub async fn new_async() -> Option<Self> {
        // Metal on macOS, Vulkan on Linux. Without either the CPU engine
        // renders instead.
        let backends = wgpu::Backends::VULKAN | wgpu::Backends::METAL;
        let instance = wgpu::Instance::new(&wgpu::InstanceDescriptor {
            backends,
            ..Default::default()
        });

        // TODO(intel): on MacBook Pros with an Intel iGPU and an AMD dGPU this
        // picks the AMD GPU, which switches the discrete GPU on. Measure both
        // for speed and battery, and check large RAWs (e.g. 60 MP) fit the
        // 4 GB of VRAM on smaller Radeon Pro parts.
        let adapter = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                power_preference: wgpu::PowerPreference::HighPerformance,
                compatible_surface: None,
                force_fallback_adapter: false,
            })
            .await?;

        // The default `Limits` cap storage buffer bindings at 128 MB,
        // which a 6-channel ≥ 14 MP image exceeds (image_bytes =
        // width × height × 3 × 4). Bump every relevant limit up to the
        // adapter's hardware ceiling so we can render arbitrary
        // megapixel counts (within RAM).
        let adapter_info = adapter.get_info();
        #[cfg(target_os = "linux")]
        if adapter_info.device_type == wgpu::DeviceType::Cpu {
            tracing::warn!(adapter = adapter_info.name, "software Vulkan adapter; using the CPU engine");
            return None;
        }
        #[cfg(target_os = "linux")]
        let capacity = crate::capacity::vulkan_limits(&adapter);
        let adapter_limits = adapter.limits();
        let mut limits = wgpu::Limits::default();
        limits.max_storage_buffer_binding_size = adapter_limits.max_storage_buffer_binding_size;
        limits.max_buffer_size = adapter_limits.max_buffer_size;
        limits.max_compute_workgroups_per_dimension =
            adapter_limits.max_compute_workgroups_per_dimension;
        limits.max_bind_groups = adapter_limits.max_bind_groups.max(limits.max_bind_groups);
        // Our per-pixel shaders use `@workgroup_size(1024)`; the default
        // Limits cap workgroup invocations at 256, so lift that here too.
        // Large images wrap the dispatch grid into y (`linear_dispatch_grid`)
        // to stay under the 65535-workgroups-per-dimension limit.
        limits.max_compute_invocations_per_workgroup =
            adapter_limits.max_compute_invocations_per_workgroup;
        limits.max_compute_workgroup_size_x = adapter_limits.max_compute_workgroup_size_x;
        limits.max_compute_workgroup_size_y = adapter_limits.max_compute_workgroup_size_y;
        limits.max_compute_workgroup_size_z = adapter_limits.max_compute_workgroup_size_z;
        // MAPPABLE_PRIMARY_BUFFERS lets the input/output STORAGE buffers also
        // be MAP_WRITE / MAP_READ, so they map directly for a zero-copy
        // upload/readback. On unified-memory GPUs this skips the slow
        // Private↔Shared staging blits (~0.5 GB/s) that otherwise dominate the
        // per-frame cost. No-op (falls back to the blit path) if unsupported.
        // Diagnostic override to exercise the dedicated upload/readback path
        // on integrated GPUs that normally map the primary image buffers.
        // TODO(intel): Intel iGPUs also report IntegratedGpu, so they take the
        // mapped path. Check it renders the same as SPEKTRAFILM_WGPU_FORCE_STAGING
        // there and is actually faster.
        let force_staging = std::env::var_os("SPEKTRAFILM_WGPU_FORCE_STAGING").is_some();
        let mut opt_feats =
            if adapter_info.device_type == wgpu::DeviceType::IntegratedGpu && !force_staging {
                wgpu::Features::MAPPABLE_PRIMARY_BUFFERS & adapter.features()
            } else {
                wgpu::Features::empty()
            };
        let cache_path = crate::pipeline_cache::DiskPipelineCache::path(&adapter_info)
            .filter(|_| adapter.features().contains(wgpu::Features::PIPELINE_CACHE));
        if cache_path.is_some() {
            opt_feats |= wgpu::Features::PIPELINE_CACHE;
        }
        let (device, queue) = adapter
            .request_device(
                &wgpu::DeviceDescriptor {
                    label: Some("spektrafilm"),
                    required_features: opt_feats,
                    required_limits: limits,
                    memory_hints: wgpu::MemoryHints::Performance,
                },
                None,
            )
            .await
            .ok()?;

        let disk_pipeline_cache = cache_path
            .map(|path| crate::pipeline_cache::DiskPipelineCache::new(&device, path));

        let limits = device.limits();
        let mut max_workgroup_size = limits
            .max_compute_invocations_per_workgroup
            .min(limits.max_compute_workgroup_size_x);
        if let Some(cap) = std::env::var("SPEKTRAFILM_WGPU_WORKGROUP_SIZE")
            .ok()
            .and_then(|v| v.parse::<u32>().ok())
        {
            max_workgroup_size = max_workgroup_size.min(cap.max(1));
        }
        #[cfg(target_os = "macos")]
        let threadgroup_probe = metal_threadgroups::raw_device(&device).filter(|raw| {
            !metal_threadgroups::is_apple_gpu(raw)
                || std::env::var_os("SPEKTRAFILM_WGPU_PROBE_WORKGROUPS").is_some()
        });

        let film_cache_budget = film_cache_budget(&device);
        tracing::info!(
            adapter = adapter_info.name,
            backend = ?adapter_info.backend,
            max_workgroup_size,
            film_cache_budget,
            "wgpu backend initialized"
        );

        Some(Self {
            device,
            queue,
            pipeline_cache: std::sync::Mutex::new(std::collections::HashMap::new()),
            disk_pipeline_cache,
            #[cfg(target_os = "linux")]
            capacity,
            max_workgroup_size,
            #[cfg(target_os = "macos")]
            threadgroup_probe,
            image_pool: ImagePool::default(),
            tc_lut_cache: std::sync::Mutex::new(None),
            resident_inputs: std::sync::Mutex::new(Vec::new()),
            // SPEKTRAFILM_DIFFUSION_GRID_BUDGET (bytes) tries a limit natively.
            diffusion_grid_budget: std::sync::atomic::AtomicU64::new(
                std::env::var("SPEKTRAFILM_DIFFUSION_GRID_BUDGET").ok().and_then(|v| v.parse().ok()).unwrap_or(0),
            ),
            film_cache: std::sync::Mutex::new(Vec::new()),
            film_cache_budget,
            film_cache_hits: std::sync::atomic::AtomicU64::new(0),
        })
    }

    /// Blur `img` with every sigma in `sigmas` on the GPU, like the CPU's
    /// `gaussian_blur` (`gaussian_blur_channel` per channel: FIR with
    /// `radius = int(3σ + 0.5)` below σ = 3, the recursive filter above).
    /// One upload, one command buffer, one readback per sigma.
    pub fn gaussian_blur_multi_gpu(&self, img: &ImageBuf, sigmas: &[f32]) -> Vec<ImageBuf> {
        assert!(!sigmas.is_empty(), "gaussian_blur_multi_gpu: empty sigmas");
        let (w, h) = (img.width, img.height);
        let img_bytes = (w as u64) * (h as u64) * 3 * 4;
        let make_buf = |label: &str| {
            self.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some(label),
                size: img_bytes,
                usage: wgpu::BufferUsages::STORAGE | wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::COPY_SRC,
                mapped_at_creation: false,
            })
        };
        let buf_in = make_buf("blur_multi_in");
        let buf_mid = make_buf("blur_multi_mid");
        let buf_out = make_buf("blur_multi_out");
        self.queue.write_buffer(&buf_in, 0, bytemuck::cast_slice(&scalars_to_f32(&img.data)));
        // One readback per sigma: a single combined buffer could exceed the
        // per-buffer limit at large sizes.
        let readbacks: Vec<_> = (0..sigmas.len())
            .map(|i| {
                self.device.create_buffer(&wgpu::BufferDescriptor {
                    label: Some(&format!("blur_multi_readback_{i}")),
                    size: img_bytes,
                    usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
                    mapped_at_creation: false,
                })
            })
            .collect();
        let mut encoder = self.device.create_command_encoder(&Default::default());
        let mut blurs = Vec::with_capacity(sigmas.len());
        for (i, &sigma) in sigmas.iter().enumerate() {
            if sigma > 0.0 {
                let blur = build_ref_blur(&self.device, self, w, h, &buf_in, &buf_mid, &buf_out, [sigma; 3], [1.0; 3], false, "blur_multi");
                blur.encode(&mut encoder);
                blurs.push(blur);
                encoder.copy_buffer_to_buffer(&buf_out, 0, &readbacks[i], 0, img_bytes);
            } else {
                encoder.copy_buffer_to_buffer(&buf_in, 0, &readbacks[i], 0, img_bytes);
            }
        }
        self.queue.submit(Some(encoder.finish()));
        for rb in &readbacks {
            rb.slice(..).map_async(wgpu::MapMode::Read, |r| r.unwrap());
        }
        self.device.poll(wgpu::Maintain::Wait);
        readbacks
            .iter()
            .map(|rb| {
                let out: Vec<f32> = bytemuck::cast_slice(&rb.slice(..).get_mapped_range()).to_vec();
                rb.unmap();
                ImageBuf::from_data(w, h, f32_to_scalars(out))
            })
            .collect()
    }
}

#[cfg(feature = "wgpu-backend")]
impl ComputeBackend for WgpuBackend {
    fn colorspace_convert(&self, img: &ImageBuf, matrix: &[[f32; 3]; 3]) -> ImageBuf {
        cpu_backend::CpuBackend.colorspace_convert(img, matrix)
    }
    fn cctf_encode_srgb(&self, img: &ImageBuf) -> ImageBuf {
        cpu_backend::CpuBackend.cctf_encode_srgb(img)
    }
    fn cctf_decode_srgb(&self, img: &ImageBuf) -> ImageBuf {
        cpu_backend::CpuBackend.cctf_decode_srgb(img)
    }
    fn gaussian_blur(&self, img: &ImageBuf, sigma: f32) -> ImageBuf {
        if sigma <= 0.0 {
            return img.clone();
        }
        self.gaussian_blur_multi_gpu(img, &[sigma]).pop().unwrap()
    }
    fn gaussian_blur_multi(&self, img: &ImageBuf, sigmas: &[f32]) -> Vec<ImageBuf> {
        if sigmas.is_empty() {
            return Vec::new();
        }
        self.gaussian_blur_multi_gpu(img, sigmas)
    }
    fn table_lookup(&self, img: &ImageBuf, table_x: &[f32], table_y: &[[f32; 3]]) -> ImageBuf {
        cpu_backend::CpuBackend.table_lookup(img, table_x, table_y)
    }
    fn lut3d_interp(&self, img: &ImageBuf, lut: &Lut3D) -> ImageBuf {
        cpu_backend::CpuBackend.lut3d_interp(img, lut)
    }

    fn scan_spectral(
        &self,
        density_cmy: &ImageBuf,
        channel_density: &[[f64; 3]],
        base_density: &[f64],
        illuminant: &[f64],
        normalization: f64,
        cat: &[[f64; 3]; 3],
        xyz_to_rgb: &[[f64; 3]; 3],
    ) -> ImageBuf {
        // GPU live-preview path collapses CAT and XYZ→RGB into a single
        // matrix — small precision drop acceptable for preview, matches
        // the same trade-off as `hanatos2025_rgb_to_raw`.
        let combined: [[f64; 3]; 3] = {
            let mut out = [[0.0f64; 3]; 3];
            for i in 0..3 {
                for j in 0..3 {
                    out[i][j] = xyz_to_rgb[i][0] * cat[0][j]
                        + xyz_to_rgb[i][1] * cat[1][j]
                        + xyz_to_rgb[i][2] * cat[2][j];
                }
            }
            out
        };
        let xyz_to_rgb = &combined;
        let n_wl = channel_density.len();
        let n_pixels = density_cmy.pixel_count() as u32;

        // Pack uniform params — mat3x3 in WGSL std140 is 3 columns of vec4.
        // GPU shaders are f32-only: cast precision-preserved inputs at the shader boundary.
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct Params {
            width: u32,
            height: u32,
            n_wavelengths: u32,
            normalization: f32,
            col0: [f32; 4],
            col1: [f32; 4],
            col2: [f32; 4],
            bw: [f32; 4],
        }

        let params = Params {
            width: density_cmy.width,
            height: density_cmy.height,
            n_wavelengths: n_wl as u32,
            normalization: normalization as f32,
            col0: [
                xyz_to_rgb[0][0] as f32,
                xyz_to_rgb[1][0] as f32,
                xyz_to_rgb[2][0] as f32,
                0.0,
            ],
            col1: [
                xyz_to_rgb[0][1] as f32,
                xyz_to_rgb[1][1] as f32,
                xyz_to_rgb[2][1] as f32,
                0.0,
            ],
            col2: [
                xyz_to_rgb[0][2] as f32,
                xyz_to_rgb[1][2] as f32,
                xyz_to_rgb[2][2] as f32,
                0.0,
            ],
            // Standalone scan path carries no B&W remap (the resident chain
            // is the only caller that sets it). Identity / disabled.
            // w=1: skip the shader clamp — the per-stage CPU callers
            // (glare, gamut compression, blur/unsharp) expect the
            // unclamped scan RGB, exactly like `scan_spectral_cpu` returns;
            // the final encoding happens at the end of the scanning stage.
            bw: [1.0, 0.0, 0.0, 1.0],
        };

        // GPU shaders are f32-only — narrow f64 inputs at the shader boundary.
        // Metal's compiler runs fast-math (no-NaN assumption), so we sanitize CPU-side:
        // any wavelength with a NaN input has its `base_density` bumped to +1000 so
        // `pow(10, -d) ≈ 0`, zeroing that wavelength's contribution exactly the same
        // way Python's `density_to_light` zeros NaN-bearing wavelengths.
        let (cd_flat, mut bd) = sanitize_spectral_inputs(channel_density, base_density, n_wl);
        let illu_f32: Vec<f32> = illuminant.iter().map(|&v| v as f32).collect();
        bd.resize(n_wl, 0.0);
        let input_f32 = scalars_to_f32(&density_cmy.data);
        let output_bytes = vec![0u8; n_pixels as usize * 3 * 4];

        let result = self.dispatch_compute(
            include_str!("../../spektrafilm-shaders/wgsl/scan_spectral.wgsl"),
            &[
                GpuBuffer::uniform(bytemuck::bytes_of(&params)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&input_f32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&cd_flat)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&bd)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&illu_f32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&spektrafilm_math::spectral::CMF_X_F32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&spektrafilm_math::spectral::CMF_Y_F32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&spektrafilm_math::spectral::CMF_Z_F32)),
                GpuBuffer::storage_rw(&output_bytes),
            ],
            n_pixels,
            8, // output buffer index
        );

        ImageBuf::from_data(
            density_cmy.width,
            density_cmy.height,
            f32_to_scalars(result),
        )
    }

    fn print_spectral(
        &self,
        density_cmy: &ImageBuf,
        channel_density: &[[f64; 3]],
        base_density: &[f64],
        illuminant: &[f64],
        sensitivity: &[[f64; 3]],
        normalization_factor: f64,
        preflash: [f64; 3],
    ) -> ImageBuf {
        let n_wl = channel_density.len();
        let n_pixels = density_cmy.pixel_count() as u32;

        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct Params {
            width: u32,
            height: u32,
            n_wavelengths: u32,
            normalization_factor: f32,
            preflash: [f32; 3],
            _pad: f32,
        }

        let params = Params {
            width: density_cmy.width,
            height: density_cmy.height,
            n_wavelengths: n_wl as u32,
            normalization_factor: normalization_factor as f32,
            preflash: [preflash[0] as f32, preflash[1] as f32, preflash[2] as f32],
            _pad: 0.0,
        };

        // GPU shaders are f32-only — narrow f64 inputs at the shader boundary.
        // See `sanitize_spectral_inputs` for the NaN-handling story (Metal fast-math).
        let (cd_flat, mut bd) = sanitize_spectral_inputs(channel_density, base_density, n_wl);
        let sens_flat: Vec<f32> = sensitivity
            .iter()
            .flat_map(|r| r.iter().map(|&v| if v.is_nan() { 0.0 } else { v as f32 }))
            .collect();
        bd.resize(n_wl, 0.0);
        let illu_f32: Vec<f32> = illuminant.iter().map(|&v| v as f32).collect();
        let input_f32 = scalars_to_f32(&density_cmy.data);
        let output_bytes = vec![0u8; n_pixels as usize * 3 * 4];

        let result = self.dispatch_compute(
            include_str!("../../spektrafilm-shaders/wgsl/print_spectral.wgsl"),
            &[
                GpuBuffer::uniform(bytemuck::bytes_of(&params)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&input_f32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&cd_flat)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&bd)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&illu_f32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&sens_flat)),
                GpuBuffer::storage_rw(&output_bytes),
            ],
            n_pixels,
            6, // output buffer index
        );

        ImageBuf::from_data(
            density_cmy.width,
            density_cmy.height,
            f32_to_scalars(result),
        )
    }

    fn hanatos2025_rgb_to_raw(
        &self,
        image: &ImageBuf,
        tc_lut: &spektrafilm_math::spectral::TcLut,
        color_space: &str,
        ref_illuminant: &[f32],
        cat16: bool,
        guard: bool,
    ) -> ImageBuf {
        // GPU live-preview path collapses the two-step CAT02 adaptation
        // into a single matmul — small visible-spectrum precision drop
        // that's acceptable for preview. The CPU path keeps the two-step
        // for export bit-parity with Python.
        let rgb_to_adapted_xyz = spektrafilm_math::spectral::build_rgb_to_adapted_xyz(
            color_space,
            ref_illuminant,
            cat16,
        );
        let rgb_to_adapted_xyz = &rgb_to_adapted_xyz;
        let n_pixels = image.pixel_count() as u32;
        let lut_size = tc_lut.size as u32;

        // Pack uniform: mat3x3 in std140 = 3 vec4 columns. f32 only on GPU.
        // WGSL columns are read as columns of the matrix; storing row-major as
        // [col[0], col[1], col[2]] where col[j][i] = mat[i][j].
        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct Params {
            width: u32,
            height: u32,
            lut_size: u32,
            _pad: u32,
            col0: [f32; 4],
            col1: [f32; 4],
            col2: [f32; 4],
        }

        let m = rgb_to_adapted_xyz;
        let params = Params {
            width: image.width,
            height: image.height,
            lut_size,
            _pad: 0,
            col0: [m[0][0] as f32, m[1][0] as f32, m[2][0] as f32, 0.0],
            col1: [m[0][1] as f32, m[1][1] as f32, m[2][1] as f32, 0.0],
            col2: [m[0][2] as f32, m[1][2] as f32, m[2][2] as f32, 0.0],
        };

        // TC LUT data is f64 on disk; narrow to f32 at the GPU boundary.
        let tc_lut_f32: Vec<f32> = tc_lut.data.iter().map(|&v| v as f32).collect();
        let mut input_f32 = scalars_to_f32(&image.data);
        if guard {
            let guard_params = SpectralGuardParams::new(n_pixels, m);
            input_f32 = std::borrow::Cow::Owned(self.dispatch_compute(
                SPECTRAL_GUARD_WGSL,
                &[
                    GpuBuffer::uniform(bytemuck::bytes_of(&guard_params)),
                    GpuBuffer::storage_rw(bytemuck::cast_slice(&input_f32)),
                ],
                n_pixels,
                1,
            ));
        }
        let output_bytes = vec![0u8; n_pixels as usize * 3 * 4];

        let result = self.dispatch_compute(
            include_str!("../../spektrafilm-shaders/wgsl/hanatos2025_rgb_to_raw.wgsl"),
            &[
                GpuBuffer::uniform(bytemuck::bytes_of(&params)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&input_f32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&tc_lut_f32)),
                GpuBuffer::storage_rw(&output_bytes),
            ],
            n_pixels,
            3, // output buffer index
        );

        ImageBuf::from_data(image.width, image.height, f32_to_scalars(result))
    }

    fn density_curve_interp(
        &self,
        log_raw: &ImageBuf,
        log_exposure: &[f64],
        density_curves: &[[f64; 3]],
        gamma_factor: f64,
    ) -> ImageBuf {
        let n_pixels = log_raw.pixel_count() as u32;
        let k = log_exposure.len() as u32;

        #[repr(C)]
        #[derive(Copy, Clone, bytemuck::Pod, bytemuck::Zeroable)]
        struct Params {
            width: u32,
            height: u32,
            k: u32,
            uniform_grid: u32,
            gamma_inv: [f32; 3],
            _pad: f32,
        }
        // Detect uniformly-spaced log_exposure (typical case) to use the fast path.
        let uniform = is_uniform(log_exposure);
        let gamma_inv = if gamma_factor.abs() > 1e-12 {
            (1.0 / gamma_factor) as f32
        } else {
            1.0
        };
        let params = Params {
            width: log_raw.width,
            height: log_raw.height,
            k,
            uniform_grid: if uniform { 1 } else { 0 },
            gamma_inv: [gamma_inv; 3],
            _pad: 0.0,
        };

        let log_exp_f32: Vec<f32> = log_exposure.iter().map(|&v| v as f32).collect();
        let curves_f32: Vec<f32> = density_curves
            .iter()
            .flat_map(|r| r.iter().map(|&v| if v.is_nan() { 0.0 } else { v as f32 }))
            .collect();
        let input_f32 = scalars_to_f32(&log_raw.data);
        let output_bytes = vec![0u8; n_pixels as usize * 3 * 4];

        let result = self.dispatch_compute(
            include_str!("../../spektrafilm-shaders/wgsl/density_curve_interp.wgsl"),
            &[
                GpuBuffer::uniform(bytemuck::bytes_of(&params)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&input_f32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&log_exp_f32)),
                GpuBuffer::storage_ro(bytemuck::cast_slice(&curves_f32)),
                GpuBuffer::storage_rw(&output_bytes),
            ],
            n_pixels,
            4, // output buffer index
        );

        ImageBuf::from_data(log_raw.width, log_raw.height, f32_to_scalars(result))
    }

    fn try_run_film_chain(&self, params: &crate::FilmChainParams<'_>) -> Option<ImageBuf> {
        self.film_chain_capacity(params).ok()?;
        Some(self.run_film_chain(params))
    }

    fn submit_film_chain(
        &self,
        params: &crate::FilmChainParams<'_>,
        output: crate::ChainOutput,
        on_mapped: Box<dyn FnOnce() + Send>,
    ) -> Option<Box<dyn crate::PendingFilmChain>> {
        self.film_chain_capacity(params).ok()?;
        Some(Box::new(self.start_film_chain(params, output, on_mapped)))
    }

    #[cfg(target_os = "linux")]
    fn image_capacity(&self, width: u32, height: u32) -> Result<(), String> {
        self.capacity.image(width, height).map(|_| ())
    }

    #[cfg(target_os = "linux")]
    fn film_chain_capacity(&self, params: &crate::FilmChainParams<'_>) -> Result<(), String> {
        let mut bytes = self.capacity.image(params.image.width, params.image.height)?;
        // Camera and enlarger FFT states are prepared together and remain
        // alive through readback, even though their passes run sequentially.
        for plan in params.diffusion.iter().chain(
            params.enlarger_diffusion.iter().filter(|_| !params.scan_film),
        ) {
            let radius2 = plan.psf.radius.checked_mul(2).ok_or("FFT radius overflow")?;
            let padded = |dimension: u32| -> Result<u32, String> {
                let target = dimension.checked_add(radius2).ok_or("FFT dimension overflow")?;
                // Check before searching for a smooth length; this also keeps
                // fft_size's u32 increments far away from overflow.
                self.capacity.buffer(u64::from(target) * 8, "FFT dimension")?;
                Ok(fft_size(target))
            };
            let grid = u64::from(padded(params.image.width)?)
                * u64::from(padded(params.image.height)?);
            self.capacity.buffer(grid.checked_mul(8).ok_or("FFT buffer overflow")?, "FFT grid")?;
            bytes = grid.checked_mul(20).and_then(|n| bytes.checked_add(n))
                .ok_or("FFT working-set overflow")?;
        }
        self.capacity.working_set(bytes)
    }

    fn release_film_cache(&self) -> u64 {
        let mut bytes = 0;
        for entry in self.film_cache.lock().unwrap().drain(..) {
            bytes += entry.buffer.size();
            release(&entry.buffer);
        }
        bytes
    }

    fn film_chain_windows(&self) -> bool {
        true
    }

    fn resident_chain_applies_post_scan(&self) -> bool {
        true
    }

    fn is_gpu(&self) -> bool {
        true
    }

    fn name(&self) -> &str {
        "wgpu (GPU)"
    }
}

/// Detects whether a 1D sequence is uniformly spaced (within tight tolerance).
#[cfg(feature = "wgpu-backend")]
fn is_uniform(xs: &[f64]) -> bool {
    if xs.len() < 3 {
        return true;
    }
    let step = (xs[xs.len() - 1] - xs[0]) / (xs.len() as f64 - 1.0);
    let tol = step.abs() * 1e-9 + 1e-12;
    for i in 1..xs.len() {
        let expected = xs[0] + (i as f64) * step;
        if (xs[i] - expected).abs() > tol {
            return false;
        }
    }
    true
}
