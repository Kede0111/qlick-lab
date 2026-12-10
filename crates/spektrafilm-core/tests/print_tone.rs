//! Qlick Lab: Tone on the print (`print_render.tone`): the paper grade, and
//! Brightness, Shadows and Highlights on the print's lightness.

use spektrafilm_core::params::RuntimeParams;
use spektrafilm_core::pipeline::Pipeline;
use spektrafilm_core::print_tone::{self, PaperScale, ToneTable};
use spektrafilm_core::profile::{self, Profile};
use spektrafilm_gpu::cpu_backend::CpuBackend;
use spektrafilm_math::image::ImageBuf;
use spektrafilm_math::precision::{from_f64, to_f64};
use std::path::PathBuf;

fn data() -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../data")
}

fn paper() -> Profile {
    profile::load_profile_by_name(&data(), "kodak_portra_endura").unwrap()
}

/// The paper's curves as the print develops them with `params`.
fn curves(params: &RuntimeParams) -> (Vec<f64>, Vec<[f64; 3]>) {
    let paper = paper();
    let log_exposure = paper.log_exposure_f64();
    let curves = print_tone::paper_curves(&paper, params, &log_exposure);
    (log_exposure, curves)
}

fn on_print(brightness: f64, shadows: f64, highlights: f64) -> RuntimeParams {
    let mut params = RuntimeParams::default();
    params.print_render.tone.mode = print_tone::PRINT.into();
    (params.print_render.tone.brightness, params.print_render.tone.shadows, params.print_render.tone.highlights) =
        (brightness, shadows, highlights);
    params
}

const EXTREMES: [f64; 3] = [-100.0, 0.0, 100.0];

#[test]
fn every_control_at_zero_leaves_the_print_as_it_is() {
    let params = on_print(0.0, 0.0, 0.0);
    let (log_exposure, graded) = curves(&params);
    let (_, plain) = curves(&RuntimeParams::default());
    assert_eq!(graded, plain, "Contrast 0 is the paper's own grade");
    assert!(ToneTable::new(&params, &graded, &log_exposure).is_none());
    assert_eq!(print_tone::grade_slope(0.0), 1.0);
}

/// A frame through the whole chain: with the print's controls at 0, Tone on
/// the print develops exactly as on the scene; the scene's and the print's
/// tone stack whichever is shown.
#[test]
fn print_mode_at_zero_renders_as_scene_mode_and_both_tones_stack() {
    let dir = data();
    let pipeline = |params: RuntimeParams| {
        Pipeline::new_with_spectral(
            profile::load_profile_by_name(&dir, "kodak_portra_400").unwrap(),
            paper(),
            params,
            &dir,
        )
        .unwrap()
    };
    let (w, h) = (24u32, 16u32);
    let frame = ImageBuf::from_data(
        w,
        h,
        (0..w * h * 3).map(|i| from_f64(0.02 + 0.9 * ((i * 37 % 101) as f64 / 101.0).powi(2))).collect(),
    );
    let mut scene = RuntimeParams::default();
    scene.camera.auto_exposure = false;
    let render = |params: &RuntimeParams| pipeline(params.clone()).process(frame.clone(), &CpuBackend).data;
    let base = render(&scene);

    let mut print = scene.clone();
    print.print_render.tone.mode = print_tone::PRINT.into();
    assert_eq!(render(&print), base, "the print's controls at 0");

    let mut scene_toned = scene.clone();
    scene_toned.prep.contrast = 60.0;
    scene_toned.prep.shadows = -40.0;
    let scene_only = render(&scene_toned);
    assert_ne!(scene_only, base, "the scene's tone changes the print");
    let mut shown_on_print = scene_toned.clone();
    shown_on_print.print_render.tone.mode = print_tone::PRINT.into();
    assert_eq!(render(&shown_on_print), scene_only, "the mode only picks what Develop shows");

    let mut print_toned = scene.clone();
    print_toned.print_render.tone.contrast = 60.0;
    print_toned.print_render.tone.brightness = 50.0;
    let print_only = render(&print_toned);
    assert_ne!(print_only, base, "the print's tone applies with the scene shown");

    let mut both = scene_toned.clone();
    both.print_render.tone.contrast = 60.0;
    both.print_render.tone.brightness = 50.0;
    let stacked = render(&both);
    assert!(stacked != scene_only && stacked != print_only, "the two tones stack");

    let mut scanned = both.clone();
    scanned.io.scan_film = true;
    let mut scanned_scene = scene_toned.clone();
    scanned_scene.io.scan_film = true;
    assert_eq!(render(&scanned), render(&scanned_scene), "a scanned film has no print to tone");

    let mut graded = print.clone();
    graded.print_render.tone.contrast = 60.0;
    assert_ne!(render(&graded), base, "a grade changes the print");
}

