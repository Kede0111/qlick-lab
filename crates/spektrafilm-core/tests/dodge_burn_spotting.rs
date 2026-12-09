//! Qlick Lab: dodging and burning at the enlarger, and spotting before the
//! film, through the whole chain, on the CPU and the GPU.

use spektrafilm_core::{
    dodge_burn::{Mask, MaskKind},
    params::RuntimeParams,
    pipeline::{Pipeline, Window},
    profile,
    spotting::Spot,
};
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

fn base() -> RuntimeParams {
    let mut params = RuntimeParams::default();
    params.camera.auto_exposure = false;
    params.film_render.grain.active = false;
    params.film_render.glare.active = false;
    params.print_render.glare.active = false;
    params
}

/// A ramp of greys, left dark to right light, with some colour.
fn image(w: u32, h: u32) -> ImageBuf {
    let data = (0..w * h)
        .flat_map(|i| {
            let (x, y) = ((i % w) as f64 / (w - 1) as f64, (i / w) as f64 / (h - 1) as f64);
            let level = 0.01 + 0.8 * x * x;
            [level * (0.8 + 0.2 * y), level, level * (1.0 - 0.2 * y)]
        })
        .map(from_f64)
        .collect();
    ImageBuf::from_data(w, h, data)
}

/// A card over the whole frame, or its left half.
fn card(stops: f64, right: f64) -> Mask {
    Mask {
        kind: MaskKind::Card,
        points: vec![[-0.5, -0.5], [right, -0.5], [right, 1.5], [-0.5, 1.5]],
        stops,
        height: 0.0,
        ..Mask::default()
    }
}

fn largest_difference(a: &ImageBuf, b: &ImageBuf) -> f64 {
    a.data.iter().zip(&b.data).map(|(a, b)| (*a as f64 - *b as f64).abs()).fold(0.0, f64::max)
}

fn luminance(image: &ImageBuf, x: u32, y: u32) -> f64 {
    let p = image.get(x, y);
    0.2126 * p[0] as f64 + 0.7152 * p[1] as f64 + 0.0722 * p[2] as f64
}

#[test]
fn no_masks_and_no_spots_print_as_before() {
    let plain = pipeline(base()).process(image(48, 32), &CpuBackend);
    let mut params = base();
    params.dodge_burn.masks = vec![Mask { enabled: false, ..card(2.0, 1.5) }];
    params.spotting.spots = Vec::new();
    assert_eq!(pipeline(params).process(image(48, 32), &CpuBackend).data, plain.data);
}

#[test]
fn a_burn_over_the_whole_print_is_the_enlarger_exposed_longer() {
    for stops in [1.0, -1.0, 4.0] {
        let mut burnt = base();
        burnt.dodge_burn.masks = vec![card(stops, 1.5)];
        let mut longer = base();
        longer.enlarger.print_exposure *= 2f32.powf(stops as f32);
        let a = pipeline(burnt).process(image(48, 32), &CpuBackend);
        let b = pipeline(longer).process(image(48, 32), &CpuBackend);
        assert!(largest_difference(&a, &b) < 1e-4, "{stops} stops: {}", largest_difference(&a, &b));
    }
}

#[test]
fn a_burn_rolls_down_to_paper_black_and_a_dodge_up_to_paper_white() {
    let shade = |stops: f64| {
        let mut params = base();
        params.dodge_burn.masks = vec![card(stops, 1.5)];
        let out = pipeline(params).process(image(48, 32), &CpuBackend);
        luminance(&out, 24, 16)
    };
    let levels: Vec<f64> = [-4.0, -2.0, -1.0, 0.0, 1.0, 2.0, 4.0].into_iter().map(shade).collect();
    assert!(levels.windows(2).all(|w| w[1] < w[0]), "{levels:?}");
    // Each stop more moves the print less as it nears the paper's black.
    let (first, last) = (levels[3] - levels[4], levels[5] - levels[6]);
    assert!(last < first, "{levels:?}");
    assert!(levels[6] < 0.06 && levels[0] > 0.6, "{levels:?}");
}

