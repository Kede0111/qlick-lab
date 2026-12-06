//! Auto exposure against frozen upstream experimental 28bf883 references
//! (scripts/parity/freeze_autoexposure_reference.py): the full-frame metering
//! preview and `measure_raw_autoexposure_ev` for every metering method.

use serde::Deserialize;
use spektrafilm_core::stages::filming;
use spektrafilm_math::{image::ImageBuf, precision::{from_f64, to_f64}};
use std::collections::BTreeMap;

#[derive(Deserialize)]
struct Fixture {
    previews: Vec<PreviewCase>,
    raw_fields: Vec<RawCase>,
}

#[derive(Deserialize)]
struct PreviewCase {
    height: u32,
    width: u32,
    offset: f64,
    scale: f64,
    shape: [u32; 3],
    sum: f64,
    sum_sq: f64,
    indices: Vec<usize>,
    values: Vec<f64>,
    ev: BTreeMap<String, f64>,
}

#[derive(Deserialize)]
struct RawCase {
    height: u32,
    width: u32,
    offset: f64,
    scale: f64,
    ev: BTreeMap<String, f64>,
}

fn fixture() -> Fixture {
    serde_json::from_str(include_str!("fixtures/autoexposure_python_28bf883.json")).unwrap()
}

/// The fixture's integer-generated frame (`frame` in the freeze script).
fn frame(height: u32, width: u32, offset: f64, scale: f64) -> ImageBuf {
    let (h, w) = (height as i64, width as i64);
    let mut data = Vec::with_capacity((h * w * 3) as usize);
    for y in 0..h {
        for x in 0..w {
            let bright = (6 * y - 2 * h).pow(2) + (6 * x - (18 * w).div_euclid(5)).pow(2) <= h * h;
            for c in 0..3 {
                let v = offset + scale * ((131 * y + 71 * x + 37 * c + (x * y) % 17) % 97) as f64 / 97.0;
                data.push(from_f64(if bright { 4.0 * v } else { v }));
            }
        }
    }
    ImageBuf::from_data(width, height, data)
}

#[cfg(feature = "precision-f64")]
const VALUE_TOLERANCE: f64 = 1e-12;
#[cfg(not(feature = "precision-f64"))]
const VALUE_TOLERANCE: f64 = 1e-6;
#[cfg(feature = "precision-f64")]
const EV_TOLERANCE: f64 = 1e-12;
#[cfg(not(feature = "precision-f64"))]
const EV_TOLERANCE: f64 = 1e-6;

#[test]
fn metering_preview_matches_python() {
    for case in fixture().previews {
        let image = frame(case.height, case.width, case.offset, case.scale);
        let preview = filming::metering_preview(&image);
        let label = format!("{}x{}", case.height, case.width);
        assert_eq!([preview.height, preview.width, 3], case.shape, "{label}");
        let values: Vec<f64> = preview.data.iter().map(|&v| to_f64(v)).collect();
        for (&i, &expected) in case.indices.iter().zip(&case.values) {
            assert!((values[i] - expected).abs() < VALUE_TOLERANCE, "{label} [{i}]: {} vs {expected}", values[i]);
        }
        let sum: f64 = values.iter().sum();
        let sum_sq: f64 = values.iter().map(|v| v * v).sum();
        assert!((sum - case.sum).abs() < VALUE_TOLERANCE * values.len() as f64, "{label} sum {sum} vs {}", case.sum);
        assert!((sum_sq - case.sum_sq).abs() < VALUE_TOLERANCE * values.len() as f64 * 16.0, "{label} sum of squares");
        for (method, expected) in &case.ev {
            let ev = filming::measure_raw_autoexposure_ev(&preview, method, 1.0);
            assert!((ev - expected).abs() < EV_TOLERANCE, "{label} {method}: {ev} vs {expected}");
        }
    }
}