#[test]
fn the_grade_scales_the_curve_about_mid_grey() {
    let mut params = on_print(0.0, 0.0, 0.0);
    params.print_render.tone.contrast = 100.0;
    let (log_exposure, hard) = curves(&params);
    params.print_render.tone.contrast = -100.0;
    let (_, soft) = curves(&params);
    let (_, plain) = curves(&RuntimeParams::default());
    let mid = log_exposure.iter().position(|&x| x.abs() < 1e-9 || x > 0.0).unwrap();
    let mean = |row: [f64; 3]| (row[0] + row[1] + row[2]) / 3.0;
    if log_exposure[mid].abs() < 1e-9 {
        assert!((mean(hard[mid]) - mean(plain[mid])).abs() < 1e-9, "mid-grey prints as before");
    }
    // Half a stop of log exposure either side: harder spans more density, softer less.
    let at = |curves: &[[f64; 3]], x: f64| {
        let i = log_exposure.iter().position(|&v| v >= x).unwrap();
        mean(curves[i])
    };
    let span = |curves: &[[f64; 3]]| at(curves, 0.3) - at(curves, -0.3);
    assert!(span(&hard) > span(&plain) * 1.3, "hard {} plain {}", span(&hard), span(&plain));
    assert!(span(&soft) < span(&plain) * 0.8, "soft {} plain {}", span(&soft), span(&plain));
    assert_eq!(print_tone::grade_slope(100.0), 1.6);
    assert_eq!(print_tone::grade_slope(-100.0), 0.6);
    assert!((print_tone::grade_contrast(1.3) - 50.0).abs() < 1e-9);
}

/// At every extreme the print keeps its order of tones, and neither paper
/// black nor paper white moves.
#[test]
fn no_tone_reverses_and_paper_black_and_white_hold() {
    for b in EXTREMES {
        for s in EXTREMES {
            for h in EXTREMES {
                for contrast in EXTREMES {
                    let mut params = on_print(b, s, h);
                    params.print_render.tone.contrast = contrast;
                    let (log_exposure, curves) = curves(&params);
                    let Some(table) = ToneTable::new(&params, &curves, &log_exposure) else {
                        assert!(b == 0.0 && s == 0.0 && h == 0.0);
                        continue;
                    };
                    let scale = PaperScale::new(&curves).unwrap();
                    let label = format!("b {b} s {s} h {h} c {contrast}");
                    assert_eq!(table.offset(scale.white), 0.0, "paper white, {label}");
                    assert_eq!(table.offset(scale.black), 0.0, "paper black, {label}");
                    let n = 4000;
                    let mut last = f64::NEG_INFINITY;
                    for i in 0..=n {
                        let d = scale.white + (scale.black - scale.white) * i as f64 / n as f64;
                        let out = d + table.offset(d);
                        assert!(out > last, "{label}: {out} after {last} at {d}");
                        last = out;
                    }
                }
            }
        }
    }
}

/// One offset on the three layers: the differences between them, which
/// carry the hue, hold.
#[test]
fn the_hue_holds() {
    let params = on_print(80.0, -60.0, 50.0);
    let (log_exposure, curves) = curves(&params);
    let table = ToneTable::new(&params, &curves, &log_exposure).unwrap();
    let pixels: Vec<[f64; 3]> = vec![[0.3, 0.35, 0.25], [0.9, 1.0, 0.8], [1.6, 1.5, 1.7], [0.12, 0.2, 0.15]];
    let mut image = ImageBuf::from_data(4, 1, pixels.iter().flatten().map(|&v| from_f64(v)).collect());
    table.apply(&mut image);
    let mut moved = false;
    for (before, after) in pixels.iter().zip(image.data.chunks_exact(3)) {
        let after = [to_f64(after[0]), to_f64(after[1]), to_f64(after[2])];
        moved |= (after[0] - before[0]).abs() > 1e-4;
        for (c, d) in [(0, 1), (1, 2)] {
            assert!(((after[c] - after[d]) - (before[c] - before[d])).abs() < 1e-5, "{before:?} → {after:?}");
        }
    }
    assert!(moved, "the controls move the print");
}

