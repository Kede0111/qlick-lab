//! Qlick Lab: curves drawn through points, as an editor's: one for all three
//! channels, then one for each. They shape a lab's scan ([`crate::reprint`]),
//! the scene before the film ([`crate::prep`]) and the finished picture
//! ([`crate::post`]), each on its own scale.

use serde::{Deserialize, Serialize};

/// A curve's points, in and out, from 0 to 1.
pub type CurvePoints = Vec<[f32; 2]>;

pub(crate) fn straight() -> CurvePoints {
    vec![[0.0, 0.0], [1.0, 1.0]]
}

/// The curves of a photograph's channels; straight lines change nothing.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(default)]
pub struct ChannelCurves {
    pub curve: CurvePoints,
    pub curve_red: CurvePoints,
    pub curve_green: CurvePoints,
    pub curve_blue: CurvePoints,
}

impl Default for ChannelCurves {
    fn default() -> Self {
        Self { curve: straight(), curve_red: straight(), curve_green: straight(), curve_blue: straight() }
    }
}

impl ChannelCurves {
    /// `None` when every curve is a straight line.
    pub fn tabulated(&self) -> Option<Tabulated> {
        let all = Curve::new(&self.curve);
        let own = [&self.curve_red, &self.curve_green, &self.curve_blue].map(|points| Curve::new(points));
        (all.is_some() || own.iter().any(Option::is_some)).then_some(Tabulated { all, own })
    }

    /// Every value of the curves, for a key that says when they changed.
    pub(crate) fn bits(&self) -> impl Iterator<Item = u32> + '_ {
        [&self.curve, &self.curve_red, &self.curve_green, &self.curve_blue]
            .into_iter()
            .flat_map(|points| std::iter::once(points.len() as u32).chain(points.iter().flatten().map(|v| v.to_bits())))
    }
}

/// [`ChannelCurves`], ready to apply: all channels' curve, then each one's.
#[derive(Debug, Clone)]
pub struct Tabulated {
    all: Option<Curve>,
    own: [Option<Curve>; 3],
}

impl Tabulated {
    pub fn at(&self, channel: usize, v: f32) -> f32 {
        let v = self.all.as_ref().map_or(v, |curve| curve.at(v));
        self.own[channel].as_ref().map_or(v, |curve| curve.at(v))
    }
}

/// Linear to sRGB encoded.
pub(crate) fn encode(v: f32) -> f32 {
    if v <= 0.003_130_8 { 12.92 * v } else { 1.055 * v.powf(1.0 / 2.4) - 0.055 }
}

/// sRGB encoded to linear.
pub(crate) fn decode(v: f32) -> f32 {
    if v <= 0.040_45 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) }
}

/// A curve through its points, tabulated: a monotone cubic (Fritsch and
/// Carlson 1980), which never overshoots a point, as LightCraft's point
/// curves are drawn. Level before its first point and after its last.
#[derive(Debug, Clone)]
pub struct Curve(Vec<f32>);

const CURVE_SIZE: usize = 4096;
/// The most points a curve reads.
const CURVE_POINTS: usize = 16;

