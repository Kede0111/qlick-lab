//! Halation presets against frozen upstream experimental 28bf883 references
//! (scripts/parity/freeze_halation_presets.py): the `(use, antihalation)`
//! table, and the effective halation params after upstream's `digest_params`
//! for every profile this repository ships.

use serde::Deserialize;
use spektrafilm_core::{params::RuntimeParams, pipeline, profile};
use std::path::{Path, PathBuf};

#[derive(Deserialize)]
struct Fixture {
    table: Vec<TableRow>,
    profiles: Vec<ProfileCase>,
}

#[derive(Deserialize)]
struct TableRow {
    #[serde(rename = "use")]
    usage: String,
    antihalation: String,
    sigma_um: [f64; 3],
    strength: [f64; 3],
}

#[derive(Deserialize)]
struct ProfileCase {
    stock: String,
    #[serde(rename = "use")]
    usage: String,
    antihalation: String,
    is_bw: bool,
    halation_first_sigma_um: [f64; 3],
    halation_strength: [f64; 3],
}

fn fixture() -> Fixture {
    serde_json::from_str(include_str!("fixtures/halation_presets_python_28bf883.json")).unwrap()
}

fn data_dir() -> PathBuf {
    Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data")
}

#[test]
fn preset_table_matches_python() {
    let fixture = fixture();
    assert_eq!(fixture.table.len(), 6);
    for row in &fixture.table {
        assert_eq!(
            pipeline::halation_preset(&row.usage, &row.antihalation),
            Some((row.sigma_um, row.strength)),
            "{} / {}",
            row.usage,
            row.antihalation
        );
    }
    assert_eq!(pipeline::halation_preset("still", "unknown"), None);
    assert_eq!(pipeline::halation_preset("unknown", "strong"), None);
}

/// Upstream keeps a B&W stock's channel 0 (`match_channels`); the
/// three-lane engine broadcasts it.
fn lanes(values: [f64; 3], bw: bool) -> [f64; 3] {
    if bw { [values[0]; 3] } else { values }
}

#[test]
fn every_shipped_profile_digests_like_python() {
    let fixture = fixture();
    let data = data_dir();
    let mut shipped: Vec<String> = std::fs::read_dir(data.join("profiles"))
        .unwrap()
        .filter_map(|entry| {
            let path = entry.unwrap().path();
            (path.extension()? == "json").then(|| path.file_stem().unwrap().to_string_lossy().into_owned())
        })
        .collect();
    shipped.sort();
    let frozen: Vec<&str> = fixture.profiles.iter().map(|case| case.stock.as_str()).collect();
    assert_eq!(frozen, shipped, "refreeze the fixture after adding or removing profiles");
    for case in &fixture.profiles {
        let film = profile::load_profile_by_name(&data, &case.stock).unwrap();
        assert_eq!((film.info.usage.as_str(), film.info.antihalation.as_str()),
                   (case.usage.as_str(), case.antihalation.as_str()), "{}", case.stock);
        let film = profile::resolve_for_render(film, None);
        let mut params = RuntimeParams::default();
        pipeline::apply_film_specific_params(&film, &mut params);
        let h = &params.film_render.halation;
        assert_eq!(h.first_sigma_um(), lanes(case.halation_first_sigma_um, case.is_bw), "{}", case.stock);
        assert_eq!(h.strength(), lanes(case.halation_strength, case.is_bw), "{}", case.stock);
    }
}

/// The halation a film gets with no edit is spektrafilm's: the GUI's default
/// halation settings (all but the per-film preset), upstream's whole-image
/// model, not Qlick Lab's highlight source.
#[test]
fn default_halation_is_spektrafilms() {
    let state: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(data_dir().join("presets/spektrafilm-gui-default-28bf883.json")).unwrap()).unwrap();
    let ours = serde_json::to_value(RuntimeParams::default().film_render.halation).unwrap();
    for (key, value) in state["halation"].as_object().unwrap() {
        if key == "halation_strength" || key == "halation_first_sigma_um" {
            continue; // the film's preset, checked above
        }
        let (a, b) = (&ours[key], value);
        let same = match (a.as_f64(), b.as_f64()) {
            (Some(x), Some(y)) => (x - y).abs() < 1e-6,
            _ => a == b,
        };
        assert!(same, "{key}: ours {a}, spektrafilm {b}");
    }
    let defaults = RuntimeParams::default().film_render.halation;
    assert!(!defaults.highlights_only);
    assert!(defaults.source().is_none());
}

/// With the defaults, the halation is upstream's: the bounced light is added
/// over the whole image, then renormalized, so a channel's total light is kept
/// (the light itself gives up what its glow gets).
#[test]
fn default_halation_keeps_each_channels_light() {
    use spektrafilm_math::image::ImageBuf;
    use spektrafilm_math::precision::Scalar;
    let backend = spektrafilm_gpu::cpu_backend::CpuBackend;
    let (w, h) = (96u32, 96u32);
    let mut data: Vec<Scalar> = vec![0.0 as Scalar; (w * h * 3) as usize];
    for y in 40..56 {
        for x in 40..56 {
            for c in 0..3 {
                data[((y * w + x) * 3 + c) as usize] = 16.0 as Scalar;
            }
        }
    }
    let image = ImageBuf::from_data(w, h, data);
    let mut params = RuntimeParams::default();
    params.film_render.halation.halation_strength = Some([0.08, 0.02, 0.0]);
    params.film_render.halation.scatter_amount = 0.0;
    params.camera.film_format_mm = 0.96; // 10 µm pixels: a 65 µm glow spans several
    let out = spektrafilm_core::stages::filming::optical_effects(image.clone(), &params, &backend);
    let total = |img: &ImageBuf, c: usize| img.data.iter().skip(c).step_by(3).map(|&v| v as f64).sum::<f64>();
    for c in 0..3 {
        let (before, after) = (total(&image, c), total(&out, c));
        assert!((after - before).abs() / before < 2e-3, "channel {c}: {before} -> {after}");
    }
    let centre = |img: &ImageBuf| img.get(48, 48)[0];
    assert!(centre(&out) < centre(&image), "the light gives up its glow");
    assert!(out.get(60, 48)[0] > out.get(60, 48)[1], "a red rim beside it");
}
