// Qlick Lab — GPL-3.0-only.
import CoreGraphics
import Foundation

/// The ink of what's drawn on the contact sheet by hand: a wax pencil, nearly solid, and a dry brush, whose bristles
/// run out of ink and leave the paper showing.
///
/// A stroke is a centre line with a width at each point. It's laid as a bundle of bristles side by side, each a run
/// of small dabs, kept or left out by a seeded noise: the same drawing always has the same grain, on screen at any
/// size and in print, where it stays vector.
enum BristleInk {
    enum Nib: Sendable { case pencil, brush }

    struct Stroke: Sendable {
        var points: [CGPoint]
        var widths: [CGFloat]
        var nib = Nib.pencil
        /// A bristle's width, where it isn't a share of the stroke's.
        var grain: CGFloat? = nil
        /// The most bristles side by side, with a `grain`.
        var most = 44
        /// How far the brush goes before it runs dry; nil for the stroke's own length. Fixed for what's drawn by hand,
        /// whose grain mustn't move while the line gets longer.
        var dries: CGFloat? = nil

        /// In the photograph's space, where a nib broader than a hand's has more bristles, not broader ones.
        var bristled: Stroke {
            let broad: CGFloat = nib == .brush ? 0.1 : 0.036, bristles: CGFloat = nib == .brush ? 26 : 8
            guard grain == nil, (widths.max() ?? 0) > broad else { return self }
            var stroke = self
            stroke.grain = broad / bristles
            stroke.most = 120
            return stroke
        }

