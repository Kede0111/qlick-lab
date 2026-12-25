/// The app names the same commands (EngineCommand.swift); both sides check against commands.txt.
#[test]
fn commands_match_the_shared_list() {
    let list = include_str!("../commands.txt");
    let names: Vec<&str> = list.lines().map(str::trim).filter(|l| !l.is_empty() && !l.starts_with('#')).collect();
    for name in &names {
        let error = serde_json::from_str::<Command>(&format!(r#"{{"command":"{name}"}}"#)).err().map(|e| e.to_string());
        assert!(!error.as_deref().unwrap_or("").contains("unknown variant"), "the helper doesn't know `{name}`");
    }
    // Every variant is listed: an unknown name's error lists the variants serde expects.
    let error = serde_json::from_str::<Command>(r#"{"command":"no_such_command"}"#).err().unwrap().to_string();
    for name in &names {
        assert!(error.contains(&format!("`{name}`")), "`{name}` missing from the helper's variants: {error}");
    }
    assert_eq!(error.matches('`').count() / 2 - 1, names.len(), "the helper has commands commands.txt doesn't list: {error}");
}

// Qlick Lab: the white balance fit.
#[test]
fn white_balance_fit_recovers_a_balance() {
    let truth = custom_matrix(4800.0, 1.08).unwrap();
    // Daylight pixels, varied, and what that balance makes of them.
    let mut pairs = Vec::new();
    for i in 0..400 {
        let d = [0.05 + (i % 7) as f64 * 0.05, 0.08 + (i % 11) as f64 * 0.03, 0.04 + (i % 13) as f64 * 0.025];
        let a: Vec<f64> = (0..3).map(|r| truth[r][0] * d[0] + truth[r][1] * d[1] + truth[r][2] * d[2]).collect();
        pairs.push((d, [a[0], a[1], a[2]]));
    }
    let (matrix, weights) = fit_matrix(&pairs).unwrap();
    for r in 0..3 {
        for c in 0..3 {
            assert!((matrix[r][c] - truth[r][c]).abs() < 1e-9, "{matrix:?} {truth:?}");
        }
    }
    let (temperature, tint) = search_balance(|m| {
        let mut cost = 0.0;
        for r in 0..3 {
            for i in 0..3 {
                for j in 0..3 {
                    cost += (m[r][i] - matrix[r][i]) * weights[i][j] * (m[r][j] - matrix[r][j]);
                }
            }
        }
        cost
    })
    .unwrap();
    assert!((temperature - 4800.0).abs() < 15.0, "{temperature}");
    assert!((tint - 1.08).abs() < 0.01, "{tint}");
    let inverse = invert3(truth).unwrap();
    for r in 0..3 {
        for c in 0..3 {
            let product: f64 = (0..3).map(|k| truth[r][k] * inverse[k][c]).sum();
            assert!((product - if r == c { 1.0 } else { 0.0 }).abs() < 1e-9);
        }
    }
}

// Qlick Lab: As Shot renders as its temperature and tint, whatever cross terms the free fit finds.
#[test]
fn as_shot_renders_as_its_temperature_and_tint() {
    let truth = custom_matrix(5444.0, 1.0).unwrap();
    // Few colours, and a read that departs from a matrix: the free fit picks up cross terms.
    let mut daylight = ImageBuf::new(64, 64);
    let mut as_shot = ImageBuf::new(64, 64);
    for (i, (d, a)) in daylight.data.chunks_exact_mut(3).zip(as_shot.data.chunks_exact_mut(3)).enumerate() {
        let v = 0.1 + (i % 17) as f64 * 0.02;
        let px = [v * 1.1, v, v * 0.7 + 0.02 * ((i % 5) as f64)];
        let mut out: Vec<f64> = (0..3).map(|r| truth[r][0] * px[0] + truth[r][1] * px[1] + truth[r][2] * px[2]).collect();
        out[2] *= 1.0 + 0.4 * v;
        for c in 0..3 {
            d[c] = px[c] as spektrafilm_math::Scalar;
            a[c] = out[c] as spektrafilm_math::Scalar;
        }
    }
    let (matrix, (temperature, tint), _) = fit_balance(&daylight, &as_shot).unwrap();
    let expected = custom_matrix(temperature, tint).unwrap();
    assert_eq!(matrix, expected);
}

use super::*;
#[test]
fn bw_expansion_catalog_keeps_negative_reversal_and_paper_distinct() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let result = catalog(&data).unwrap();
    let profiles = result["profiles"].as_array().unwrap();
    let stock = |id: &str| profiles.iter().find(|p| p["id"] == id).unwrap();
    let film = stock("kodak_trix400_d76_8min");
    let paper = stock("ilford_mgrc_deluxe_grade2");
    assert_eq!(film["paper"], false);
    assert_eq!(film["positive"], false);
    assert_eq!(film["target_print"], paper["id"]);
    assert_eq!(paper["paper"], true);
    assert_eq!(paper["bw"], true);
    assert_eq!(stock("kodak_trix")["positive"], true);
}
#[test]
fn catalog_marks_fotufilm_ports_and_their_sampled_films() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let result = catalog(&data).unwrap();
    let profiles = result["profiles"].as_array().unwrap();
    let provenance = |p: &Value| (p["fotufilm"].as_bool().unwrap(), p["manufacturer_data"].as_bool().unwrap());
    let fotufilm: Vec<_> = profiles.iter().filter(|p| provenance(p).0).collect();
    let sampled: Vec<_> = fotufilm.iter().filter(|p| !provenance(p).1).map(|p| p["id"].as_str().unwrap()).collect();
    assert_eq!(fotufilm.len(), 29);
    assert_eq!(sampled.len(), 8, "{sampled:?}");
    assert!(sampled.contains(&"cinestill_400d") && !sampled.contains(&"fujifilm_superia_200"));
    // Spektrafilm's own profiles are from manufacturer data.
    assert!(profiles.iter().filter(|p| !provenance(p).0).all(|p| provenance(p).1));
}
#[test]
fn presets_import_over_the_current_params_and_export() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let mut session = Session::default();
    let mut current = RuntimeParams::default();
    current.io.photo_long_side_px = Some(2400);
    current.camera.exposure_compensation_ev = 1.0;
    let text = r#"{"simulation": {"film_stock": "kodak_portra_400", "route": "input > film > scan"},
                       "couplers": {"langmuir_donor_k_rgb": [Infinity, 1.0, 1.0]}}"#;
    let imported = session.handle(Request { id: 1, command: Command::PresetImport {
        text: text.into(), params: Some(Box::new(current)),
    } }, &data).unwrap();
    assert_eq!(imported["film"], "kodak_portra_400");
    assert_eq!(imported["params"]["io"]["photo_long_side_px"], 2400);
    assert_eq!(imported["params"]["io"]["scan_film"], true);
    assert_eq!(imported["params"]["camera"]["exposure_compensation_ev"], 0.0);
    assert_eq!(imported["params"]["film_render"]["dir_couplers"]["langmuir_donor_k_rgb"][0], Value::Null);
    let params: RuntimeParams = serde_json::from_value(imported["params"].clone()).unwrap();
    let exported = session.handle(Request { id: 2, command: Command::PresetExport {
        film: "kodak_portra_400".into(), paper: "kodak_supra_endura".into(), params: Box::new(params),
    } }, &data).unwrap();
    let text = exported["text"].as_str().unwrap();
    assert!(text.contains("Infinity"), "{text}");
    let refused = session.handle(Request { id: 3, command: Command::PresetImport {
        text: r#"{"simulation": {"film_stock": "kodak_unknown"}}"#.into(), params: None,
    } }, &data).unwrap_err();
    assert!(refused.to_string().contains("kodak_unknown"), "{refused}");
}

