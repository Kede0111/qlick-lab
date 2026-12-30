use std::{fs, path::Path, process::Command};

#[test]
fn invalid_spectral_setup_fails_without_writing_a_fallback_render() {
    let directory =
        std::env::temp_dir().join(format!("spektrafilm-cli-failures-{}", std::process::id()));
    fs::create_dir_all(&directory).unwrap();
    let input = directory.join("input.png");
    image::RgbImage::from_pixel(1, 1, image::Rgb([128, 128, 128]))
        .save(&input)
        .unwrap();
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    for (i, params) in [
        r#"{"io":{"input_gamut_compress":{"boundary":"typo"}}}"#,
        r#"{"settings":{"rgb_to_raw_method":"missing-method"}}"#,
    ]
    .into_iter()
    .enumerate()
    {
        let config = directory.join(format!("params-{i}.json"));
        let output = directory.join(format!("output-{i}.png"));
        fs::write(&config, params).unwrap();
        let result = Command::new(env!("CARGO_BIN_EXE_spektrafilm"))
            .env("SPEKTRAFILM_BACKEND", "cpu")
            .arg("process")
            .arg(&input)
            .arg("--output")
            .arg(&output)
            .args(["--film", "kodak_doublex", "--paper", "kodak_2302"])
            .arg("--data-dir")
            .arg(&data)
            .arg("--params")
            .arg(config)
            .output()
            .unwrap();
        assert!(!result.status.success());
        assert!(String::from_utf8_lossy(&result.stderr).contains("building spectral pipeline"));
        assert!(!output.exists());
    }
    fs::remove_dir_all(directory).unwrap();
}

/// The Frontier's keys on the print (`post.keys`) are in the file as on screen, and wait while the scanner reads the film.
#[test]
fn the_prints_keys_are_exported_and_wait_for_the_scanner() {
    let directory = std::env::temp_dir().join(format!("spektrafilm-cli-keys-{}", std::process::id()));
    fs::create_dir_all(&directory).unwrap();
    let input = directory.join("input.png");
    image::RgbImage::from_fn(32, 32, |x, y| image::Rgb([40 + 5 * x as u8, 120, 40 + 5 * y as u8])).save(&input).unwrap();
    let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    let export = |paper: &str, film: &str, keys: &str| {
        let (config, output) = (directory.join("params.json"), directory.join("output.png"));
        fs::write(&config, format!(r#"{{"film_render":{{"grain":{{"active":false}}}},"post":{{"keys":{keys}}}}}"#)).unwrap();
        let result = Command::new(env!("CARGO_BIN_EXE_spektrafilm"))
            .env("SPEKTRAFILM_BACKEND", "cpu")
            .arg("process").arg(&input).arg("--output").arg(&output)
            .args(["--film", film, "--paper", paper])
            .arg("--data-dir").arg(&data).arg("--params").arg(config)
            .output()
            .unwrap();
        assert!(result.status.success(), "{}", String::from_utf8_lossy(&result.stderr));
        image::open(&output).unwrap().to_rgb16().into_raw()
    };
    let (none, some) = ("{}", r#"{"m":6,"d":-4}"#);
    assert_ne!(export("kodak_portra_endura", "kodak_gold_200", none), export("kodak_portra_endura", "kodak_gold_200", some));
    assert_eq!(export("frontier_scan", "kodak_gold_200", none), export("frontier_scan", "kodak_gold_200", some));
    assert_ne!(export("frontier_scan", "fujifilm_velvia_50", none), export("frontier_scan", "fujifilm_velvia_50", some), "a slide is scanned as it is");
    fs::remove_dir_all(directory).unwrap();
}