        var length: CGFloat { zip(points, points.dropFirst()).reduce(0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) } }
        var bounds: CGRect {
            guard let first = points.first else { return .null }
            var low = first, high = first
            for p in points { low.x = min(low.x, p.x); low.y = min(low.y, p.y); high.x = max(high.x, p.x); high.y = max(high.y, p.y) }
            let pad = (widths.max() ?? 0) * 0.7
            return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y).insetBy(dx: -pad, dy: -pad)
        }
    }

    /// The dabs of `strokes`, a few to a path: filled one after another in an opaque ink they are one drawing, and many
    /// small paths fill ten times faster than one that crosses itself thousands of times. `progress` (0…1) stops the
    /// hand part-way, stroke after stroke. `plain` leaves the grain out, for a drawing too small to show it.
    static func paths(_ strokes: [Stroke], seed: UInt32, progress: CGFloat = 1, plain: Bool = false) -> [CGPath] {
        let path = Dabs()
        let whole = strokes.reduce(0) { $0 + $1.length }
        var left = whole * min(max(progress, 0), 1)
        for (index, stroke) in strokes.enumerated() {
            guard left > 0 || progress >= 1 else { break }
            let length = stroke.length
            lay(stroke, seed: seed &+ UInt32(truncatingIfNeeded: index) &* 7919, upTo: progress >= 1 ? nil : min(left, length), plain: plain, in: path)
            left -= length
        }
        return path.all
    }

    private final class Dabs {
        private(set) var all: [CGPath] = []
        private var last = CGMutablePath(), count = 0
        func add(_ outline: [CGPoint]) {
            if count == 0 { last = CGMutablePath(); all.append(last) }
            last.addLines(between: outline)
            last.closeSubpath()
            count = (count + 1) % 12
        }
        func add(dot rect: CGRect) { let path = CGMutablePath(); path.addEllipse(in: rect); all.append(path) }
    }

    /// Points evenly spaced along a line, each with its width, its unit normal and how far along it is.
    private struct Sample { var p: CGPoint, w: CGFloat, n: CGPoint }

    private static func samples(_ stroke: Stroke, step: CGFloat, upTo end: CGFloat?) -> [Sample] {
        let points = stroke.points
        guard points.count >= 2 else { return [] }
        var result: [Sample] = [], travelled: CGFloat = 0, next: CGFloat = 0
        func width(_ i: Int) -> CGFloat { stroke.widths.isEmpty ? 0 : stroke.widths[min(i, stroke.widths.count - 1)] }
        for i in 0..<(points.count - 1) {
            let a = points[i], b = points[i + 1], d = hypot(b.x - a.x, b.y - a.y)
            guard d > 0 else { continue }
            while next <= travelled + d {
                if let end, next > end { break }
                let t = (next - travelled) / d
                result.append(Sample(p: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), w: width(i) + (width(i + 1) - width(i)) * t, n: .zero))
                next += step
            }
            travelled += d
            if let end, travelled > end { break }
        }
        guard result.count >= 2 else { return [] }
        for i in result.indices {
            let a = result[max(i - 1, 0)].p, b = result[min(i + 1, result.count - 1)].p
            let d = max(hypot(b.x - a.x, b.y - a.y), 1e-9)
            result[i].n = CGPoint(x: -(b.y - a.y) / d, y: (b.x - a.x) / d)
        }
        return result
    }

    private static func noise(_ x: Int, _ y: Int, _ seed: UInt32) -> CGFloat {
        var h = UInt32(truncatingIfNeeded: x) &* 374_761_393 &+ UInt32(truncatingIfNeeded: y) &* 668_265_263 &+ seed &* 2_246_822_519
        h = (h ^ (h >> 13)) &* 1_274_126_177
        return CGFloat(h ^ (h >> 16)) / 4_294_967_296
    }

    /// The noise eased between its values `period` cells apart along the stroke.
    private static func streak(_ i: Int, _ lane: Int, period: CGFloat, _ seed: UInt32) -> CGFloat {
        let x = CGFloat(i) / period, cell = Int(x.rounded(.down)), t = x - CGFloat(cell), s = t * t * (3 - 2 * t)
        return noise(cell, lane, seed) * (1 - s) + noise(cell + 1, lane, seed) * s
    }

    private static func lay(_ stroke: Stroke, seed: UInt32, upTo end: CGFloat?, plain: Bool, in path: Dabs) {
        let widest = max(stroke.widths.max() ?? 0, 1e-6)
        let brush = stroke.nib == .brush
        let length = stroke.length
        // Fine enough for the grain, never more dabs than a long stroke needs.
        var step = stroke.grain.map { $0 * 1.5 } ?? widest * (plain ? 0.3 : brush ? 0.065 : 0.14)
        while length / step > 3000 { step *= 2 }
        let line = samples(stroke, step: step, upTo: end)
        guard line.count >= 2 else { return dot(stroke, in: path) }
        let lanes = plain ? 1 : stroke.grain.map { min(max(Int(widest / $0), 7), stroke.most) } ?? (brush ? 26 : 8)
        let full = max(Int(length / step), 1)
        for lane in 0..<lanes {
            let across = lanes == 1 ? 0 : (CGFloat(lane) + 0.5) / CGFloat(lanes) * 2 - 1
            let half = lanes == 1 ? 0.5 : 0.5 / CGFloat(lanes) * 1.35
            let own = noise(lane, 91, seed)
            // The bristles don't all touch down nor lift at the same place.
            let ragged = plain ? 0 : min(widest, stroke.grain.map { $0 * 40 } ?? widest) / step * (brush ? 0.55 : 0.12)
            let first = Int(own * ragged), last = full - Int(noise(lane, 37, seed) * ragged * (brush ? 1.5 : 1))
            let edge = abs(across) > 0.8 ? (abs(across) - 0.8) / 0.2 : 0
            var run: [Sample] = []
            func close() {
                if run.count >= 2 {
                    var near: [CGPoint] = [], far: [CGPoint] = []
                    near.reserveCapacity(run.count); far.reserveCapacity(run.count)
                    for (k, s) in run.enumerated() {
                        // A dab's ends are narrower, so no run looks cut square.
                        let ends = plain ? 1 : k == 0 || k == run.count - 1 ? 0.45 : 1
                        let middle = across * s.w / 2, reach = half * s.w * ends
                        near.append(CGPoint(x: s.p.x + s.n.x * (middle - reach), y: s.p.y + s.n.y * (middle - reach)))
                        far.append(CGPoint(x: s.p.x + s.n.x * (middle + reach), y: s.p.y + s.n.y * (middle + reach)))
                    }
                    path.add(near + far.reversed())
                }
                run.removeAll(keepingCapacity: true)
            }
            for (i, sample) in line.enumerated() {
                let inked: Bool
                if plain { inked = true }
                else if i < first || i > last { inked = false }
                else {
                    let along = stroke.dries.map { min(CGFloat(i) * step / $0, 1) } ?? CGFloat(i) / CGFloat(full)
                    let grain = noise(i, lane, seed &+ 5), slow = streak(i, lane, period: brush ? 26 : 14, seed &+ 11), broad = streak(i, lane / 4, period: brush ? 60 : 40, seed &+ 23)
                    let ink = brush ? 0.46 * grain + 0.28 * slow + 0.26 * broad : 0.4 * grain + 0.3 * slow + 0.3 * broad
                    // The brush dries as it goes; its edges and some of its bristles are drier than the rest.
                    let dry = brush ? (stroke.grain == nil ? 0.3 : 0.28) + 0.12 * (own - 0.3) + 0.12 * edge + 0.13 * along * along * along
                        : 0.19 + 0.06 * own + 0.17 * edge
                    inked = ink > dry
                }
                if inked { run.append(sample) } else { close() }
            }
            close()
        }
    }

    /// A press without a move: the nib's own mark.
    private static func dot(_ stroke: Stroke, in path: Dabs) {
        guard let p = stroke.points.first else { return }
        let r = (stroke.widths.max() ?? 0) / 2
        path.add(dot: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
    }
}