/// A preset's thumbnail is the thumbnail of what `preset_import` makes of
/// it over the current params, and it leaves the main render alone.
#[test]
fn preset_thumbnails_apply_the_preset_like_preset_import() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-preset-thumbnail-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let input = dir.join("input.png");
    let pixels = (0..48 * 32 * 3).map(|i| ((i * 37) % 255) as spektrafilm_math::Scalar / 255.0).collect();
    spektrafilm_io::save_image(&ImageBuf::from_data(48, 32, pixels), &input, None).unwrap();
    let text = r#"{"simulation": {"film_stock": "kodak_portra_400", "print_paper": "kodak_portra_endura"},
                       "camera": {"exposure_compensation_ev": 1.5}}"#;
    let mut current = RuntimeParams::default();
    current.io.output_color_space = "Display P3".into();
    current.camera.exposure_compensation_ev = -1.0;
    let mut session = Session::default();
    let thumbnail = |session: &mut Session, film: &str, paper: &str, params: RuntimeParams, preset: Option<&str>, name: &str| {
        let preview = dir.join(name);
        let response = session.handle(Request { id: 1, command: Command::Thumbnail {
            input: input.clone(), source_generation: 1, film: film.into(), paper: paper.into(),
            params: Box::new(params), long_side: 24, preview_path: preview.clone(), crop: None,
            preset: preset.map(str::to_string), reduced_decode: false, decode_only: false, preview_colour_space: false,
        } }, &data).unwrap();
        (response, std::fs::read(preview).unwrap())
    };
    let (response, with_preset) =
        thumbnail(&mut session, "kodak_gold_200", "kodak_supra_endura", current.clone(), Some(text), "preset.rgba");
    assert_eq!((response["width"].as_u64(), response["height"].as_u64()), (Some(24), Some(16)));
    // The photograph's colour space stays; the preset's look comes in.
    assert_eq!(response["display_color_space"], DisplaySpace::Rec2020SrgbTransfer.name());
    let imported = session.handle(Request { id: 2, command: Command::PresetImport {
        text: text.into(), params: Some(Box::new(current.clone())),
    } }, &data).unwrap();
    assert_eq!(imported["params"]["camera"]["exposure_compensation_ev"], 1.5);
    let params: RuntimeParams = serde_json::from_value(imported["params"].clone()).unwrap();
    let film = imported["film"].as_str().unwrap();
    let paper = imported["paper"].as_str().unwrap();
    let (_, applied) = thumbnail(&mut session, film, paper, params, None, "applied.rgba");
    assert_eq!(with_preset, applied);
    let (_, plain) = thumbnail(&mut session, "kodak_gold_200", "kodak_supra_endura", current, None, "plain.rgba");
    assert_ne!(with_preset, plain);
    assert!(session.output.is_none() && !session.pipelines.has_main());
    std::fs::remove_dir_all(dir).unwrap();
}

/// A reduced read is never smaller than the frame a thumbnail develops,
/// whatever the photograph's shape, and an uncropped one is exactly it.
#[test]
fn reduced_reads_cover_the_thumbnail_frame() {
    for full in [(6048, 4024), (4024, 6048), (8000, 2000), (1000, 1000), (300, 200)] {
        for crop in [None, Some((0.5, 0.5)), Some((0.9, 0.2)), Some((0.15, 0.8)), Some((0.01, 0.01))] {
            let crop = crop.map(|(width, height)| Crop { x: 0.0, y: 0.0, width, height, angle: 0.0 });
            for long_side in [16, 512, 1024] {
                let read = reduced_read_side(long_side, crop.as_ref());
                let (w, h) = thumbnail_dimensions(full, long_side, crop.as_ref());
                assert!(read >= w.max(h) || read >= full.0.max(full.1), "{full:?} {crop:?} {long_side}: {read}");
                assert!(read <= THUMBNAIL_FRAME_MAX);
                if crop.is_none() && full.0.max(full.1) >= long_side {
                    assert_eq!(read, w.max(h));
                }
            }
        }
    }
    let small = ImageBuf::new(512, 340);
    assert_eq!(within((512, 341), &small), (512, 340));
}

