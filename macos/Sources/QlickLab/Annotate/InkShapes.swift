// Qlick Lab — GPL-3.0-only.
import CoreGraphics
import Foundation

/// The elements ready to lay on the sheet, each drawn as a hand would, in several versions: arrows, rectangles and
/// crop corners, rings, crosses, scribbles, lines, blocks and stars. A version is a way of drawing; the seed changes its bow,
/// its wobble, its pressure and its overshoot, so the same version laid twice is never the same drawing.
enum InkShapes {
    /// How many versions of `kind` there are.
    static func count(_ kind: SheetMark.Kind) -> Int {
        switch kind {
        case .pencil, .brush, .text: 1
        case .arrow: 14
        case .frame: 9
        case .ring: 7
        case .cross: 6
        case .scribble: 9
        case .line: 8
        case .block: 7
        case .star: 6
        }
    }

    /// The versions that say the same thing: those that come one after another when none is held. The rest are chosen: a
    /// rectangle's corners alone, a ring crossed out.
    static func everyday(_ kind: SheetMark.Kind) -> [Int] {
        switch kind {
        case .frame: [0, 1, 8]
        case .ring: [0, 1, 2, 6]
        default: Array(0..<count(kind))
        }
    }

    /// An element from `a` to `b`: the tail and the tip of an arrow, the ends of a line, two opposite corners for the
    /// rest. `w` is the nib's width.
    static func strokes(_ kind: SheetMark.Kind, variant: Int, from a: CGPoint, to b: CGPoint, weight w: CGFloat, seed: UInt32) -> [BristleInk.Stroke] {
        let hand = Hand(seed: seed, w: w)
        let variant = ((variant % count(kind)) + count(kind)) % count(kind)
        let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(abs(b.x - a.x), w), height: max(abs(b.y - a.y), w))
        switch kind {
        case .pencil, .brush, .text: return []
        case .arrow: return hand.arrow(variant, from: a, to: b)
        case .line: return hand.underline(variant, from: a, to: b)
        case .frame: return hand.frame(variant, box)
        case .ring: return hand.ring(variant, box)
        case .cross: return hand.cross(variant, box)
        case .scribble: return hand.scribble(variant, box)
        case .block: return hand.block(variant, box)
        case .star: return hand.star(variant, box)
        }
    }
}

/// A hand holding a nib: every line it draws bows and trembles a little.
final class Hand {
    var random: RejectCross.Random
    let w: CGFloat

    init(seed: UInt32, w: CGFloat) { random = RejectCross.Random(seed: seed); self.w = w }

    typealias Stroke = BristleInk.Stroke

    func span(_ low: CGFloat, _ high: CGFloat) -> CGFloat { low + (high - low) * random.next() }
    func sign() -> CGFloat { random.next() < 0.5 ? -1 : 1 }

    // MARK: Lines

