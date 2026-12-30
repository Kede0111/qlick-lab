//! The Frontier scan in place of a paper: a grey scene scans grey, near the middle of the scale, and the operator's
//! keys move it as a minilab's do.
use spektrafilm_core::{lab_scan, params::RuntimeParams, pipeline::Pipeline, profile};
use spektrafilm_gpu::cpu_backend::CpuBackend;
use spektrafilm_math::{image::ImageBuf, precision::{from_f64, to_f64}};
use std::path::Path;

fn scan(film: &str, keys: [f32; 4]) -> [f64; 3] {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let mut params = RuntimeParams::default();
    params.camera.auto_exposure = false;
    params.film_render.grain.active = false;
    params.film_render.glare.active = false;
    [params.lab_scan.keys.c, params.lab_scan.keys.m, params.lab_scan.keys.y, params.lab_scan.keys.d] = keys;
    assert!(lab_scan::choose(lab_scan::PAPER_ID, &mut params));
    let profile = profile::load_profile_by_name(&data, film).unwrap();
    let pipeline = Pipeline::new_with_spectral(profile.clone(), profile, params, &data).unwrap();
    assert!(pipeline.lab_scanning());
    let (w, h) = (32u32, 16u32);
    let out = pipeline.process(ImageBuf::from_data(w, h, vec![from_f64(0.18); (w * h * 3) as usize]), &CpuBackend);
    let p = out.get(w / 2, h / 2);
    [0, 1, 2].map(|c| to_f64(p[c]))
}

#[test]
fn a_grey_scans_grey_on_colour_and_black_and_white_film() {
    for film in ["kodak_portra_400", "kodak_trix400_d76_8min"] {
        let rgb = scan(film, [0.0; 4]);
        let spread = rgb.iter().cloned().fold(f64::MIN, f64::max) - rgb.iter().cloned().fold(f64::MAX, f64::min);
        assert!(spread < 0.03, "{film}: {rgb:?}");
        assert!((0.25..0.75).contains(&rgb[1]), "{film}: mid-grey near the middle, {rgb:?}");
    }
}

#[test]
fn density_darkens_and_cyan_takes_red_away() {
    let grey = scan("kodak_portra_400", [0.0; 4]);
    let dense = scan("kodak_portra_400", [0.0, 0.0, 0.0, 3.0]);
    assert!(dense[1] < grey[1] - 0.02, "{dense:?} {grey:?}");
    let cyan = scan("kodak_portra_400", [3.0, 0.0, 0.0, 0.0]);
    assert!(cyan[0] < grey[0] - 0.01 && (cyan[1] - grey[1]).abs() < 0.02, "{cyan:?} {grey:?}");
}

/// One set of keys at a time: the scanner's while it reads the negative, the finished print's otherwise.
#[test]
fn the_prints_keys_wait_while_the_scanner_reads_the_film() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let kept = |film: &str, paper: &str, f: fn(&mut RuntimeParams)| {
        let mut params = RuntimeParams::default();
        params.post.keys.d = 4.0;
        f(&mut params);
        lab_scan::settle_keys(&mut params, &data, film, paper).unwrap();
        params.post.keys.d == 4.0
    };
    assert!(!kept("kodak_portra_400", lab_scan::PAPER_ID, |_| {}));
    assert!(kept("kodak_portra_400", "kodak_portra_endura", |_| {}));
    assert!(kept("kodak_portra_400", lab_scan::PAPER_ID, |p| p.io.scan_film = true));
    assert!(kept("kodak_portra_400", lab_scan::PAPER_ID, |p| p.io.no_film = true));
    assert!(kept("fujifilm_velvia_100", lab_scan::PAPER_ID, |_| {}), "a slide is scanned as it is");
}