/// A non-RAW file is always read whole: the same thumbnail either way.
#[test]
fn a_reduced_read_of_a_non_raw_file_is_the_whole_file() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-reduced-thumbnail-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let input = dir.join("input.png");
    let pixels = (0..48 * 32 * 3).map(|i| ((i * 37) % 255) as spektrafilm_math::Scalar / 255.0).collect();
    spektrafilm_io::save_image(&ImageBuf::from_data(48, 32, pixels), &input, None).unwrap();
    let mut session = Session::default();
    let mut thumbnail = |reduced_decode: bool| {
        let preview = dir.join(format!("{reduced_decode}.rgba"));
        let response = session.handle(Request { id: 1, command: Command::Thumbnail {
            input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(),
            paper: "kodak_supra_endura".into(), params: Box::default(), long_side: 24,
            preview_path: preview.clone(), crop: None, preset: None, reduced_decode, decode_only: false,
            preview_colour_space: false,
        } }, &data).unwrap();
        (response, std::fs::read(preview).unwrap())
    };
    let (whole, whole_pixels) = thumbnail(false);
    let (reduced, reduced_pixels) = thumbnail(true);
    assert_eq!((reduced["source_width"].as_u64(), reduced["source_height"].as_u64()), (Some(48), Some(32)));
    assert_eq!(reduced["reduced_decode"], false);
    assert_eq!(whole["width"], reduced["width"]);
    assert!(whole_pixels == reduced_pixels);

    // Decoded alone: the size, no preview, and nothing declared.
    let preview = dir.join("decoded.rgba");
    let decoded = session.handle(Request { id: 1, command: Command::Thumbnail {
        input: input.clone(), source_generation: 2, film: "kodak_gold_200".into(),
        paper: "kodak_supra_endura".into(), params: Box::default(), long_side: 24,
        preview_path: preview.clone(), crop: None, preset: None, reduced_decode: true, decode_only: true,
        preview_colour_space: true,
    } }, &data).unwrap();
    assert_eq!((decoded["source_width"].as_u64(), decoded["source_height"].as_u64()), (Some(48), Some(32)));
    assert!(decoded["preview_colour_space"].is_null() && decoded.get("width").is_none());
    assert!(!preview.exists());
    std::fs::remove_dir_all(dir).unwrap();
}

/// The match after a decode alone is the one after the whole thumbnail,
/// and the colour space read beside the decode is `preview_colour_space`'s.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires a local camera RAW: set SPEKTRAFILM_RAW_TEST_FILE"]
fn a_match_after_a_decode_alone_is_the_same() {
    let input = PathBuf::from(std::env::var_os("SPEKTRAFILM_RAW_TEST_FILE").expect("SPEKTRAFILM_RAW_TEST_FILE"));
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-decode-only-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut params = RuntimeParams::default();
    params.io.output_color_space = "Display P3".into();
    let reference = dir.join("reference.png");
    let placed = |decode_only: bool| {
        let mut session = Session::default();
        let decoded = session.handle(Request { id: 1, command: Command::Thumbnail {
            input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(),
            paper: "kodak_supra_endura".into(), params: Box::new(params.clone()), long_side: 512,
            preview_path: dir.join("thumbnail.rgba"), crop: None, preset: None, reduced_decode: true, decode_only,
            preview_colour_space: decode_only,
        } }, &data).unwrap();
        let (width, height) = (decoded["source_width"].as_u64().unwrap() as u32, decoded["source_height"].as_u64().unwrap() as u32);
        if !reference.exists() {
            let rgb = spektrafilm_io::brightness::reference(&input, (width, height)).unwrap();
            spektrafilm_io::brightness::write_reference(&rgb, &reference).unwrap();
        }
        let placed = session.handle(Request { id: 3, command: Command::PlaceExposure {
            input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(), paper: "kodak_supra_endura".into(),
            params: Box::new(params.clone()), reference_path: reference.clone(),
        } }, &data).unwrap();
        (decoded, placed)
    };
    let (_, whole) = placed(false);
    let (decoded, alone) = placed(true);
    assert_eq!(whole["exposure_ev"], alone["exposure_ev"]);
    assert_eq!(whole["highlight_limited"], alone["highlight_limited"]);
    let declared = Session::default().handle(Request { id: 4, command: Command::PreviewColourSpace { input: input.clone() } }, &data).unwrap();
    assert_eq!(decoded["preview_colour_space"], declared["colour_space"]);
    std::fs::remove_dir_all(dir).unwrap();
}

/// Ticket 39: the editor solves a new photograph's match on a whole
/// decode alone, before any render. The match is the one solved after
/// the settled render, as before, with and without auto exposure.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires a local camera RAW: set SPEKTRAFILM_RAW_TEST_FILE"]
fn the_editors_match_before_the_first_render_is_the_same() {
    let input = PathBuf::from(std::env::var_os("SPEKTRAFILM_RAW_TEST_FILE").expect("SPEKTRAFILM_RAW_TEST_FILE"));
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-match-first-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let reference = dir.join("reference.png");
    for auto_exposure in [true, false] {
        let mut params = RuntimeParams::default();
        params.camera.auto_exposure = auto_exposure;
        let placed = |decode_first: bool| {
            let mut session = Session::default();
            let (width, height) = if decode_first {
                let decoded = session.handle(Request { id: 1, command: Command::Thumbnail {
                    input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(),
                    paper: "kodak_supra_endura".into(), params: Box::new(params.clone()), long_side: 16,
                    preview_path: dir.join("decode.rgba"), crop: None, preset: None, reduced_decode: false, decode_only: true,
                    preview_colour_space: true,
                } }, &data).unwrap();
                assert_eq!(decoded["raw"].as_bool(), Some(true));
                (decoded["source_width"].as_u64().unwrap() as u32, decoded["source_height"].as_u64().unwrap() as u32)
            } else {
                let rendered = session.handle(Request { id: 1, command: Command::Render {
                    input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(),
                    paper: "kodak_supra_endura".into(), params: Box::new(params.clone()), limit_preview: false,
                    preview_path: dir.join("render.rgba"), interactive_scale: None, crop: None, read_long_side: None, region: None, print_meter: false,
                } }, &data).unwrap();
                (rendered["source_width"].as_u64().unwrap() as u32, rendered["source_height"].as_u64().unwrap() as u32)
            };
            if !reference.exists() {
                let rgb = spektrafilm_io::brightness::reference(&input, (width, height)).unwrap();
                spektrafilm_io::brightness::write_reference(&rgb, &reference).unwrap();
            }
            let placed = session.handle(Request { id: 3, command: Command::PlaceExposure {
                input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(), paper: "kodak_supra_endura".into(),
                params: Box::new(params.clone()), reference_path: reference.clone(),
            } }, &data).unwrap();
            ((width, height), placed)
        };
        let (size, rendered) = placed(false);
        let (decoded_size, decoded) = placed(true);
        assert_eq!(size, decoded_size);
        assert_eq!(rendered["exposure_ev"], decoded["exposure_ev"], "auto exposure {auto_exposure}");
        assert_eq!(rendered["highlight_limited"], decoded["highlight_limited"]);
    }
    std::fs::remove_dir_all(dir).unwrap();
}

