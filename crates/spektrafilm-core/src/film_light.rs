//! Qlick Lab: White Balance's "Film light": the RAW balanced for the light
//! the loaded film is made for, as a film sees the world. A daylight film
//! sees D55 as white, so tungsten light turns orange on it; a tungsten film
//! sees a 3200 K lamp as white, so daylight turns blue.
use std::collections::HashMap;
use std::path::Path;
use std::sync::Mutex;

use spektrafilm_io::{RawWhiteBalance, RawWhiteBalanceMode};

use crate::params::RuntimeParams;
use crate::profile::{self, Profile};

/// The colour temperature `film` is balanced for, read from its reference
/// illuminant: a blackbody's own (`BB3200`), 3200 K for a tungsten lamp
/// (`T`, `A`), else daylight ([`spektrafilm_io::FILM_DAYLIGHT_K`]).
pub fn film_light_kelvin(film: &Profile) -> f64 {
    illuminant_kelvin(&film.info.reference_illuminant)
}

fn illuminant_kelvin(illuminant: &str) -> f64 {
    let name = illuminant.trim().to_ascii_uppercase();
    if let Some(kelvin) = name.strip_prefix("BB").and_then(|k| k.parse::<f64>().ok()) {
        return kelvin;
    }
    match name.as_str() {
        "T" | "A" | "TUNGSTEN" => spektrafilm_io::FILM_TUNGSTEN_K,
        _ => spektrafilm_io::FILM_DAYLIGHT_K,
    }
}

/// Writes the film's light into a Film light balance, so the decoder (which
/// knows no film) balances for it. Other modes are left as they are.
pub fn resolve(params: &mut RuntimeParams, film: &Profile) {
    if params.io.raw_white_balance.mode == RawWhiteBalanceMode::FilmLight {
        params.io.raw_white_balance = RawWhiteBalance::film_light(film_light_kelvin(film));
    }
}

/// [`resolve`] for the film named `film` under `data`, whose light is read
/// once and kept.
pub fn resolve_by_name(params: &mut RuntimeParams, data: &Path, film: &str) -> Result<(), profile::ProfileError> {
    if params.io.raw_white_balance.mode != RawWhiteBalanceMode::FilmLight {
        return Ok(());
    }
    static KNOWN: Mutex<Option<HashMap<String, f64>>> = Mutex::new(None);
    let known = KNOWN.lock().ok().and_then(|map| map.as_ref().and_then(|m| m.get(film).copied()));
    let kelvin = match known {
        Some(kelvin) => kelvin,
        None => {
            let kelvin = film_light_kelvin(&profile::load_profile_by_name(data, film)?);
            if let Ok(mut map) = KNOWN.lock() {
                map.get_or_insert_with(HashMap::new).insert(film.to_owned(), kelvin);
            }
            kelvin
        }
    };
    params.io.raw_white_balance = RawWhiteBalance::film_light(kelvin);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn reference_illuminants_name_their_light() {
        assert_eq!(illuminant_kelvin("D55"), spektrafilm_io::FILM_DAYLIGHT_K);
        assert_eq!(illuminant_kelvin("BB3200"), 3200.0);
        assert_eq!(illuminant_kelvin("T"), spektrafilm_io::FILM_TUNGSTEN_K);
        assert_eq!(illuminant_kelvin(""), spektrafilm_io::FILM_DAYLIGHT_K);
    }

    /// Daylight films balance for D55, tungsten films for a 3200 K lamp.
    #[test]
    fn film_light_follows_the_loaded_film() {
        let data = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../data");
        for (film, kelvin) in [("kodak_portra_400", 5500.0), ("fujifilm_velvia_50", 5500.0),
                               ("kodak_vision3_500t", 3200.0), ("cinestill_800t", 3200.0)] {
            let mut params = RuntimeParams::default();
            params.io.raw_white_balance.mode = RawWhiteBalanceMode::FilmLight;
            params.io.raw_white_balance.temperature = 9000.0;
            resolve_by_name(&mut params, &data, film).unwrap();
            assert_eq!(params.io.raw_white_balance.temperature, kelvin, "{film}");
            assert_eq!(params.io.raw_white_balance.mode, RawWhiteBalanceMode::FilmLight);
        }
        // Other modes are untouched.
        let mut params = RuntimeParams::default();
        resolve_by_name(&mut params, &data, "kodak_vision3_500t").unwrap();
        assert_eq!(params.io.raw_white_balance, RawWhiteBalance::default());
    }
}
