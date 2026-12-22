//! Qlick Lab: the film's grey axis the lab scanner inverts on, after Negs 0.22.1's `negative::NeutralAxis`: greys
//! from [`STOPS`]'s darkest to its brightest, filmed and developed with the photograph's film and settings, the
//! camera, Prep, the couplers and halation left out ([`Pipeline::film_greys`]).

use crate::pipeline::Pipeline;
use crate::tone_curve::STOPS;

const AXIS_STEP: f64 = 0.125;

#[derive(Debug, Clone)]
pub struct NeutralAxis {
    density: Vec<[f64; 3]>,
}

impl NeutralAxis {
    pub fn new(pipeline: &Pipeline) -> Self {
        let count = ((STOPS.1 - STOPS.0) / AXIS_STEP).round() as usize + 1;
        let stops: Vec<f64> = (0..count).map(|i| STOPS.0 + i as f64 * AXIS_STEP).collect();
        let mut density = pipeline.film_greys(&stops);
        // Never thinner for more light, so it inverts.
        for i in 1..count {
            for c in 0..3 {
                density[i][c] = density[i][c].max(density[i - 1][c]);
            }
        }
        Self { density }
    }

    /// Each dye's density on a grey exposed `stops` (per layer) over mid-grey.
    pub fn density(&self, stops: [f64; 3]) -> [f64; 3] {
        let last = self.density.len() - 1;
        [0, 1, 2].map(|c| {
            let x = ((stops[c] - STOPS.0) / AXIS_STEP).clamp(0.0, last as f64);
            let i = (x.floor() as usize).min(last - 1);
            let t = x - i as f64;
            self.density[i][c] * (1.0 - t) + self.density[i + 1][c] * t
        })
    }
}