/// A reduced read reports the whole photograph's size, and anything that
/// needs more of it decodes again; a whole source serves a reduced request.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires a local camera RAW: set SPEKTRAFILM_RAW_TEST_FILE"]
fn a_reduced_read_is_decoded_again_for_more() {
    let input = PathBuf::from(std::env::var_os("SPEKTRAFILM_RAW_TEST_FILE").expect("SPEKTRAFILM_RAW_TEST_FILE"));
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-reduced-raw-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let mut session = Session::default();
    let mut thumbnail = |long_side: u32, reduced_decode: bool| {
        session.handle(Request { id: 1, command: Command::Thumbnail {
            input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(),
            paper: "kodak_supra_endura".into(), params: Box::default(), long_side,
            preview_path: dir.join("thumbnail.rgba"), crop: None, preset: None, reduced_decode, decode_only: false,
            preview_colour_space: false,
        } }, &data).unwrap()
    };
    let reduced = thumbnail(256, true);
    assert_eq!(reduced["reduced_decode"], true);
    // Smaller than the read: no new decode.
    assert_eq!(thumbnail(128, true)["timing_ms"]["decode"].as_f64().map(|ms| ms < 5.0), Some(true));
    assert_eq!(thumbnail(512, true)["reduced_decode"], true);
    let whole = thumbnail(256, false);
    assert_eq!(whole["reduced_decode"], false);
    assert_eq!(
        (reduced["source_width"].clone(), reduced["source_height"].clone()),
        (whole["source_width"].clone(), whole["source_height"].clone())
    );
    assert_eq!((reduced["width"].clone(), reduced["height"].clone()), (whole["width"].clone(), whole["height"].clone()));
    assert_eq!(thumbnail(256, true)["reduced_decode"], false);
    std::fs::remove_dir_all(dir).unwrap();
}

