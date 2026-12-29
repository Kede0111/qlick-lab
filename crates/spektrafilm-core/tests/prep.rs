//! Prep's scene-space contract and its placement on every rendering path.
use spektrafilm_core::{
    params::RuntimeParams,
    pipeline::Pipeline,
    prep::{self, PrepParams},
    profile,
};
use spektrafilm_gpu::{
    ChainOutput, ChainResult, cpu_backend::CpuBackend, wgpu_backend::WgpuBackend,
};
use spektrafilm_math::{
    colorspace::{RgbColourspace, SRGB, icc_rgb_to_rgb, mat3_vec_f64},
    image::ImageBuf,
    precision::{from_f32, from_f64, to_f64},
};
use std::path::Path;

fn image() -> ImageBuf {
    ImageBuf::from_data(
        48,
        32,
        (0..48 * 32)
            .flat_map(|i| {
                let x = (i % 48) as f64 / 47.;
                let y = (i / 48) as f64 / 31.;
                [0.04 + x * 1.1, 0.03 + x * y, 0.06 + y * 0.6]
            })
            .map(from_f64)
            .collect(),
    )
}
fn controls() -> PrepParams {
    PrepParams {
        exposure_ev: 0.65,
        highlights: -130.,
        shadows: 32.,
        contrast: 18.,
        lift: -3.,
        gain: 6.,
        color_boost: 15.,
        saturation: -12.,
        midtone_detail: 27.,
        mixer_saturation: [10., 0., 0., -20., 0., 0., 0., 0.],
        mixer_luminance: [0., 0., 0., 0., 0., -30., 0., 0.],
        ..Default::default()
    }
}
fn compare(a: &ImageBuf, b: &ImageBuf, tolerance: f64) {
    assert_eq!((a.width, a.height), (b.width, b.height));
    let max = a
        .data
        .iter()
        .zip(&b.data)
        .map(|(a, b)| (to_f64(*a) - to_f64(*b)).abs())
        .fold(0f64, f64::max);
    assert!(max <= tolerance, "maximum error {max} exceeds {tolerance}");
    assert!(a.data.iter().all(|v| v.is_finite()));
}
#[test]
fn old_settings_and_neutral_prep_are_bit_exact() {
    let old: RuntimeParams = serde_json::from_str("{}").unwrap();
    assert!(old.prep.is_identity());
    let partial: PrepParams = serde_json::from_str(r#"{"shadows":20}"#).unwrap();
    assert_eq!(partial.shadows, 20.);
    assert_eq!(partial.gain, 0.);
    assert_eq!(partial.exposure_ev, 0.);
    let mut frame = ImageBuf::from_data(
        2,
        1,
        [-0., -0.25, 100., 0.18, 0., 9.].map(from_f64).to_vec(),
    );
    let bits = frame.data.iter().map(|v| v.to_bits()).collect::<Vec<_>>();
    let ptr = frame.data.as_ptr();
    prep::apply_linear(&mut frame, &old.prep, "ProPhoto RGB").unwrap();
    assert_eq!(ptr, frame.data.as_ptr());
    assert_eq!(
        bits,
        frame.data.iter().map(|v| v.to_bits()).collect::<Vec<_>>()
    );
}
#[test]
fn controls_reject_invalid_settings_and_keep_signed_hdr() {
    for p in [
        PrepParams {
            exposure_ev: 8.01,
            ..Default::default()
        },
        PrepParams {
            exposure_ev: f32::INFINITY,
            ..Default::default()
        },
        PrepParams {
            highlights: -180.1,
            ..Default::default()
        },
        PrepParams {
            gain: 101.,
            ..Default::default()
        },
        PrepParams {
            shadows: f32::NAN,
            ..Default::default()
        },
    ] {
        assert!(p.validate().is_err());
    }
    let mut frame = ImageBuf::from_data(
        4,
        1,
        [-0.2, -0.2, -0.2, 0., 0., 0., 8., 8., 8., -0.02, 0.18, 4.]
            .map(from_f64)
            .to_vec(),
    );
    prep::apply_linear(
        &mut frame,
        &PrepParams {
            // -1 EV on the brightest: still above display white.
            highlights: -50.,
            ..Default::default()
        },
        "sRGB",
    )
    .unwrap();
    assert!(frame.data.iter().all(|v| v.is_finite()));
    assert!(frame.data[0] < from_f64(0.));
    assert!(frame.data[6] > from_f64(1.));
}
#[test]
fn placement_only_is_a_signed_hdr_gain_without_a_colour_roundtrip() {
    let source = ImageBuf::from_data(
        2,
        1,
        [-0.0, -0.25, 100.0, 0.18, 0.0, 9.0].map(from_f64).to_vec(),
    );
    for name in ["sRGB", "ProPhoto RGB", "DaVinci Wide Gamut"] {
        let mut frame = source.clone();
        let pointer = frame.data.as_ptr();
        prep::apply_linear(
            &mut frame,
            &PrepParams {
                exposure_ev: 1.0,
                ..Default::default()
            },
            name,
        )
        .unwrap();
        assert_eq!(frame.data.as_ptr(), pointer);
        for (actual, original) in frame.data.iter().zip(&source.data) {
            assert_eq!(actual.to_bits(), (*original * from_f64(2.)).to_bits());
        }
    }
}
#[test]
fn placement_precedes_recovered_controls() {
    let source = image();
    let p = controls();
    let mut actual = source.clone();
    prep::apply_linear(&mut actual, &p, "ProPhoto RGB").unwrap();
    let mut expected = source;
    let gain = from_f64((p.exposure_ev as f64).exp2());
    for v in &mut expected.data {
        *v *= gain;
    }
    prep::apply_linear(
        &mut expected,
        &PrepParams {
            exposure_ev: 0.,
            ..p
        },
        "ProPhoto RGB",
    )
    .unwrap();
    compare(&actual, &expected, 0.);
}
#[test]
fn preparation_agrees_across_d50_d65_and_wide_gamut_inputs() {
    let source = image();
    let mut reference = source.clone();
    prep::apply_linear(&mut reference, &controls(), "sRGB").unwrap();
    for name in [
        "ProPhoto RGB",
        "Display P3",
        "ACES2065-1",
        "DaVinci Wide Gamut",
    ] {
        let space = RgbColourspace::find(name).unwrap();
        let into = icc_rgb_to_rgb(&SRGB, space);
        let back = icc_rgb_to_rgb(space, &SRGB);
        let mut converted = source.clone();
        for p in converted.pixels_mut() {
            p.copy_from_slice(
                &mat3_vec_f64(&into, [to_f64(p[0]), to_f64(p[1]), to_f64(p[2])]).map(from_f64),
            );
        }
        prep::apply_linear(&mut converted, &controls(), name).unwrap();
        for p in converted.pixels_mut() {
            p.copy_from_slice(
                &mat3_vec_f64(&back, [to_f64(p[0]), to_f64(p[1]), to_f64(p[2])]).map(from_f64),
            );
        }
        compare(&converted, &reference, 5e-6);
    }
}
fn pipeline(params: RuntimeParams) -> Pipeline {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    Pipeline::new_with_spectral(
        profile::load_profile_by_name(&dir, "kodak_portra_400").unwrap(),
        profile::load_profile_by_name(&dir, "kodak_portra_endura").unwrap(),
        params,
        &dir,
    )
    .unwrap()
}
fn params() -> RuntimeParams {
    let mut p = RuntimeParams::default();
    p.io.input_color_space = "ProPhoto RGB".into();
    p.io.input_cctf_decoding = true;
    p.camera.exposure_compensation_ev = 0.75;
    p.camera.auto_exposure = true;
    p.enlarger.normalize_print_exposure = false;
    p.enlarger.print_exposure_compensation = false;
    p.film_render.grain.active = false;
    p.film_render.glare.active = false;
    p.print_render.glare.active = false;
    p.prep = controls();
    p
}
// Independently prepare a source to test placement: decode once, apply exposure
// before Prep, then feed a neutral pipeline. Fails for omitted/double Prep,
// wrong transfer placement, exposure applied twice, or different resident input.
fn prepared(source: &ImageBuf, p: &RuntimeParams) -> (ImageBuf, RuntimeParams) {
    let mut frame = source.clone();
    let transfer = RgbColourspace::input(&p.io.input_color_space).cctf;
    for v in &mut frame.data {
        if p.io.input_cctf_decoding {
            *v = from_f64(transfer.decode(to_f64(*v)));
        }
        *v *= from_f64(0.4f64.exp2());
        *v *= from_f32((p.camera.exposure_compensation_ev as f64).exp2() as f32);
    }
    prep::apply_linear(&mut frame, &p.prep, &p.io.input_color_space).unwrap();
    let mut neutral = p.clone();
    neutral.io.input_cctf_decoding = false;
    neutral.camera.auto_exposure = false;
    neutral.camera.exposure_compensation_ev = 0.;
    neutral.prep = Default::default();
    (frame, neutral)
}
#[test]
fn cpu_film_sees_decoded_exposed_prepared_scene_exactly_once() {
    let source = image();
    let p = params();
    let (ready, neutral) = prepared(&source, &p);
    let actual = pipeline(p)
        .with_autoexposure_ev(0.4)
        .process(source, &CpuBackend);
    let expected = pipeline(neutral).process(ready, &CpuBackend);
    compare(&actual, &expected, 1e-6);
}
#[test]
fn resident_and_submitted_gpu_apply_prep_and_invalidate_source_uploads() {
    let Some(gpu) = WgpuBackend::new() else {
        eprintln!("no GPU adapter available; skipping resident Prep integration");
        return;
    };
    let source = image();
    for encoded in [true, false] {
        for variation in 0..5 {
            let mut p = params();
            p.io.input_cctf_decoding = encoded;
            if variation == 0 || variation == 3 {
                p.prep = Default::default();
            }
            if variation == 2 {
                p.prep.shadows = -45.;
            }
            if variation == 4 {
                // Exposure alone: folded into the front pass, not prepared.
                p.prep = PrepParams { exposure_ev: -0.85, ..Default::default() };
            }
            let (ready, neutral) = prepared(&source, &p);
            let pipe = pipeline(p).with_autoexposure_ev(0.4);
            let expected = pipeline(neutral)
                .process_resident_borrowed(&ready, &gpu)
                .expect("GPU resident reference");
            let actual = pipe
                .process_resident_borrowed(&source, &gpu)
                .expect("GPU resident Prep");
            compare(&actual, &expected, 2e-5);
            let pending = pipe
                .submit_resident(&source, Some(123), &gpu, ChainOutput::Scan, Box::new(|| {}))
                .expect("submitted Prep");
            let ChainResult::Scan(actual) = pipe.finish_submitted(pending, &gpu) else {
                panic!("scan result")
            };
            compare(&actual, &expected, 2e-5);
        }
    }
}
#[test]
fn a_prepared_frame_is_reused_only_while_what_prep_reads_is_unchanged() {
    let Some(gpu) = WgpuBackend::new() else {
        eprintln!("no GPU adapter available; skipping prepared-frame reuse");
        return;
    };
    let source = image();
    let bits = |image: &ImageBuf| image.data.iter().map(|v| v.to_bits()).collect::<Vec<_>>();
    let render = |p: &RuntimeParams, frame: Option<&prep::PreparedFrame>| {
        let mut pipe = pipeline(p.clone()).with_autoexposure_ev(0.4);
        if let Some(frame) = frame {
            pipe = pipe.with_prepared_frame(frame.clone());
        }
        bits(&pipe.process_resident_borrowed(&source, &gpu).expect("GPU resident Prep"))
    };
    let frame = prep::PreparedFrame::default();
    let mut edits: Vec<Box<dyn Fn(&mut RuntimeParams)>> = vec![
        Box::new(|_| {}),
        Box::new(|_| {}), // reused
        Box::new(|p| p.enlarger.print_exposure = 1.3), // reused: after Prep
        Box::new(|p| p.camera.exposure_compensation_ev = 0.2),
        Box::new(|p| p.prep.exposure_ev = 0.3),
        Box::new(|p| p.prep.shadows = -45.),
        Box::new(|p| p.io.input_cctf_decoding = false),
        Box::new(|p| p.prep = Default::default()), // neutral: the slot is emptied
    ];
    edits.push(Box::new(|_| {}));
    for edit in &edits {
        let mut p = params();
        edit(&mut p);
        assert_eq!(render(&p, Some(&frame)), render(&p, None));
    }
}

fn grey_ramp() -> ImageBuf {
    // A smooth ramp of greys from deep shadow to bright highlight, wide enough
    // that the guided base follows it.
    let (w, h) = (256usize, 8usize);
    let mut data = Vec::with_capacity(w * h * 3);
    for _ in 0..h {
        for x in 0..w {
            let v = 0.18 * (2f64).powf(-6. + 10. * x as f64 / (w - 1) as f64);
            data.extend([v, v, v].map(from_f64));
        }
    }
    ImageBuf::from_data(w as u32, h as u32, data)
}

fn ramp_out(p: PrepParams) -> Vec<f64> {
    let mut frame = grey_ramp();
    prep::apply_linear(&mut frame, &p, "sRGB").unwrap();
    frame.pixels().take(256).map(|p| to_f64(p[1])).collect()
}

#[test]
fn highlights_and_shadows_keep_mid_grey_and_stay_in_their_zone() {
    let source: Vec<f64> = grey_ramp().pixels().take(256).map(|p| to_f64(p[1])).collect();
    let grey = source.iter().position(|v| *v >= 0.18).unwrap();
    for (highlights, shadows) in [(-100., 0.), (100., 0.), (0., 100.), (0., -100.), (-180., 100.)] {
        let out = ramp_out(PrepParams { highlights, shadows, ..Default::default() });
        // Mid-grey doesn't move by more than a few hundredths of a stop.
        let moved = (out[grey] / source[grey]).log2();
        assert!(moved.abs() < 0.05, "{highlights} {shadows}: mid-grey moved {moved} EV");
        // Still a ramp: no tone overtakes a brighter one.
        assert!(out.windows(2).all(|w| w[1] >= w[0]), "{highlights} {shadows}: not monotonic");
        // Highlights leave the shadows alone, and Shadows the highlights.
        let (dark, bright) = ((out[10] / source[10]).log2(), (out[250] / source[250]).log2());
        if shadows == 0. {
            assert!(dark.abs() < 0.05, "highlights moved the shadows {dark} EV");
            assert!(bright * highlights as f64 > 0. && bright.abs() > 1., "highlights barely moved the highlights: {bright} EV");
        }
        if highlights == 0. {
            assert!(bright.abs() < 0.05, "shadows moved the highlights {bright} EV");
            assert!(dark * shadows as f64 > 0. && dark.abs() > 1., "shadows barely moved the shadows: {dark} EV");
        }
    }
}

#[test]
fn highlights_and_shadows_keep_the_colour() {
    let mut frame = ImageBuf::from_data(
        64,
        1,
        (0..64).flat_map(|_| [0.02, 0.01, 0.005].map(from_f64)).collect(),
    );
    prep::apply_linear(&mut frame, &PrepParams { shadows: 100., ..Default::default() }, "sRGB").unwrap();
    let p: Vec<f64> = frame.pixels().next().unwrap().iter().map(|v| to_f64(*v)).collect();
    assert!(p[0] > 0.03, "shadows didn't lift: {p:?}");
    // The same colour, only brighter: the ratios hold.
    assert!((p[1] / p[0] - 0.5).abs() < 1e-4 && (p[2] / p[0] - 0.25).abs() < 1e-4, "{p:?}");
}

fn mixed(rgb: [f64; 3], p: PrepParams) -> [f64; 3] {
    let mut frame = ImageBuf::from_data(1, 1, rgb.map(from_f64).to_vec());
    prep::apply_linear(&mut frame, &p, "sRGB").unwrap();
    [0, 1, 2].map(|i| to_f64(frame.data[i]))
}
fn luminance(c: [f64; 3]) -> f64 {
    0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
}

#[test]
fn the_mixer_moves_its_own_colour_and_leaves_greys() {
    let red = [0.4, 0.05, 0.04];
    let blue = [0.03, 0.06, 0.4];
    let grey = [0.18, 0.18, 0.18];
    let mut desaturate = PrepParams::default();
    desaturate.mixer_saturation[0] = -100.;
    let out = mixed(red, desaturate.clone());
    assert!((luminance(out) - luminance(red)).abs() < 1e-4, "saturation changed the luminance: {out:?}");
    assert!(out[0] - out[2] < 0.25 * (red[0] - red[2]), "red stayed red: {out:?}");
    let other = mixed(blue, desaturate.clone());
    assert!(other.iter().zip(blue).all(|(a, b)| (a - b).abs() < 1e-4), "red's band moved blue: {other:?}");
    assert!(mixed(grey, desaturate).iter().all(|v| (v - 0.18).abs() < 1e-6));

    let mut darker = PrepParams::default();
    darker.mixer_luminance[5] = -100.;
    let out = mixed(blue, darker.clone());
    let stops = (luminance(out) / luminance(blue)).log2();
    assert!(stops < -0.6, "blue luminance -100 moved {stops} EV");
    assert!(mixed(grey, darker).iter().all(|v| (v - 0.18).abs() < 1e-6));

    let mut turn = PrepParams::default();
    turn.mixer_hue[0] = 100.;
    let out = mixed(red, turn);
    assert!(out[1] / out[0] > red[1] / red[0], "red didn't turn toward orange: {out:?}");
    assert!(out.iter().all(|v| *v >= 0.));
}

#[test]
fn mixer_values_are_validated() {
    let mut p = PrepParams::default();
    p.mixer_luminance[3] = 100.5;
    assert!(p.validate().is_err());
    let read: PrepParams = serde_json::from_str(r#"{"mixer_hue":[0,0,10,0,0,0,0,0]}"#).unwrap();
    assert_eq!(read.mixer_hue[2], 10.);
    assert!(serde_json::from_str::<PrepParams>(r#"{"mixer_saturation":[0,0,0,0,0,0,0,-101]}"#).is_err());
}