/// A harder filter over the whole print spreads its tones about mid grey, a softer one gathers them.
#[test]
fn a_harder_grade_spreads_the_tones_and_a_softer_one_gathers_them() {
    let spread = |grade: f64| {
        let mut params = base();
        params.dodge_burn.masks = vec![Mask { grade, ..card(0.0, 1.5) }];
        let out = pipeline(params).process(image(48, 32), &CpuBackend);
        (luminance(&out, 6, 16), luminance(&out, 22, 16), luminance(&out, 46, 16))
    };
    let (dark, mid, light) = spread(0.0);
    let (hard_dark, hard_mid, hard_light) = spread(2.0);
    let (soft_dark, _, soft_light) = spread(-2.0);
    assert!(hard_dark < dark && hard_light > light, "{dark} {light} → {hard_dark} {hard_light}");
    assert!(soft_dark > dark && soft_light < light, "{dark} {light} → {soft_dark} {soft_light}");
    // Mid grey moves least.
    assert!((hard_mid - mid).abs() < (hard_dark - dark).abs().max((hard_light - light).abs()));
}

#[test]
fn half_a_burn_leaves_the_other_half() {
    let plain = pipeline(base()).process(image(64, 32), &CpuBackend);
    let mut params = base();
    params.dodge_burn.masks = vec![card(1.0, 0.5)];
    let out = pipeline(params).process(image(64, 32), &CpuBackend);
    assert!(luminance(&out, 10, 16) < luminance(&plain, 10, 16) - 0.005);
    assert!((luminance(&out, 60, 16) - luminance(&plain, 60, 16)).abs() < 1e-6);
}

#[test]
fn a_spot_before_the_film_takes_a_speck_out_of_the_print() {
    let (w, h) = (120u32, 80u32);
    let clean = ImageBuf::from_data(w, h, vec![from_f64(0.18); (w * h * 3) as usize]);
    let mut speck = clean.clone();
    for y in 36..44 {
        for x in 56..64 {
            let i = ((y * w + x) * 3) as usize;
            for c in 0..3 {
                speck.data[i + c] = from_f64(0.04);
            }
        }
    }
    let plain = pipeline(base()).process(clean, &CpuBackend);
    let marked = pipeline(base()).process(speck.clone(), &CpuBackend);
    assert!(largest_difference(&marked, &plain) > 0.05);
    let mut params = base();
    params.spotting.spots = vec![Spot { x: 60.0 / w as f64, y: 40.0 / h as f64, radius: 7.0 / w as f64, ..Spot::default() }];
    let mended = pipeline(params).process(speck, &CpuBackend);
    assert!(largest_difference(&mended, &plain) < 0.01, "{}", largest_difference(&mended, &plain));
}

#[test]
fn dodging_and_spotting_on_the_gpu_match_the_cpu() {
    let Some(gpu) = WgpuBackend::new() else {
        assert!(std::env::var_os("SPEKTRAFILM_REQUIRE_GPU").is_none(), "no GPU adapter, and SPEKTRAFILM_REQUIRE_GPU is set");
        eprintln!("no GPU adapter available; skipping");
        return;
    };
    let mut params = base();
    params.dodge_burn.masks = vec![
        Mask { kind: MaskKind::Wand, points: vec![[0.3, 0.5]], radii: [0.2, 0.1], angle: 30.0, stops: -1.0, height: 0.03, ..Mask::default() },
        Mask { kind: MaskKind::Gradient, points: vec![[0.5, 0.0], [0.5, 0.6]], stops: 0.7, ..Mask::default() },
        Mask { kind: MaskKind::Wand, points: vec![[0.75, 0.6]], radii: [0.2, 0.2], stops: 0.3, grade: 1.5, height: 0.02, ..Mask::default() },
    ];
    params.spotting.spots = vec![Spot { x: 0.7, y: 0.4, radius: 0.04, source: Some([0.6, 0.4]), ..Spot::default() }];
    let pipe = pipeline(params);
    let (w, h) = (96, 64);
    let cpu = pipe.process(image(w, h), &CpuBackend);
    let on_gpu = pipe.process(image(w, h), &gpu);
    let max = largest_difference(&cpu, &on_gpu);
    eprintln!("max |gpu - cpu| {max:.3e}");
    assert!(max < 2e-4, "GPU {max:.3e} from the CPU");

    // A part of the frame, developed alone, is that part of the whole.
    let whole = pipe.clone().process_resident_borrowed(&image(w, h), &gpu).unwrap();
    let window = Window { x: 40, y: 24, width: 24, height: 16 };
    let grown = window.grown(pipe.window_margin(w, h).min(12), (w, h));
    if let Some(part) = pipe.with_window(Some(grown)).process_resident_borrowed(&image(w, h), &gpu) {
        let inner = Window { x: window.x - grown.x, y: window.y - grown.y, ..window };
        let (part, expected) = (inner.cut(&part), window.cut(&whole));
        let max = largest_difference(&part, &expected);
        assert!(max < 1e-4, "window {max:.3e}");
    }
}