/// Qlick Lab: As Shot from the proxy has the colours of As Shot read from the whole RAW, as the export reads it
/// (#29). Prints the mean of each channel, 0–255, for both.
#[cfg(target_os = "macos")]
#[test]
#[ignore = "requires a local camera RAW: set SPEKTRAFILM_RAW_TEST_FILE"]
fn as_shot_from_the_proxy_is_the_exports() {
    let input = PathBuf::from(std::env::var_os("SPEKTRAFILM_RAW_TEST_FILE").expect("SPEKTRAFILM_RAW_TEST_FILE"));
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-as-shot-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    // SAFETY: the only test of this run that reads it.
    unsafe { std::env::set_var("QLICK_PROXY_DIR", dir.join("proxies")) };
    let mut session = Session::default();
    let made = session.handle(Request { id: 1, command: Command::MakeProxy { input: input.clone(), params: Box::default() } }, &data).unwrap();
    assert_eq!(made["made"], true, "{made}");
    let mut thumbnail = |generation: u64, reduced_decode: bool, name: &str| -> Vec<u8> {
        let answer = session.handle(Request { id: 2, command: Command::Thumbnail {
            input: input.clone(), source_generation: generation, film: "kodak_gold_200".into(),
            paper: "kodak_supra_endura".into(), params: Box::default(), long_side: 512,
            preview_path: dir.join(name), crop: None, preset: None, reduced_decode, decode_only: false,
            preview_colour_space: false,
        } }, &data).unwrap();
        eprintln!("{name}: decode {} ms", answer["timing_ms"]["decode"]);
        std::fs::read(dir.join(name)).unwrap()
    };
    let proxy = thumbnail(1, true, "proxy.rgba");
    let whole = thumbnail(2, false, "whole.rgba");
    assert_eq!(proxy.len(), whole.len());
    let mean = |pixels: &[u8]| -> [f64; 3] {
        let mut sum = [0.0; 3];
        for pixel in pixels.chunks_exact(4) {
            for channel in 0..3 {
                sum[channel] += f64::from(pixel[channel]);
            }
        }
        sum.map(|total| total / (pixels.len() / 4) as f64)
    };
    let (from_proxy, from_raw) = (mean(&proxy), mean(&whole));
    eprintln!("As Shot from the proxy {from_proxy:.2?}, from the whole RAW {from_raw:.2?}");
    for channel in 0..3 {
        assert!((from_proxy[channel] - from_raw[channel]).abs() < 1.0, "{from_proxy:?} against {from_raw:?}");
    }
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn linear_display_is_encoded_without_mutating_output() {
    let image = ImageBuf::from_data(1, 1, vec![0.0, 0.18, 1.0]);
    assert_eq!(
        display_rgba(&image, DISPLAY_MAX_DIM, false).2,
        vec![0, 118, 255, 255]
    );
    assert_eq!(
        display_rgba(&image, DISPLAY_MAX_DIM, true).2,
        vec![0, 46, 255, 255]
    );
    assert_eq!(image.data[1], 0.18);
}
#[test]
fn a_kept_render_saves_as_rendered_and_in_another_space() {
    let dir = std::env::temp_dir().join(format!("qlick-kept-render-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let input = dir.join("input.png");
    let source = ImageBuf::from_data(2, 1, vec![0.0, 0.5, 1.0, 1.0, 0.5, 0.0]);
    spektrafilm_io::save_image(&source, &input, None).unwrap();
    let mut session = Session {
        output: Some(Rendered { id: 7, key: Value::Null, response: Value::Null,
            source: input.clone(), film: "kodak_gold_200".into(), encoding: Encoding::from(true),
            post: PostParams::default(), image: source.clone() }),
        ..Default::default()
    };
    let retained = session.output.as_ref().unwrap();
    assert_eq!(retained.id, 7);
    assert_eq!(retained.image.data, source.data);
    let saved = dir.join("saved.png");
    session.handle(Request { id: 9, command: Command::Save {
        render_id: 7, output: saved.clone(), save_options: Default::default(), crop_after_post: false, border: None,
        border_options: BorderOptions::default(), instagram: false,
        crop: None, rotate_cw: 0, fit: None,
    } }, Path::new(".")).unwrap();
    assert_eq!(std::fs::read(input).unwrap(), std::fs::read(saved).unwrap());
    // Another colour space converts the sRGB render and carries its profile.
    let wide = dir.join("wide.png");
    let save_options = spektrafilm_io::save::SaveOptions {
        bit_depth: Some(16), color_space: "Display P3".into(), ..Default::default()
    };
    session.handle(Request { id: 10, command: Command::Save {
        render_id: 7, output: wide.clone(), save_options, crop_after_post: false, border: None,
        border_options: BorderOptions::default(), instagram: false,
        crop: None, rotate_cw: 0, fit: None,
    } }, Path::new(".")).unwrap();
    let mut decoder = image::ImageReader::open(&wide).unwrap().into_decoder().unwrap();
    let icc = image::ImageDecoder::icc_profile(&mut decoder).unwrap().unwrap();
    let p3 = RgbColourspace::find("Display P3").unwrap();
    assert_eq!(icc, spektrafilm_io::icc::profile(p3, false));
    let pixels = image::DynamicImage::from_decoder(decoder).unwrap().to_rgb16().into_raw();
    // sRGB's (0, 0.5, 1) and (1, 0.5, 0) lie inside Display P3's primaries.
    assert!(pixels[0] > 0 && pixels[2] < 65535, "{pixels:?}");
    assert!(pixels[3] < 65535 && pixels[5] > 0, "{pixels:?}");
    std::fs::remove_dir_all(dir).unwrap();
}
/// Qlick Lab: a part of the frame developed alone is that part of the whole frame's
/// develop: the same light from beyond its edges (halation, couplers), the same
/// grains, the same exposure, Prep's whole-frame base included. Without grain the two
/// are one picture. With it, a density that differs in its last bits (the blurs sum
/// other neighbours) now and then draws another count of grains: a few values in a
/// thousand, grain for grain, and nothing the eye can place.
#[test]
fn a_part_of_the_frame_is_developed_as_in_the_whole() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-region-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (input, preview) = (dir.join("input.tiff"), dir.join("preview.rgba"));
    // A gradient, fine texture, hard edges and small bright lights: something for every blur to carry.
    let (width, height) = (2400u32, 1600u32);
    let mut pixels = Vec::with_capacity((width * height * 3) as usize);
    for y in 0..height {
        for x in 0..width {
            let hash = (x.wrapping_mul(2654435761) ^ y.wrapping_mul(40503)).wrapping_mul(2246822519) >> 24;
            let mut v = 0.04 + 0.5 * (x as f32 / width as f32) * (y as f32 / height as f32) + hash as f32 / 255.0 * 0.05;
            if (x / 160 + y / 160) % 2 == 0 {
                v *= 0.45;
            }
            if x % 400 < 6 && y % 400 < 6 {
                v = 1.0;
            }
            pixels.extend([v, v * 0.9, v * 0.8].map(|c| c as spektrafilm_math::Scalar));
        }
    }
    spektrafilm_io::save_image(&ImageBuf::from_data(width, height, pixels), &input, None).unwrap();
    let Command::Render { params, .. } = render(&input, &preview, None, None, None) else { unreachable!() };
    let command = |params: &RuntimeParams, region| Command::Render {
        input: input.clone(), source_generation: 1, film: "kodak_portra_400".into(),
        paper: "kodak_portra_endura".into(), params: Box::new(params.clone()), limit_preview: false,
        preview_path: preview.clone(), interactive_scale: None, crop: None, read_long_side: None, region, print_meter: false,
    };
    let cases = [("no grain", false, false, false), ("grain", true, false, false), ("grain and Prep", true, true, false),
        ("a stroke that keeps to edges", false, false, true)];
    for (name, grain, prep, edges) in cases {
        let mut params = (*params).clone();
        params.film_render.grain.active = grain;
        if prep {
            params.prep.contrast = 25.0;
            params.prep.shadows = 30.0;
        }
        if edges {
            // Across the squares, so the stroke stops at their borders.
            params.dodge_burn.masks.push(spektrafilm_core::dodge_burn::Mask {
                kind: spektrafilm_core::dodge_burn::MaskKind::Hand,
                strokes: vec![vec![[0.05, 0.45], [0.95, 0.5]], vec![[0.1, 0.1], [0.3, 0.15]]],
                radius: 0.12, stops: 1.0, height: 0.002, keep_to_edges: true, enabled: true,
                ..Default::default()
            });
        }
        let mut session = Session::default();
        let response = session.handle(Request { id: 1, command: command(&params, None) }, &data).unwrap();
        assert!(response.get("region").is_none());
        let whole = session.output.as_ref().unwrap().image.clone();
        assert_eq!((whole.width, whole.height), (width, height));
        for region in [[0.4, 0.35, 0.2, 0.25], [0.0, 0.0, 0.3, 0.2], [0.75, 0.7, 0.25, 0.3]] {
            let response = session.handle(Request { id: 2, command: command(&params, Some(region)) }, &data).unwrap();
            let [x, y, w, h]: [u32; 4] = serde_json::from_value(response["region"].clone()).expect("a part was developed");
            assert_eq!(response["export_resolution"], false);
            assert_eq!((response["output_width"].as_u64(), response["output_height"].as_u64()), (Some(w.into()), Some(h.into())));
            let part = &session.output.as_ref().unwrap().image;
            let (mut worst, mut squares, mut over) = (0.0f64, 0.0f64, 0usize);
            for row in 0..h {
                for column in 0..w {
                    for c in 0..3 {
                        let a = f64::from(part.data[part.idx(column, row, c)] as f32).clamp(0.0, 1.0);
                        let b = f64::from(whole.data[whole.idx(x + column, y + row, c)] as f32).clamp(0.0, 1.0);
                        let difference = (a - b).abs() * 255.0;
                        worst = worst.max(difference);
                        squares += difference * difference;
                        over += usize::from(difference > 1.0);
                    }
                }
            }
            let values = (w * h * 3) as f64;
            let (rms, over) = ((squares / values).sqrt(), over as f64 / values);
            eprintln!("{name}, {region:?} → {x},{y} {w}×{h}: rms {rms:.4} of 255, worst {worst:.3}, {:.4} % over a step", over * 100.0);
            if grain {
                assert!(rms < 0.15 && over < 0.002, "{name}: a part differs from the whole: rms {rms}, {over} over a step");
            } else {
                assert!(worst < 0.1, "{name}: a part differs from the whole: rms {rms}, worst {worst}");
            }
        }
    }
    std::fs::remove_dir_all(dir).unwrap();
}

/// A Display P3 preview renders in P3 and shows through the Rec. 2020
/// proxy; saving it as P3 writes the render's own values, and saving it
/// as sRGB converts them. The original view shares the preview space.
#[test]
fn wide_preview_space_renders_and_saves_without_reconverting() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-wide-preview-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (input, preview) = (dir.join("input.png"), dir.join("preview.rgba"));
    let pixels = (0..24 * 16 * 3).map(|i| ((i * 37) % 255) as spektrafilm_math::Scalar / 255.0).collect();
    spektrafilm_io::save_image(&ImageBuf::from_data(24, 16, pixels), &input, None).unwrap();
    let mut session = Session::default();
    let Command::Render { mut params, .. } = render(&input, &preview, None, None, None) else { unreachable!() };
    params.io.output_color_space = "Display P3".into();
    params.settings.serial_grain = false;
    let command = |params: Box<RuntimeParams>| Command::Render {
        input: input.clone(), source_generation: 1, film: "kodak_portra_400".into(),
        paper: "kodak_portra_endura".into(), params, limit_preview: false,
        preview_path: preview.clone(), interactive_scale: None, crop: None, read_long_side: None, region: None, print_meter: false,
    };
    let response = session.handle(Request { id: 1, command: command(params.clone()) }, &data).unwrap();
    assert_eq!(response["output_color_space"], "Display P3");
    assert_eq!(response["display_color_space"], DisplaySpace::Rec2020SrgbTransfer.name());
    let rendered = session.output.as_ref().unwrap();
    assert_eq!(rendered.encoding, Encoding::new("Display P3", true));
    let mut clipped = rendered.image.clone();
    spektrafilm_core::pipeline::clip_to_display(&mut clipped, true);

    let save = |session: &mut Session, name: &str, space: &str| {
        let output = dir.join(name);
        let save_options = spektrafilm_io::save::SaveOptions {
            bit_depth: Some(16), color_space: space.into(), ..Default::default()
        };
        session.handle(Request { id: 2, command: Command::Save {
            render_id: 1, output: output.clone(), save_options, crop_after_post: false, border: None,
            border_options: BorderOptions::default(), instagram: false, crop: None, rotate_cw: 0, fit: None,
        } }, &data).unwrap();
        image::open(&output).unwrap().to_rgb16().into_raw()
    };
    let p3 = save(&mut session, "p3.png", "Display P3");
    for (saved, want) in p3.iter().zip(&clipped.data) {
        assert!((f64::from(*saved) / 65535.0 - f64::from(*want)).abs() <= 0.5 / 65535.0 + 1e-6);
    }
    let srgb = save(&mut session, "srgb.png", "sRGB");
    let mut converted = clipped.clone();
    convert_output(&mut converted, "Display P3", "sRGB", true);
    for (saved, want) in srgb.iter().zip(&converted.data) {
        assert!((f64::from(*saved) / 65535.0 - f64::from(*want)).abs() <= 0.5 / 65535.0 + 1e-6);
    }
    assert_ne!(p3, srgb);
    std::fs::remove_dir_all(dir).unwrap();
}

fn render(input: &Path, preview: &Path, target: Option<u32>, crop: Option<Crop>, interactive_scale: Option<f32>) -> Command {
    let mut params = RuntimeParams::default();
    params.io.photo_long_side_px = target;
    Command::Render {
        input: input.into(), source_generation: 1, film: "kodak_portra_400".into(),
        paper: "kodak_portra_endura".into(), params: Box::new(params), limit_preview: false,
        preview_path: preview.into(), interactive_scale, crop, read_long_side: None, region: None, print_meter: false,
    }
}

/// Auto in Tone on the print: a render that asks for the print meter answers with the grade and the time, at
/// the canvas's size too; one that doesn't, or a scene-toned one, answers with none.
#[test]
fn a_render_asked_for_the_print_meter_answers_with_it() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-print-meter-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (input, preview) = (dir.join("input.png"), dir.join("preview.rgba"));
    let pixels = (0..64 * 48 * 3).map(|i| ((i * 37) % 255) as spektrafilm_math::Scalar / 255.0).collect();
    spektrafilm_io::save_image(&ImageBuf::from_data(64, 48, pixels), &input, None).unwrap();
    let mut session = Session::default();
    let mut meter = |id, mode: &str, asked: bool, interactive_scale: Option<f32>| {
        let Command::Render { mut params, .. } = render(&input, &preview, None, None, None) else { unreachable!() };
        params.print_render.tone.mode = mode.into();
        let command = Command::Render {
            input: input.clone(), source_generation: 1, film: "kodak_portra_400".into(), paper: "kodak_portra_endura".into(),
            params, limit_preview: false, preview_path: preview.clone(), interactive_scale, crop: None, read_long_side: None,
            region: None, print_meter: asked,
        };
        session.handle(Request { id, command }, &data).unwrap()["print_meter"].clone()
    };
    let read = meter(1, "print", true, Some(0.5));
    assert!(read["contrast"].is_number() && read["exposure_stops"].is_number(), "{read}");
    assert!(meter(2, "print", false, None).is_null());
    // Auto on the frame just developed, the same edit: the engine reuses that frame and still meters it.
    let again = meter(3, "print", true, None);
    assert!(again["contrast"].is_number() && again["exposure_stops"].is_number(), "reused frame: {again}");
    assert!(meter(4, "print", false, None).is_null(), "a reused answer never carries an old reading");
    assert!(meter(5, "scene", true, None).is_null());
    std::fs::remove_dir_all(dir).unwrap();
}