    /// A curve through `through`, smooth, trembling a little; it lands, varies in pressure and lifts off.
    func curve(_ through: [CGPoint], width k: CGFloat = 1, nib: BristleInk.Nib = .pencil, tremble: CGFloat = 1, land: CGFloat = 0.5, lift: CGFloat = 0.3) -> Stroke {
        var points: [CGPoint] = []
        let n = through.count
        guard n >= 2 else { return Stroke(points: through, widths: [w * k], nib: nib) }
        let per = max(3, min(28, 220 / n))
        for i in 0..<(n - 1) {
            let p0 = through[max(i - 1, 0)], p1 = through[i], p2 = through[i + 1], p3 = through[min(i + 2, n - 1)]
            for j in 0..<per {
                let t = CGFloat(j) / CGFloat(per), t2 = t * t, t3 = t2 * t
                func f(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3)
                }
                points.append(CGPoint(x: f(p0.x, p1.x, p2.x, p3.x), y: f(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        points.append(through[n - 1])
        return pressed(points, width: k, nib: nib, tremble: tremble, land: land, lift: lift)
    }

    /// `points` as drawn: the tremble of the hand and the pressure along the way.
    func pressed(_ points: [CGPoint], width k: CGFloat, nib: BristleInk.Nib, tremble: CGFloat = 1, land: CGFloat = 0.5, lift: CGFloat = 0.3) -> Stroke {
        let n = points.count - 1
        guard n >= 1 else { return Stroke(points: points, widths: [w * k], nib: nib) }
        // A hand trembles by the length it draws, not by the line: a short stroke is firm.
        let reach = zip(points, points.dropFirst()).reduce(CGFloat(0)) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) } / w
        let f1 = min(max(reach / 46, 0.4), 5) * span(0.8, 1.2), f2 = f1 * span(2.2, 3.1), p1 = span(0, 6.28), p2 = span(0, 6.28), p3 = span(0, 6.28), p4 = span(0, 6.28)
        let amp = w * 0.24 * tremble * min(reach / 34, 1)
        let beat = span(1.2, 3.4), swell = nib == .brush ? 0.06 : 0.14, scale = span(0.93, 1.08)
        var moved = points, widths: [CGFloat] = []
        widths.reserveCapacity(points.count)
        for i in 0...n {
            let t = CGFloat(i) / CGFloat(n)
            moved[i].x += amp * (sin(f1 * 6.28 * t + p1) + 0.5 * sin(f2 * 6.28 * t + p2))
            moved[i].y += amp * (cos(f1 * 6.28 * t + p3) + 0.5 * cos(f2 * 6.28 * t + p4))
            let down = RejectCross.smooth(min(t / 0.05, 1)), up = RejectCross.smooth(min((1 - t) / 0.12, 1))
            let soft: (CGFloat, CGFloat) = nib == .brush ? (0.9, 0.85) : (land, lift)
            widths.append(w * k * scale * (1 + swell * sin(beat * 6.28 * t + p1)) * (soft.0 + (1 - soft.0) * down) * (soft.1 + (1 - soft.1) * up))
        }
        return Stroke(points: moved, widths: widths, nib: nib)
    }

    /// A line from one point to another, bowed by a share of its length.
    func line(_ a: CGPoint, _ b: CGPoint, bow: CGFloat = 0.02, width k: CGFloat = 1, nib: BristleInk.Nib = .pencil, lift: CGFloat = 0.3) -> Stroke {
        let length = max(hypot(b.x - a.x, b.y - a.y), 1e-6), n = CGPoint(x: -(b.y - a.y) / length, y: (b.x - a.x) / length)
        let h = length * bow
        func at(_ t: CGFloat, _ off: CGFloat) -> CGPoint { CGPoint(x: a.x + (b.x - a.x) * t + n.x * off, y: a.y + (b.y - a.y) * t + n.y * off) }
        return curve([a, at(0.25, h * 0.75), at(0.5, h), at(0.75, h * 0.75), b], width: k, nib: nib, lift: lift)
    }

    // MARK: Arrows

    /// The frame an arrow is drawn in: `x` from its tail (0) to its tip (1), `y` across, in the same unit.
    struct Along {
        let a: CGPoint, b: CGPoint
        let length: CGFloat
        init(_ a: CGPoint, _ b: CGPoint) { self.a = a; self.b = b; length = max(hypot(b.x - a.x, b.y - a.y), 1e-6) }
        func callAsFunction(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let dx = b.x - a.x, dy = b.y - a.y
            return CGPoint(x: a.x + dx * x - dy * y, y: a.y + dy * x + dx * y)
        }
    }

    /// The two strokes of an arrow's head at `tip`, the shaft arriving from `from`.
    func head(_ tip: CGPoint, from: CGPoint, size: CGFloat, spread: CGFloat = 0.52, width k: CGFloat = 1, nib: BristleInk.Nib = .pencil, joined: Bool = false, bent: CGFloat = 0.05) -> [Stroke] {
        let angle = atan2(tip.y - from.y, tip.x - from.x)
        let first = angle + .pi - spread * span(0.85, 1.2), second = angle + .pi + spread * span(0.85, 1.2)
        let s1 = size * span(0.9, 1.12), s2 = size * span(0.85, 1.08)
        let e1 = CGPoint(x: tip.x + cos(first) * s1, y: tip.y + sin(first) * s1), e2 = CGPoint(x: tip.x + cos(second) * s2, y: tip.y + sin(second) * s2)
        // The point of the head goes a little past the shaft's end.
        let over = CGPoint(x: tip.x + cos(angle) * w * 0.3, y: tip.y + sin(angle) * w * 0.3)
        if joined {
            // One go: out along one side, round the point, back along the other.
            func mid(_ e: CGPoint, _ side: CGFloat) -> CGPoint {
                CGPoint(x: (e.x + over.x) / 2 - sin(angle) * size * bent * side, y: (e.y + over.y) / 2 + cos(angle) * size * bent * side)
            }
            let way1 = [e1, mid(e1, 1)], way2 = [mid(e2, -1), e2]
            return [curve(way1 + [over, over] + way2, width: k, nib: nib)]
        }
        return [line(e1, over, bow: bent, width: k, nib: nib, lift: 0.7), line(over, e2, bow: bent, width: k, nib: nib)]
    }

    func headSize(_ length: CGFloat, _ k: CGFloat = 1) -> CGFloat { min(max(length * 0.24, w * 5), w * 13) * k }

    func arrow(_ variant: Int, from a: CGPoint, to b: CGPoint) -> [Stroke] {
        let at = Along(a, b), L = at.length, s = sign()
        switch variant {
        case 0: // Straight and quick.
            return [line(a, b, bow: s * span(0.01, 0.03), lift: 0.8)] + head(b, from: a, size: headSize(L))
        case 1: // A slight bow, the head in one go.
            let h = s * span(0.08, 0.13)
            return [curve([a, at(0.3, h * 0.85), at(0.65, h), b], lift: 0.8)] + head(b, from: at(0.8, h * 0.62), size: headSize(L, 0.95), joined: true)
        case 2: // A wide arc.
            let h = s * span(0.3, 0.38)
            return [curve((0...8).map { at(CGFloat($0) / 8, h * sin(CGFloat($0) / 8 * .pi)) }, lift: 0.8)] + head(b, from: at(0.88, h * 0.4), size: headSize(L))
        case 3: // An S.
            let h = s * span(0.13, 0.19)
            return [curve((0...10).map { at(CGFloat($0) / 10, h * sin(CGFloat($0) / 10 * 2 * .pi)) }, lift: 0.8)] + head(b, from: at(0.88, -h * 0.65), size: headSize(L), joined: true)
        case 4: // One loop on the way.
            let r = span(0.13, 0.17)
            var way = [a, at(0.2, s * 0.05)]
            for i in 0...10 { let t = CGFloat(i) / 10 * 6.9 - 0.35; way.append(at(0.45 + CGFloat(i) * 0.008 + r * sin(t), s * (0.06 + r - r * cos(t)))) }
            return [curve(way + [at(0.8, s * 0.08), b], width: 0.95, lift: 0.8)] + head(b, from: at(0.84, s * 0.07), size: headSize(L, 0.9))
        case 5: // Curls all the way, then down to the tip.
            var way = [a]
            let turns = 3, n = 11 * turns, r = span(0.095, 0.115)
            for i in 0...n {
                let t = CGFloat(i) / CGFloat(n), angle = t * CGFloat(turns) * 2 * .pi
                way.append(at(0.1 + 0.62 * t - r * sin(angle), s * (0.16 + 0.05 * sin(t * 3) - r * 1.1 * cos(angle))))
            }
            return [curve(way + [at(0.88, s * 0.12), b], width: 0.9, tremble: 0.6, lift: 0.8)] + head(b, from: at(0.88, s * 0.12), size: headSize(L, 0.85))
        case 6: // Gone over twice.
            let h = s * span(0.03, 0.06), off = w * span(0.8, 1.3)
            let first = curve([a, at(0.5, h), b], width: 0.75, lift: 0.7)
            let second = curve([at(0.05, s * off / L), at(0.5, h + s * off / L * 1.2), at(0.97, -s * off / L * 0.3)], width: 0.7, lift: 0.5)
            let point = head(b, from: a, size: headSize(L), width: 0.75), again = head(at(1 + w * 0.3 / L, 0), from: a, size: headSize(L, 0.88), width: 0.65)
            return [first, second] + point + again
        case 7: // Short and heavy, with the brush.
            let h = s * span(0.03, 0.07)
            return [curve([a, at(0.5, h), at(0.97, 0)], width: 2.3, nib: .brush)] + head(b, from: at(0.6, h * 0.6), size: headSize(L, 1.35), spread: 0.62, width: 2.1, nib: .brush)
        case 8: // Thin and long, a small head.
            let h = s * span(0.05, 0.08)
            return [curve([a, at(0.35, h), at(0.75, h * 0.7), b], width: 0.5, lift: 0.9)] + head(b, from: at(0.8, h * 0.6), size: headSize(L, 0.62), spread: 0.42, width: 0.55)
        case 9: // A flash.
            let h = s * span(0.1, 0.14)
            return [curve(corners([a, at(0.42, h), at(0.5, -h), b]), tremble: 0.7, lift: 0.8)] + head(b, from: at(0.5, -h), size: headSize(L))
        case 10: // Starts the other way and turns back.
            let h = s * span(0.3, 0.36)
            return [curve([a, at(-0.12, h * 0.42), at(-0.02, h * 0.95), at(0.4, h), at(0.8, h * 0.55), b], lift: 0.8)] + head(b, from: at(0.86, h * 0.42), size: headSize(L), joined: true)
        case 11: // A head scribbled full.
            let h = s * span(0.02, 0.05), size = headSize(L, 1.1), stop = 1 - size * 0.8 / L
            var fill: [CGPoint] = []
            for i in 0...9 {
                let t = CGFloat(i) / 9, half = (1 - t) * 0.5 * size / L * span(0.85, 1.1)
                fill.append(at(stop + (1 - stop) * t, half * (i.isMultiple(of: 2) ? 1 : -1)))
            }
            return [curve([a, at(0.5, h), at(stop, 0)], lift: 0.9), curve(corners(fill), width: 1.05, tremble: 0.4, lift: 0.8)] + head(b, from: at(stop, 0), size: size * 0.98, spread: 0.5, width: 0.8)
        case 12: // In dashes.
            let h = s * span(0.07, 0.12), dashes = max(3, min(6, Int(L / (w * 7))))
            var strokes: [Stroke] = []
            func bow(_ t: CGFloat) -> CGPoint { at(t, h * 4 * t * (1 - t)) }
            for i in 0..<dashes {
                let t0 = (CGFloat(i) + span(0, 0.08)) / CGFloat(dashes), t1 = i == dashes - 1 ? 1 : (CGFloat(i) + span(0.6, 0.72)) / CGFloat(dashes)
                strokes.append(curve([bow(t0), bow((t0 + t1) / 2), bow(t1)], tremble: 0.5, lift: 0.7))
            }
            return strokes + head(b, from: bow(0.85), size: headSize(L))
        default: // Out of a coil.
            var way: [CGPoint] = []
            let r = min(0.13, w * 7 / L) * span(0.9, 1.1)
            for i in 0...22 {
                let t = CGFloat(i) / 22, angle = t * 2.35 * 2 * .pi, radius = r * (0.25 + 0.75 * t)
                way.append(at(0.08 + radius * sin(angle) + t * 0.05, s * (r - radius * cos(angle))))
            }
            return [curve(way + [at(0.6, -s * 0.05), b], width: 0.9, tremble: 0.7, lift: 0.8)] + head(b, from: at(0.7, -s * 0.045), size: headSize(L, 0.95), joined: true)
        }
    }

    /// The same points with their corners kept: a smooth curve would round them.
    func corners(_ points: [CGPoint]) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var result = [points[0]]
        for i in 1..<(points.count - 1) {
            let p = points[i], a = points[i - 1], b = points[i + 1]
            func near(_ q: CGPoint) -> CGPoint { let t: CGFloat = 0.06; return CGPoint(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t) }
            result += [near(a), near(b)]
        }
        return result + [points[points.count - 1]]
    }

    // MARK: Lines under or beside

    func underline(_ variant: Int, from a: CGPoint, to b: CGPoint) -> [Stroke] {
        let at = Along(a, b), L = at.length, s = sign()
        /// Loops or waves: `turns` along the line, `r` high.
        func run(_ turns: Int, _ r: CGFloat, _ shape: (CGFloat) -> CGPoint) -> [CGPoint] {
            let n = turns * 10
            return (0...n).map { i in
                let t = CGFloat(i) / CGFloat(n), p = shape(t * CGFloat(turns) * 2 * .pi)
                return at(r + (1 - 2 * r) * t + p.x * r, p.y * r)
            }
        }
        let turns = max(4, min(12, Int(L / (w * 7)))), step = 1 / CGFloat(turns)
        switch variant {
        case 0: return [line(a, b, bow: s * span(0.005, 0.02))]
        case 1:
            let off = w * span(2, 2.8) / L
            return [line(a, b, bow: s * 0.012), line(at(span(0.02, 0.08), off), at(span(0.86, 0.98), off * span(0.9, 1.2)), bow: -s * 0.01, width: 0.85)]
        case 2: // There and back, without lifting.
            let off = w * span(1.6, 2.3) / L
            return [curve([a, at(0.5, -off * 0.2), at(0.985, 0), at(1.0, off * 0.5), at(0.96, off), at(0.5, off * 1.3), at(0.1, off * 1.6)], tremble: 0.8)]
        case 3: return [curve(run(turns, step * 0.42) { CGPoint(x: 0, y: sin($0)) }, tremble: 0.6)]
        case 4: // "uuu"
            return [curve(run(turns, step * 0.62) { CGPoint(x: 0.5 * sin($0), y: cos($0) + 0.25 * cos(2 * $0)) }, width: 0.9, tremble: 0.5)]
        case 5: // Open curls.
            return [curve(run(max(turns * 2 / 3, 3), step * 1.05) { CGPoint(x: -0.85 * sin($0), y: -cos($0)) }, width: 0.85, tremble: 0.5)]
        case 6:
            let n = turns * 2
            return [curve(corners((0...n).map { at(CGFloat($0) / CGFloat(n), ($0.isMultiple(of: 2) ? 0.5 : -0.5) * step * span(0.8, 1.15)) }), width: 0.9, tremble: 0.4)]
        default: return [line(a, b, bow: s * span(0.005, 0.02), width: 2.6, nib: .brush)]
        }
    }

    // MARK: Rectangles

    func frame(_ variant: Int, _ r: CGRect) -> [Stroke] {
        let side = min(r.width, r.height), over = side * 0.05
        let tl = CGPoint(x: r.minX, y: r.minY), tr = CGPoint(x: r.maxX, y: r.minY), br = CGPoint(x: r.maxX, y: r.maxY), bl = CGPoint(x: r.minX, y: r.maxY)
        /// A side, a little past its corners.
        func edge(_ a: CGPoint, _ b: CGPoint, _ k: CGFloat, _ nib: BristleInk.Nib, from: CGFloat = 0, to: CGFloat = 1) -> Stroke {
            let length = max(hypot(b.x - a.x, b.y - a.y), 1e-6), ux = (b.x - a.x) / length, uy = (b.y - a.y) / length
            let j = side * 0.008
            let start = length * from - span(0.2, 1.1) * over, end = length * to + span(0.2, 1.3) * over
            return line(CGPoint(x: a.x + ux * start + span(-j, j), y: a.y + uy * start + span(-j, j)),
                             CGPoint(x: a.x + ux * end + span(-j, j), y: a.y + uy * end + span(-j, j)), bow: span(-0.006, 0.006), width: k, nib: nib, lift: 0.5)
        }
        /// An L at a corner: its two arms along the sides, `reach` of each.
        func corner(_ c: CGPoint, _ h: CGPoint, _ v: CGPoint, _ k: CGFloat, _ nib: BristleInk.Nib, reach: ClosedRange<CGFloat>) -> [Stroke] {
            [edge(c, h, k, nib, to: span(reach.lowerBound, reach.upperBound)), edge(c, v, k, nib, to: span(reach.lowerBound, reach.upperBound))]
        }
        switch variant {
        case 0: // One go round.
            let j = side * 0.012
            func p(_ c: CGPoint) -> CGPoint { CGPoint(x: c.x + span(-j, j), y: c.y + span(-j, j)) }
            let start = CGPoint(x: r.minX + r.width * span(0.01, 0.05), y: r.minY + span(-j, j))
            let way = [start, p(tr), p(br), p(bl), CGPoint(x: r.minX + span(-j, j), y: r.minY - over * span(0.3, 1.2))]
            return [curve(corners(way), tremble: 0.7, lift: 0.5)]
        case 1: return [edge(tl, tr, 1, .pencil), edge(tr, br, 0.95, .pencil), edge(br, bl, 1.05, .pencil), edge(bl, tl, 1, .pencil)]
        case 2: return [edge(tl, tr, 2.2, .brush), edge(tr, br, 2, .brush), edge(bl, br, 2.3, .brush), edge(tl, bl, 2, .brush)]
        case 3: return corner(tl, tr, bl, 1, .pencil, reach: 0.4...0.75) + corner(br, bl, tr, 1, .pencil, reach: 0.3...0.6)
        case 4: return corner(tr, tl, br, 1, .pencil, reach: 0.4...0.75) + corner(bl, br, tl, 1, .pencil, reach: 0.3...0.6)
        case 5: return corner(tl, tr, bl, 2.2, .brush, reach: 0.32...0.6) + corner(br, bl, tr, 2.2, .brush, reach: 0.3...0.55)
        case 6: return corner(tr, tl, br, 2.2, .brush, reach: 0.32...0.6) + corner(bl, br, tl, 2.2, .brush, reach: 0.3...0.55)
        case 7: // The four corners, as a viewfinder's frame lines.
            return corner(tl, tr, bl, 1, .pencil, reach: 0.12...0.18) + corner(tr, tl, br, 1, .pencil, reach: 0.12...0.18)
                + corner(br, bl, tr, 1, .pencil, reach: 0.12...0.18) + corner(bl, br, tl, 1, .pencil, reach: 0.12...0.18)
        default: // Gone round twice.
            let inner = r.insetBy(dx: w * 0.9, dy: w * 0.9)
            return frame(0, r) + frame(0, inner)
        }
    }

    // MARK: Rings

    /// `turns` round an ellipse filling `r`, squarer than one by `square`, drifting in or out.
    func round(_ r: CGRect, turns: CGFloat, drift: CGFloat = 0.06, square: CGFloat = 2.2, wander: CGFloat = 0.02, width k: CGFloat = 1, nib: BristleInk.Nib = .pencil) -> Stroke {
        let start = -CGFloat.pi / 2 + span(-0.8, 0.4), n = max(Int(turns * 60), 40), way = drift * sign()
        let f = span(0.6, 0.85), p = span(0, 6.28), q = span(0, 6.28), tilt = span(-0.06, 0.06)
        let points = (0...n).map { i -> CGPoint in
            let t = CGFloat(i) / CGFloat(n), angle = start + turns * 2 * .pi * t
            let radius = 1 + way * (t - 0.5) + wander * sin(2 * angle + p) + wander * 1.6 * sin(f * angle + q)
            let c = cos(angle), s = sin(angle), e = 2 / square
            let x = r.width / 2 * radius * (c < 0 ? -1 : 1) * pow(abs(c), e), y = r.height / 2 * radius * (s < 0 ? -1 : 1) * pow(abs(s), e)
            return CGPoint(x: r.midX + x * cos(tilt) - y * sin(tilt), y: r.midY + x * sin(tilt) + y * cos(tilt))
        }
        return pressed(points, width: k, nib: nib, tremble: 0.5)
    }

    func ring(_ variant: Int, _ r: CGRect) -> [Stroke] {
        switch variant {
        case 0: return [round(r, turns: span(1.04, 1.12))]
        case 1: return [round(r, turns: span(2.05, 2.2), drift: 0.09, wander: 0.03, width: 0.85)]
        case 2: // Two open ellipses that cross.
            return [round(r, turns: 1.03, drift: 0.02, square: 2, wander: 0.015, width: 0.8), round(r.insetBy(dx: r.width * 0.015, dy: r.height * 0.05).offsetBy(dx: r.width * span(-0.02, 0.02), dy: 0), turns: 1.05, drift: 0.04, square: 2, wander: 0.03, width: 0.75)]
        case 3: // Round and round.
            return [round(r.insetBy(dx: r.width * 0.06, dy: r.height * 0.06), turns: span(6, 7), drift: 0.12, square: 2, wander: 0.07, width: 0.55)]
        case 4: // Ringed and crossed out.
            let inner = r.insetBy(dx: r.width * 0.22, dy: r.height * 0.22)
            return [round(r, turns: span(1.04, 1.1))] + cross(0, inner)
        case 5: return [round(r, turns: span(1.02, 1.08), drift: 0.04, width: 2.2, nib: .brush)]
        default: // Left open.
            return [round(r, turns: span(0.8, 0.86), drift: 0.1)]
        }
    }

    // MARK: Crosses

    func cross(_ variant: Int, _ r: CGRect) -> [Stroke] {
        let j = min(r.width, r.height) * 0.05
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: r.minX + r.width * x + span(-j, j), y: r.minY + r.height * y + span(-j, j))
        }
        switch variant {
        case 0: return [line(p(0, 0), p(1, 1), bow: span(-0.04, 0.04)), line(p(1, 0), p(0, 1), bow: span(-0.04, 0.04), width: 0.95)]
        case 1: return [line(p(0, 0), p(1, 1), bow: span(-0.03, 0.03), width: 2.4, nib: .brush), line(p(1, 0), p(0, 1), bow: span(-0.03, 0.03), width: 2.3, nib: .brush)]
        case 2: // Each stroke traced again.
            var strokes: [Stroke] = []
            for (a, b) in [((0.0, 0.0), (1.0, 1.0)), ((1.0, 0.0), (0.0, 1.0))] {
                for _ in 0..<2 { strokes.append(line(p(a.0, a.1), p(b.0, b.1), bow: span(-0.03, 0.03), width: 0.7)) }
            }
            return strokes
        case 3: // Struck out: the hand goes back and forth over it, then away.
            return [curve([p(0.12, 0.42), p(0.92, 0.06), p(0.95, 0.1), p(0.02, 0.72), p(0.05, 0.76), p(0.72, 0.32), p(0.74, 0.36), p(0.3, 0.72)], tremble: 0.6),
                    curve([p(0.34, 0.02), p(0.56, 0.42), p(0.82, 0.8), p(0.7, 0.99), p(0.42, 0.92), p(0.62, 0.62), p(0.95, 0.38)], tremble: 0.6)]
        case 4: // In one go, a loop at the turn.
            return [curve([p(0, 0), p(0.5, 0.5), p(0.98, 0.94), p(1.08, 0.72), p(1, 0.1), p(0.5, 0.5), p(0, 1)], width: 0.95, tremble: 0.6)]
        default: // A single slash.
            return [line(p(0.04, 0.96), p(0.96, 0.04), bow: span(-0.03, 0.03), width: 1.1)]
        }
    }

    // MARK: Scribbles

    func scribble(_ variant: Int, _ r: CGRect) -> [Stroke] {
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
        /// Back and forth along one way, moving along the other.
        func hatch(_ lines: Int, upright: Bool, slant: CGFloat, loose: CGFloat, round: Bool) -> [CGPoint] {
            var way: [CGPoint] = []
            for i in 0...lines {
                let t = CGFloat(i) / CGFloat(lines), far: CGFloat = i.isMultiple(of: 2) ? 0 : 1
                // Fuller in the middle, as a hand fills a shape.
                let full = 0.5 + 0.5 * sqrt(max(1 - pow(2 * t - 1, 4), 0))
                let u = 0.5 + (far - 0.5) * full * span(1 - loose, 1), v = t + (far - 0.5) * slant
                way.append(upright ? p(min(max(v, 0), 1), u) : p(u, min(max(v, 0), 1)))
            }
            return round ? way : corners(way)
        }
        switch variant {
        case 0: // Slanting curls.
            let n = 80, turns = span(6, 7.5)
            let way = (0...n).map { i -> CGPoint in
                let t = CGFloat(i) / CGFloat(n), a = t * turns * 2 * .pi
                let x = 0.14 + 0.72 * t + 0.14 * cos(a), y = 0.5 - 0.42 * sin(a) * (0.75 + 0.25 * sin(t * 9)) - 0.1 * cos(a)
                return p(x, min(max(y, 0), 1))
            }
            return [curve(way, width: 0.75, tremble: 0.6)]
        case 1: return [curve(hatch(15, upright: true, slant: 0.09, loose: 0.3, round: true), width: 0.65, tremble: 0.5)]
        case 2: return [curve(hatch(13, upright: false, slant: 0.1, loose: 0.18, round: true), width: 0.7, tremble: 0.5)]
        case 3: // A tangle.
            var way: [CGPoint] = []
            var angle = span(0, 6.28)
            for _ in 0..<46 { angle += span(1.9, 3.3); let radius = span(0.24, 0.5); way.append(p(0.5 + cos(angle) * radius, 0.5 + sin(angle) * radius)) }
            return [curve(way, width: 0.5, tremble: 0.4)]
        case 4: // Flat ellipses, one on another.
            let n = 110, turns = span(7, 8.5)
            let way = (0...n).map { i -> CGPoint in
                let t = CGFloat(i) / CGFloat(n), a = t * turns * 2 * .pi
                return p(0.5 + 0.5 * cos(a) * (0.9 + 0.1 * sin(a * 0.37)), 0.13 + 0.74 * t + 0.13 * sin(a))
            }
            return [curve(way, width: 0.6, tremble: 0.5)]
        case 5: // Hatched one way, then the other.
            return [curve(hatch(17, upright: false, slant: 0.16, loose: 0.12, round: false), width: 0.6, tremble: 0.4),
                    curve(hatch(15, upright: true, slant: 0.12, loose: 0.2, round: false), width: 0.55, tremble: 0.4)]
        case 6: // Filled in, with the brush.
            return [curve(hatch(max(5, min(14, Int(r.height / (w * 1.5)))), upright: false, slant: 0.06, loose: 0.14, round: true), width: 2.3, nib: .brush, tremble: 0.5)]
        case 7: // Filled in slanting strokes.
            return [curve(hatch(max(6, min(16, Int(r.width / (w * 1.6)))), upright: true, slant: 0.22, loose: 0.12, round: true), width: 2, nib: .brush, tremble: 0.5)]
        default: // A ball of thread.
            let n = 260, turns: CGFloat = 13, f = span(0.27, 0.36)
            let way = (0...n).map { i -> CGPoint in
                let a = CGFloat(i) / CGFloat(n) * turns * 2 * .pi, radius = 0.33 + 0.15 * sin(a * f) + 0.03 * sin(a * 2.7)
                return p(0.5 + cos(a) * radius + 0.05 * sin(a * 0.21), 0.5 + sin(a) * radius + 0.05 * cos(a * 0.17))
            }
            return [curve(way, width: 0.5, tremble: 0.4)]
        }
    }

    // MARK: Blocks of dry brush

    func block(_ variant: Int, _ r: CGRect) -> [Stroke] {
        /// Bands of the brush across the box: where each starts, ends and lies, as shares of it.
        func bands(_ list: [(CGFloat, CGFloat, CGFloat, CGFloat)]) -> [Stroke] {
            list.map { x0, x1, y, thick in
                let j: CGFloat = 0.02
                let a = CGPoint(x: r.minX + r.width * (x0 + span(-j, j)), y: r.minY + r.height * (y + span(-j, j)))
                let b = CGPoint(x: r.minX + r.width * (x1 + span(-j, j)), y: r.minY + r.height * (y + span(-j, j)))
                var band = line(a, b, bow: span(-0.006, 0.006), width: r.height * thick / w, nib: .brush)
                // The grain is the paper's: the same whatever the band's width.
                band.grain = max(r.height / 72, w * 0.12)
                return band
            }
        }
        switch variant {
        case 0: return bands([(0, 0.98, 0.3, 0.56), (0.02, 1, 0.7, 0.56)])
        case 1: return bands([(0, 0.9, 0.24, 0.42), (0.08, 1, 0.66, 0.6)])
        case 2: return bands([(0.2, 0.9, 0.17, 0.32), (0, 1, 0.5, 0.42), (0.12, 0.72, 0.83, 0.3)])
        case 3: return bands([(0.02, 0.66, 0.2, 0.34), (0.05, 1, 0.52, 0.4), (0, 0.8, 0.82, 0.32)])
        case 4: // Fast thin passes.
            var list: [(CGFloat, CGFloat, CGFloat, CGFloat)] = []
            for i in 0..<7 { list.append((span(0, 0.16), span(0.82, 1), (CGFloat(i) + 0.5) / 7, span(0.11, 0.17))) }
            return bands(list)
        case 5: return bands([(0.18, 0.8, 0.1, 0.2), (0.09, 0.9, 0.3, 0.2), (0, 1, 0.5, 0.2), (0.09, 0.9, 0.7, 0.2), (0.18, 0.8, 0.9, 0.2)])
        default: return bands([(0.02, 1, 0.16, 0.3), (0, 0.94, 0.4, 0.34), (0.05, 0.98, 0.64, 0.34), (0.1, 0.86, 0.86, 0.26)])
        }
    }

    // MARK: Stars and signs

    func star(_ variant: Int, _ r: CGRect) -> [Stroke] {
        func at(_ angle: CGFloat, _ radius: CGFloat) -> CGPoint { CGPoint(x: r.midX + cos(angle) * radius * r.width / 2, y: r.midY + sin(angle) * radius * r.height / 2) }
        switch variant {
        case 0: // A burst's outline.
            let points = 9
            var way: [CGPoint] = []
            for i in 0...(points * 2) {
                let angle = CGFloat(i) / CGFloat(points * 2) * 2 * .pi - 1.4 + span(-0.05, 0.05)
                way.append(at(angle, i.isMultiple(of: 2) ? span(0.82, 1) : span(0.42, 0.52)))
            }
            way[way.count - 1] = way[0]
            return [curve(corners(way), width: 0.9, tremble: 0.4)]
        case 1: // Strokes through the middle.
            var strokes: [Stroke] = []
            for i in 0..<7 {
                let angle = CGFloat(i) / 7 * .pi + span(-0.12, 0.12), other = angle + .pi + span(-0.12, 0.12)
                strokes.append(line(at(angle, span(0.75, 1)), at(other, span(0.75, 1)), bow: span(-0.03, 0.03), width: 0.75))
            }
            return strokes
        case 2: // An asterisk.
            var strokes: [Stroke] = []
            for i in 0..<3 {
                let angle = CGFloat(i) / 3 * .pi + 0.5 + span(-0.06, 0.06)
                strokes.append(line(at(angle, 0.95), at(angle + .pi, 0.95), bow: span(-0.02, 0.02), width: 1.05))
            }
            return strokes
        case 3: // A hash.
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: r.minX + r.width * x, y: r.minY + r.height * y) }
            return [line(p(0.42, 0), p(0.24, 1), bow: 0.01, width: 1.1), line(p(0.78, 0.02), p(0.6, 0.98), bow: -0.01, width: 1.1),
                    line(p(0.02, 0.36), p(1, 0.28), bow: 0.01, width: 1.1), line(p(0, 0.72), p(0.96, 0.64), bow: 0.01, width: 1.1)]
        case 4: // A star of five, without lifting.
            let order = [0, 2, 4, 1, 3, 0]
            return [curve(corners(order.map { at(CGFloat($0) / 5 * 2 * .pi - .pi / 2 + span(-0.04, 0.04), span(0.94, 1.04)) }), tremble: 0.5)]
        default: // An arc gone over again and again.
            var strokes: [Stroke] = []
            for i in 0..<4 {
                let radius = 1 - CGFloat(i) * 0.14 + span(-0.03, 0.03), shift = CGFloat(i) * w * 0.3
                var way: [CGPoint] = []
                for k in 0...8 {
                    let angle: CGFloat = .pi + CGFloat(k) / 8 * .pi * span(0.98, 1.02)
                    way.append(CGPoint(x: r.midX + cos(angle) * radius * r.width / 2 + shift, y: r.maxY + sin(angle) * radius * r.height * 0.96))
                }
                strokes.append(curve(way, width: 0.95, tremble: 0.5))
            }
            return strokes
        }
    }
}