#[test]
fn raw_metering_matches_python_for_every_method() {
    let fixture = fixture();
    for case in fixture.raw_fields {
        assert_eq!(case.ev.len(), 8);
        let raw = frame(case.height, case.width, case.offset, case.scale);
        for (method, expected) in &case.ev {
            let ev = filming::measure_raw_autoexposure_ev(&raw, method, 1.0);
            assert!(
                (ev - expected).abs() < EV_TOLERANCE,
                "{}x{} {method}: {ev} vs {expected}",
                case.height,
                case.width
            );
        }
    }
}

/// The target scales the metered value: a field at 2 meters 1 EV down to
/// the default target of 1, and 0 EV to a target of 2.
#[test]
fn target_sets_the_metered_level() {
    let raw = ImageBuf::from_data(2, 2, vec![from_f64(2.0); 12]);
    assert!((filming::measure_raw_autoexposure_ev(&raw, "average", 1.0) + 1.0).abs() < 1e-12);
    assert!(filming::measure_raw_autoexposure_ev(&raw, "average", 2.0).abs() < 1e-12);
}

/// Qlick Lab: a harsh-light frame. A mid-grey subject (textured around 1)
/// fills most of it; a sunlit area four stops brighter fills `bright` of it,
/// at the top; `specular` of the frame, in the middle, is eight stops over.
fn harsh_light(bright: f64, specular: f64) -> ImageBuf {
    let (w, h) = (240u32, 160u32);
    let mut data = Vec::with_capacity((w * h * 3) as usize);
    let specular_rows = (specular * h as f64).round() as u32;
    let first_specular = h / 2 - specular_rows / 2;
    for y in 0..h {
        for x in 0..w {
            let texture = 2f64.powf(((x * 7 + y * 13) % 11) as f64 / 10.0 - 0.5);
            let v = if (y as f64) < bright * h as f64 {
                16.0 * texture
            } else if (first_specular..first_specular + specular_rows).contains(&y) {
                256.0
            } else {
                texture
            };
            data.extend([from_f64(v); 3]);
        }
    }
    ImageBuf::from_data(w, h, data)
}

/// Qlick Lab: the `scene` meter averages in stops, so a sunlit area pulls it
/// for what it is (a share of its four stops), where a linear average is
/// dragged under the subject by more than two stops; specular highlights and
/// clipped sun, a few percent of the frame, don't move it.
#[test]
fn scene_metering_holds_the_subject_in_harsh_light() {
    let frame = harsh_light(0.3, 0.0);
    let scene = filming::measure_raw_autoexposure_ev(&frame, "scene", 1.0);
    let average = filming::measure_raw_autoexposure_ev(&frame, "average", 1.0);
    let center = filming::measure_raw_autoexposure_ev(&frame, "center_weighted", 1.0);
    assert!(scene > -1.4 && scene < 0.0, "scene {scene}");
    assert!(average < -2.2, "average {average}");
    assert!(center < -1.9, "center-weighted {center}");
    // Auto from an exposure as shot at 0: half the way down.
    let auto = filming::scene_exposure_ev(scene, 0.0);
    assert!(auto > -0.7 && auto < 0.0, "auto {auto}");
    // Sun and speculars over 2 % of the frame: nothing.
    let sun = filming::measure_raw_autoexposure_ev(&harsh_light(0.3, 0.02), "scene", 1.0);
    assert!((sun - scene).abs() < 0.12, "{sun} against {scene}");
    let sun_linear = filming::measure_raw_autoexposure_ev(&harsh_light(0.3, 0.02), "average", 1.0);
    assert!(sun_linear < average - 0.7, "the linear average falls by {}", average - sun_linear);
}