/// Show mask isn't written out with the params, so the last render must not
/// be reused when only it changes: each toggle shows, or hides, the mask.
#[test]
fn toggling_the_halation_mask_develops_again() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-mask-toggle-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (input, preview) = (dir.join("input.png"), dir.join("preview.rgba"));
    let pixels = (0..48 * 32 * 3).map(|i| ((i * 37) % 255) as spektrafilm_math::Scalar / 255.0).collect();
    spektrafilm_io::save_image(&ImageBuf::from_data(48, 32, pixels), &input, None).unwrap();
    let mut session = Session::default();
    let mut shown = |id, mask: bool| {
        let Command::Render { mut params, .. } = render(&input, &preview, None, None, None) else { unreachable!() };
        params.film_render.halation.show_mask = mask;
        let command = Command::Render {
            input: input.clone(), source_generation: 1, film: "kodak_portra_400".into(), paper: "kodak_portra_endura".into(),
            params, limit_preview: false, preview_path: preview.clone(), interactive_scale: None, crop: None, read_long_side: None, region: None, print_meter: false,
        };
        session.handle(Request { id, command }, &data).unwrap();
        std::fs::read(&preview).unwrap()
    };
    let plain = shown(1, false);
    let masked = shown(2, true);
    assert_ne!(plain, masked, "the mask didn't show");
    assert_eq!(shown(3, false), plain, "the mask didn't go");
    std::fs::remove_dir_all(dir).unwrap();
}