/// Each control works where it says: Brightness most at mid-grey, Shadows
/// in the shadows and not past mid-grey, Highlights in the highlights and
/// not below it. Above 0 lightens (less density).
#[test]
fn each_control_works_in_its_own_zone() {
    let (log_exposure, plain) = curves(&RuntimeParams::default());
    let scale = PaperScale::new(&plain).unwrap();
    let mid = {
        let i = log_exposure.iter().position(|&x| x >= 0.0).unwrap();
        (plain[i][0] + plain[i][1] + plain[i][2]) / 3.0
    };
    let lightness_change = |params: &RuntimeParams, l: f64| {
        let table = ToneTable::new(params, &plain, &log_exposure).unwrap();
        let d = scale.density(l);
        scale.lightness(d + table.offset(d)) - l
    };
    let mid_l = scale.lightness(mid);
    let brightness = on_print(100.0, 0.0, 0.0);
    assert!(lightness_change(&brightness, mid_l) > 0.08);
    assert!(lightness_change(&brightness, mid_l) > lightness_change(&brightness, 0.1));
    assert!(lightness_change(&brightness, mid_l) > lightness_change(&brightness, 0.95));

    let shadows = on_print(0.0, 100.0, 0.0);
    assert!(lightness_change(&shadows, 0.1) > 0.04);
    assert!(lightness_change(&shadows, mid_l).abs() < 0.01, "{}", lightness_change(&shadows, mid_l));

    let highlights = on_print(0.0, 0.0, -100.0);
    assert!(lightness_change(&highlights, 0.9) < -0.03);
    assert!(lightness_change(&highlights, mid_l).abs() < 0.01, "{}", lightness_change(&highlights, mid_l));
}

/// The meter: a frame with too much range is printed softer, a flat one
/// harder; a dense print gets less time, a thin one more, but a night frame
/// whose lights already print near white keeps its dark.
#[test]
fn the_print_meter_grades_and_brightens() {
    let (log_exposure, plain) = curves(&RuntimeParams::default());
    let frame = |f: &dyn Fn(usize, usize) -> f64| {
        let (w, h) = (64usize, 40usize);
        let data = (0..h).flat_map(|y| (0..w).flat_map(move |x| [f(x, y); 3])).map(from_f64).collect();
        ImageBuf::from_data(w as u32, h as u32, data)
    };
    let texture = |x: usize, y: usize| ((x * 7 + y * 13) % 5) as f64 * 0.03;
    let wide = frame(&|x, y| -1.2 + 2.4 * x as f64 / 63.0 + texture(x, y));
    let flat = frame(&|x, y| -0.1 + 0.2 * x as f64 / 63.0 + texture(x, y));
    let meter = |f: &ImageBuf| print_tone::meter(f, &plain, &log_exposure).unwrap();
    assert!(meter(&wide).contrast < -20.0, "{:?}", meter(&wide));
    let hard = meter(&flat).contrast;
    assert!(hard > 30.0 && hard <= 67.0, "flat: {hard}");

    let dark = frame(&|x, y| 0.4 + 0.3 * x as f64 / 63.0 + texture(x, y));
    let light = frame(&|x, y| -0.7 + 0.3 * x as f64 / 63.0 + texture(x, y));
    // Less time prints lighter on a negative paper.
    let stops = |f: &ImageBuf| meter(f).exposure_stops;
    assert!(stops(&dark) < -0.5, "a dense print gets less time: {}", stops(&dark));
    assert!(stops(&light) > 0.5, "a thin print gets more: {}", stops(&light));
    let centred = frame(&|x, y| -0.21 + 0.3 * x as f64 / 63.0 + texture(x, y));
    assert!(stops(&centred).abs() < 0.15, "{}", stops(&centred));
    // Lights near paper white in one frame of twenty.
    let night = frame(&|x, y| if (x + y * 3) % 20 == 0 { -1.6 } else { 0.4 + 0.3 * x as f64 / 63.0 + texture(x, y) });
    assert!(stops(&night) > stops(&dark) / 2.0, "night {} dark {}", stops(&night), stops(&dark));
}