/// Qlick Lab: an evenly lit grey frame meters to its level, and a single
/// value meters as itself, as the print's grey reference meters it.
#[test]
fn scene_metering_reads_a_grey_field_as_itself() {
    let grey = ImageBuf::from_data(8, 6, vec![from_f64(0.5); 8 * 6 * 3]);
    assert!((filming::measure_raw_autoexposure_ev(&grey, "scene", 1.0) - 1.0).abs() < 1e-9);
    assert!((filming::measure_field_autoexposure_ev(&[2.0], 1, 1, "scene", 1.0) + 1.0).abs() < 1e-12);
    assert!(filming::METERING_METHODS.contains(&"scene"));
}

/// Qlick Lab: Auto corrects the exposure as shot four fifths of the way up,
/// half of the way down.
#[test]
fn scene_exposure_moves_part_of_the_way_from_as_shot() {
    assert!((filming::scene_exposure_ev(2.0, 1.0) - 1.8).abs() < 1e-12);
    assert!((filming::scene_exposure_ev(-1.0, 1.0) - 0.0).abs() < 1e-12);
    assert!((filming::scene_exposure_ev(0.9, 0.9) - 0.9).abs() < 1e-12);
}

fn stock(name: &str) -> spektrafilm_core::profile::Profile {
    let data = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
    spektrafilm_core::profile::load_profile_by_name(&data, name).unwrap()
}

/// Qlick Lab: a slide film holds fewer stops over mid-grey than a colour
/// negative, and none holds less than a stop.
#[test]
fn film_headroom_is_shorter_on_slide_film() {
    let slide = filming::film_headroom_stops(&stock("fujifilm_velvia_50"));
    let negative = filming::film_headroom_stops(&stock("kodak_portra_400"));
    assert!(slide >= 1.0 && slide < negative, "slide {slide}, negative {negative}");
    assert!(negative > 4.0, "negative {negative}");
}

/// Qlick Lab: the headroom cap keeps the brightest half-percent of a frame
/// half a stop under the film's headroom.
#[test]
fn headroom_cap_keeps_the_highlights_on_the_film() {
    let field: Vec<f64> = (0..1000).map(|i| if i < 990 { 1.0 } else { 8.0 }).collect();
    let cap = filming::headroom_ev_cap(&field, 3.0).unwrap();
    assert!((cap - (2.5 - 3.0)).abs() < 1e-12, "cap {cap}");
    assert!(filming::headroom_ev_cap(&[0.0; 4], 3.0).is_none());
}

/// Qlick Lab: under a harsh sun Auto Exposure brightens a dark subject less
/// on a short slide film; a frame with nothing bright exposes as before.
#[test]
fn harsh_sun_is_held_back_on_slide_film_and_a_plain_frame_is_unchanged() {
    // A dark subject (a stop and a half under) with a sunlit area three
    // stops over it on a fifth of the frame.
    let (w, h) = (200u32, 120u32);
    let mut data = Vec::with_capacity((w * h * 3) as usize);
    for y in 0..h {
        for x in 0..w {
            let texture = 2f64.powf(((x * 7 + y * 13) % 11) as f64 / 20.0 - 0.25);
            let v = if y < h / 5 { 2.8 * texture } else { 0.35 * texture };
            data.extend([from_f64(v); 3]);
        }
    }
    let sun = ImageBuf::from_data(w, h, data);
    let slide = filming::film_headroom_stops(&stock("fujifilm_velvia_50"));
    let free = filming::scene_autoexposure_ev(&sun, 0.0, None);
    let held = filming::scene_autoexposure_ev(&sun, 0.0, Some(slide));
    assert!(free > 0.0, "the meter brightens the subject: {free}");
    assert!(held < free - 0.1, "held {held} against {free}");

    let plain = harsh_light(0.0, 0.0);
    let negative = filming::film_headroom_stops(&stock("kodak_portra_400"));
    let before = filming::scene_exposure_ev(filming::measure_raw_autoexposure_ev(&plain, "scene", 1.0), 0.0);
    assert_eq!(filming::scene_autoexposure_ev(&plain, 0.0, None), before);
    assert_eq!(filming::scene_autoexposure_ev(&plain, 0.0, Some(negative)), before);
}