/// The app renders a film change at canvas size first (ticket 28): the
/// export-size render that follows matches one made without that step,
/// in the kept output and in the display buffer.
#[test]
fn a_quick_frame_before_a_film_change_leaves_its_settled_render_unchanged() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-quick-frame-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (input, preview) = (dir.join("input.png"), dir.join("preview.rgba"));
    let pixels = (0..96 * 64 * 3).map(|i| ((i * 37) % 255) as spektrafilm_math::Scalar / 255.0).collect();
    spektrafilm_io::save_image(&ImageBuf::from_data(96, 64, pixels), &input, None).unwrap();
    let with_film = |film: &str, interactive_scale: Option<f32>| {
        let Command::Render { mut params, .. } = render(&input, &preview, None, None, None) else { unreachable!() };
        params.settings.serial_grain = false;
        Command::Render {
            input: input.clone(), source_generation: 1, film: film.into(), paper: "kodak_portra_endura".into(),
            params, limit_preview: false, preview_path: preview.clone(), interactive_scale, crop: None, read_long_side: None, region: None, print_meter: false,
        }
    };
    let settled = |quick_first: bool| {
        let mut session = Session::default();
        session.handle(Request { id: 1, command: with_film("kodak_portra_400", None) }, &data).unwrap();
        if quick_first {
            let quick = session.handle(Request { id: 2, command: with_film("kodak_gold_200", Some(0.5)) }, &data).unwrap();
            assert_eq!(quick["output_width"].as_u64(), Some(48));
            assert_eq!(quick["export_resolution"].as_bool(), Some(false));
        }
        let response = session.handle(Request { id: 3, command: with_film("kodak_gold_200", None) }, &data).unwrap();
        assert_eq!(response["export_resolution"].as_bool(), Some(true));
        (session.output.unwrap().image.data, std::fs::read(&preview).unwrap())
    };
    let (direct, direct_display) = settled(false);
    let (after_quick, after_quick_display) = settled(true);
    assert!(direct == after_quick, "the settled render differs after a quick frame");
    assert!(direct_display == after_quick_display, "the display buffer differs after a quick frame");
    std::fs::remove_dir_all(dir).unwrap();
}

