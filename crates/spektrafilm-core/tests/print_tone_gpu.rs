//! Qlick Lab: the GPU-resident chain prints Tone on the print as the CPU
//! does: the paper grade and the print's lightness table.

use spektrafilm_core::{params::RuntimeParams, pipeline::Pipeline, print_tone, profile};
use spektrafilm_gpu::{cpu_backend::CpuBackend, wgpu_backend::WgpuBackend};
use spektrafilm_math::{image::ImageBuf, precision::from_f64};
use std::path::Path;

fn pipeline(params: RuntimeParams) -> Pipeline {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    Pipeline::new_with_spectral(
        profile::load_profile_by_name(&data, "kodak_portra_400").unwrap(),
        profile::load_profile_by_name(&data, "kodak_portra_endura").unwrap(),
        params,
        &data,
    )
    .unwrap()
}

fn image() -> ImageBuf {
    let (w, h) = (96u32, 64u32);
    let data = (0..w * h)
        .flat_map(|i| {
            let (x, y) = ((i % w) as f64 / (w - 1) as f64, (i / w) as f64 / (h - 1) as f64);
            let level = 0.002 + 1.4 * x * x;
            [level * (0.3 + 0.7 * y), level * (1.0 - 0.6 * y), level * (0.2 + 0.8 * (1.0 - x) * y)]
        })
        .map(from_f64)
        .collect();
    ImageBuf::from_data(w, h, data)
}

#[test]
fn print_tone_on_the_gpu_matches_the_cpu() {
    let Some(gpu) = WgpuBackend::new() else {
        assert!(std::env::var_os("SPEKTRAFILM_REQUIRE_GPU").is_none(), "no GPU adapter, and SPEKTRAFILM_REQUIRE_GPU is set");
        eprintln!("no GPU adapter available; skipping");
        return;
    };
    let mut base = RuntimeParams::default();
    base.camera.auto_exposure = false;
    base.film_render.grain.active = false;
    base.film_render.glare.active = false;
    base.print_render.glare.active = false;
    let plain = pipeline(base.clone());
    let plain_cpu = plain.process(image(), &CpuBackend);
    for (contrast, brightness, shadows, highlights) in [(60.0, 0.0, 0.0, 0.0), (-40.0, 50.0, 70.0, -60.0), (0.0, -80.0, -50.0, 90.0)] {
        let mut params = base.clone();
        let tone = &mut params.print_render.tone;
        tone.mode = print_tone::PRINT.into();
        (tone.contrast, tone.brightness, tone.shadows, tone.highlights) = (contrast, brightness, shadows, highlights);
        let pipe = pipeline(params);
        let cpu = pipe.process(image(), &CpuBackend);
        let gpu_out = pipe.process(image(), &gpu);
        let max = cpu.data.iter().zip(&gpu_out.data).map(|(a, b)| (*a as f64 - *b as f64).abs()).fold(0.0, f64::max);
        let moved = cpu.data.iter().zip(&plain_cpu.data).map(|(a, b)| (*a as f64 - *b as f64).abs()).fold(0.0, f64::max);
        let case = format!("contrast {contrast} brightness {brightness} shadows {shadows} highlights {highlights}");
        eprintln!("{case}: max |gpu - cpu| {max:.3e}, moved {moved:.3}");
        assert!(moved > 0.01, "{case}: the print didn't change");
        assert!(max < 1e-4, "{case}: GPU {max:.3e} from the CPU");
    }
}