impl Curve {
    /// `None` for a straight line from black to white.
    pub fn new(points: &[[f32; 2]]) -> Option<Self> {
        let mut p: Vec<[f64; 2]> = points
            .iter()
            .filter(|p| p.iter().all(|v| v.is_finite()))
            .take(CURVE_POINTS)
            .map(|p| p.map(|v| v.clamp(0.0, 1.0) as f64))
            .collect();
        p.sort_by(|a, b| a[0].total_cmp(&b[0]));
        p.dedup_by(|b, a| b[0] - a[0] < 1e-4);
        if p.is_empty() || p[0][0] == 0.0 && p[p.len() - 1][0] == 1.0 && p.iter().all(|p| p[0] == p[1]) {
            return None;
        }
        let n = p.len();
        let slopes: Vec<f64> = p.windows(2).map(|w| (w[1][1] - w[0][1]) / (w[1][0] - w[0][0])).collect();
        let mut tangents = vec![0.0; n];
        for i in 0..n {
            tangents[i] = match (i.checked_sub(1).map(|j| slopes[j]), slopes.get(i)) {
                (Some(a), Some(&b)) => if a * b > 0.0 { (a + b) / 2.0 } else { 0.0 },
                (Some(a), None) => a,
                (None, Some(&b)) => b,
                (None, None) => 0.0,
            };
        }
        for (i, &d) in slopes.iter().enumerate() {
            if d == 0.0 {
                (tangents[i], tangents[i + 1]) = (0.0, 0.0);
                continue;
            }
            let (a, b) = (tangents[i] / d, tangents[i + 1] / d);
            let length = a.hypot(b);
            if length > 3.0 {
                (tangents[i], tangents[i + 1]) = (3.0 / length * a * d, 3.0 / length * b * d);
            }
        }
        let at = |x: f64| {
            if x <= p[0][0] {
                return p[0][1];
            }
            if x >= p[n - 1][0] {
                return p[n - 1][1];
            }
            let i = p.partition_point(|p| p[0] <= x) - 1;
            let h = p[i + 1][0] - p[i][0];
            let t = (x - p[i][0]) / h;
            let (t2, t3) = (t * t, t * t * t);
            (2.0 * t3 - 3.0 * t2 + 1.0) * p[i][1]
                + (t3 - 2.0 * t2 + t) * h * tangents[i]
                + (3.0 * t2 - 2.0 * t3) * p[i + 1][1]
                + (t3 - t2) * h * tangents[i + 1]
        };
        Some(Self::tabulate(|x| at(x as f64).clamp(0.0, 1.0) as f32))
    }

    pub(crate) fn tabulate(at: impl Fn(f32) -> f32) -> Self {
        Self((0..CURVE_SIZE).map(|i| at(i as f32 / (CURVE_SIZE - 1) as f32)).collect())
    }

    pub fn at(&self, v: f32) -> f32 {
        let x = v.clamp(0.0, 1.0);
        let at = x * (CURVE_SIZE - 1) as f32;
        let i = (at as usize).min(CURVE_SIZE - 2);
        // What is beyond white or black stays beyond, by as much.
        self.0[i] + (self.0[i + 1] - self.0[i]) * (at - i as f32) + (v - x)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_curve_goes_through_its_points_and_never_past_them() {
        assert!(Curve::new(&straight()).is_none());
        let curve = Curve::new(&[[0.0, 0.0], [0.25, 0.15], [0.75, 0.9], [1.0, 1.0]]).unwrap();
        for (x, y) in [(0.0, 0.0), (0.25, 0.15), (0.75, 0.9), (1.0, 1.0)] {
            assert!((curve.at(x) - y).abs() < 1e-3, "{x}");
        }
        assert!(curve.0.windows(2).all(|w| w[1] >= w[0]));
        // The ends move too: a black lifted, a white held down.
        let faded = Curve::new(&[[0.0, 0.1], [1.0, 0.9]]).unwrap();
        assert!((faded.at(0.0) - 0.1).abs() < 1e-6 && (faded.at(1.0) - 0.9).abs() < 1e-6);
        // Points out of order, twice in a place, or not numbers.
        assert!(Curve::new(&[[1.0, 1.0], [0.5, 0.6], [0.5, 0.2], [f32::NAN, 0.1], [0.0, 0.0]]).is_some());
    }

    #[test]
    fn all_channels_curve_comes_before_each_ones() {
        assert!(ChannelCurves::default().tabulated().is_none());
        let curves = ChannelCurves { curve: vec![[0.0, 0.0], [0.5, 0.7], [1.0, 1.0]], curve_red: vec![[0.0, 0.2], [1.0, 1.0]], ..Default::default() };
        let tabulated = curves.tabulated().unwrap();
        assert!((tabulated.at(1, 0.5) - 0.7).abs() < 1e-3);
        assert!((tabulated.at(0, 0.5) - (0.2 + 0.8 * 0.7)).abs() < 1e-3);
        // A preset, or a sidecar, from before the curves.
        let post: crate::post::PostParams = serde_json::from_str(r#"{"contrast": 12.0}"#).unwrap();
        assert!(post.contrast == 12.0 && post.curves == ChannelCurves::default());
        let prep: crate::prep::PrepParams = serde_json::from_str(r#"{"curve": [[0.0, 0.1], [1.0, 1.0]]}"#).unwrap();
        assert!(prep.curves.curve[0] == [0.0, 0.1] && prep.reshapes());
        let json = serde_json::to_value(&prep).unwrap();
        assert_eq!(json["curve_blue"], serde_json::json!([[0.0, 0.0], [1.0, 1.0]]), "beside the other settings");
    }
}