/// Ticket 39: a photograph's first frame comes after a decode alone (the
/// whole photograph) and a quick frame. Its settled render matches the
/// one a fresh helper renders straight away, in the kept output and the
/// display buffer, and the decode reports the size and RAW-ness the
/// render does.
#[test]
fn a_first_frame_after_a_decode_alone_and_a_quick_frame_is_unchanged() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-decode-first-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (input, preview) = (dir.join("input.png"), dir.join("preview.rgba"));
    let pixels = (0..96 * 64 * 3).map(|i| ((i * 53) % 255) as spektrafilm_math::Scalar / 255.0).collect();
    spektrafilm_io::save_image(&ImageBuf::from_data(96, 64, pixels), &input, None).unwrap();
    let command = |interactive_scale: Option<f32>| {
        let Command::Render { mut params, .. } = render(&input, &preview, None, None, None) else { unreachable!() };
        params.settings.serial_grain = false;
        Command::Render {
            input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(), paper: "kodak_portra_endura".into(),
            params, limit_preview: false, preview_path: preview.clone(), interactive_scale, crop: None, read_long_side: None, region: None, print_meter: false,
        }
    };
    let settled = |decode_first: bool| {
        let mut session = Session::default();
        if decode_first {
            let Command::Render { params, .. } = command(None) else { unreachable!() };
            let decoded = session.handle(Request { id: 1, command: Command::Thumbnail {
                input: input.clone(), source_generation: 1, film: "kodak_gold_200".into(),
                paper: "kodak_portra_endura".into(), params, long_side: 16,
                preview_path: dir.join("decode.rgba"), crop: None, preset: None, reduced_decode: false, decode_only: true,
                preview_colour_space: false,
            } }, &data).unwrap();
            assert_eq!((decoded["source_width"].as_u64(), decoded["source_height"].as_u64()), (Some(96), Some(64)));
            assert_eq!(decoded["raw"].as_bool(), Some(false));
            assert!(session.thumbnail_source.is_none(), "a decode alone shrinks nothing");
            session.handle(Request { id: 2, command: command(Some(0.5)) }, &data).unwrap();
        }
        let response = session.handle(Request { id: 3, command: command(None) }, &data).unwrap();
        assert_eq!(response["export_resolution"].as_bool(), Some(true));
        assert_eq!(response["raw"].as_bool(), Some(false));
        (session.output.unwrap().image.data, std::fs::read(&preview).unwrap(), response["film_histogram"].clone())
    };
    let (direct, direct_display, direct_histogram) = settled(false);
    let (after, after_display, after_histogram) = settled(true);
    assert!(direct == after, "the settled render differs after a decode alone");
    assert!(direct_display == after_display, "the display buffer differs after a decode alone");
    assert_eq!(direct_histogram, after_histogram);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn image_size_renders_report_sizes_reuse_pans_and_keep_drags_within_the_source() {
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let dir = std::env::temp_dir().join(format!("qlick-image-size-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    let (input, preview) = (dir.join("input.png"), dir.join("preview.rgba"));
    let pixels = (0..40 * 30 * 3).map(|i| ((i * 37) % 255) as spektrafilm_math::Scalar / 255.0).collect();
    spektrafilm_io::save_image(&ImageBuf::from_data(40, 30, pixels), &input, None).unwrap();
    let mut session = Session::default();
    let mut send = |id, command| session.handle(Request { id, command }, &data);

    // A centred half-extent crop at 60 px develops the whole frame at 120 × 90.
    let centre = Crop { x: 0.25, y: 0.25, width: 0.5, height: 0.5, angle: 0.0 };
    let full = send(1, render(&input, &preview, Some(60), Some(centre), None)).unwrap();
    assert_eq!((full["working_width"].as_u64(), full["working_height"].as_u64()), (Some(120), Some(90)));
    assert_eq!((full["photo_crop_width"].as_u64(), full["photo_crop_height"].as_u64()), (Some(60), Some(45)));
    assert_eq!((full["output_width"].as_u64(), full["source_width"].as_u64()), (Some(120), Some(40)));
    assert_eq!(full["export_resolution"], true);
    drop(send);
    let image = session.output.as_ref().unwrap().image.data.as_ptr();

    // Panning the crop reuses the simulation and reports its own pixels.
    let mut send = |id, command| session.handle(Request { id, command }, &data);
    let panned = Crop { x: 0.2, y: 0.3, ..centre };
    let reused = send(2, render(&input, &preview, Some(60), Some(panned), None)).unwrap();
    assert_eq!(reused["photo_crop_width"].as_u64(), Some(60));
    assert_eq!(reused["output_width"].as_u64(), Some(120));
    drop(send);
    let retained = session.output.as_ref().unwrap();
    assert_eq!((retained.id, retained.image.data.as_ptr()), (2, image));

    // Zoomed past fit on a 3x enlargement, a drag frame stays inside the
    // source and is never saved as an export.
    let mut send = |id, command| session.handle(Request { id, command }, &data);
    let drag = send(3, render(&input, &preview, Some(120), None, Some(0.6))).unwrap();
    assert_eq!((drag["output_width"].as_u64(), drag["output_height"].as_u64()), (Some(40), Some(30)));
    assert_eq!(drag["export_resolution"], false);
    assert_eq!(drag["working_width"].as_u64(), Some(120));

    // Too large a request fails before allocation and keeps the last render.
    let speck = Crop { x: 0.5, y: 0.5, width: 0.002, height: 0.002, angle: 0.0 };
    let error = send(4, render(&input, &preview, Some(65_535), Some(speck), None)).unwrap_err().to_string();
    assert!(error.contains("MP limit"), "{error}");
    let mixed = {
        let Command::Render { mut params, .. } = render(&input, &preview, Some(60), None, None) else { unreachable!() };
        params.io.upscale_factor = 0.5;
        Command::Render { input: input.clone(), source_generation: 1, film: "kodak_portra_400".into(),
            paper: "kodak_portra_endura".into(), params, limit_preview: false, preview_path: preview.clone(),
            interactive_scale: None, crop: None, read_long_side: None, region: None, print_meter: false }
    };
    assert!(send(5, mixed).unwrap_err().to_string().contains("factor must be 1"));
    drop(send);
    assert_eq!(session.output.as_ref().unwrap().id, 3);
    assert_ne!(session.output.as_ref().unwrap().image.data.as_ptr(), image);
    std::fs::remove_dir_all(dir).unwrap();
}

#[test]
fn working_source_is_resampled_once_per_size() {
    let source = ImageBuf::from_data(4, 2, vec![0.5; 24]);
    let mut scaled = None;
    let first = working_source(&source, &mut scaled, (2, 1), rescale_preview_input_fast)
        .data
        .as_ptr();
    assert_eq!(
        working_source(&source, &mut scaled, (2, 1), rescale_preview_input_fast)
            .data
            .as_ptr(),
        first
    );
    assert_eq!(
        working_source(&source, &mut scaled, (1, 1), rescale_preview_input_fast).width,
        1
    );
    let full = working_source(&source, &mut scaled, (4, 2), rescale_preview_input_fast);
    assert_eq!(full.data.as_ptr(), source.data.as_ptr());
    assert!(scaled.is_none());
}
#[test]
fn save_reads_the_apps_border_options() {
    use spektrafilm_io::border::Rgb;
    // As `saveCommand` in the app's EditorModel writes it.
    let request: Request = serde_json::from_str(
        r##"{"id": 1, "command": "save", "render_id": 1, "output": "out.png", "rotate_cw": 0,
                "border": "white", "instagram": true,
                "border_options": {"width": 0.05, "line": 0.004, "color": "#1f2a44", "line_color": "#000000"}}"##,
    )
    .unwrap();
    let Command::Save {
        border,
        border_options,
        instagram,
        save_options,
        crop_after_post,
        ..
    } = request.command
    else {
        panic!("not a save")
    };
    assert_eq!(border, Some(BorderStyle::Solid));
    assert!(instagram);
    assert_eq!(save_options.jpeg_quality, 95);
    assert!(save_options.copy_metadata);
    assert_eq!(save_options.bit_depth, None);
    assert_eq!(save_options.color_space, "sRGB");
    assert!(!crop_after_post, "existing clients retain their original Post/crop order");
    assert_eq!(
        border_options,
        BorderOptions {
            width: Some(0.05),
            color: Rgb([0x1f, 0x2a, 0x44]),
            ..Default::default()
        }
    );
}

#[test]
fn stale_preview_cannot_be_saved() {
    let mut session = Session {
        output: Some(Rendered {
            id: 2,
            key: Value::Null,
            response: Value::Null,
            source: "source.png".into(),
            film: "kodak_gold_200".into(),
            encoding: Encoding::from(true),
            post: PostParams::default(),
            image: ImageBuf::from_data(1, 1, vec![0.0; 3]),
        }),
        ..Default::default()
    };
    let request = Request {
        id: 3,
        command: Command::Save {
            render_id: 1,
            output: "unused.png".into(),
            save_options: Default::default(),
            crop_after_post: false,
            border: None,
            border_options: BorderOptions::default(),
            instagram: false,
            crop: None,
            rotate_cw: 0,
            fit: None,
        },
    };
    assert!(
        session
            .handle(request, Path::new("."))
            .unwrap_err()
            .to_string()
            .contains("preview changed")
    );
}
