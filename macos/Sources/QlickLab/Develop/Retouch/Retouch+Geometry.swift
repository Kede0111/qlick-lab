// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// Lengths and shapes on the frame, and what a point falls on: a mask, its handles, its grips.
extension Retouch {
    /// The frame's width and height over its long side: what turns fractions into lengths.
    var aspect: CGSize {
        let size = model?.imageSize ?? .zero
        let long = max(size.width, size.height)
        return long > 0 ? CGSize(width: size.width / long, height: size.height / long) : CGSize(width: 1, height: 1)
    }
    /// The distance between two points, in long sides.
    func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot((a.x - b.x) * aspect.width, (a.y - b.y) * aspect.height)
    }
    /// A screen distance, in long sides: how near a click must be.
    func onScreen(_ points: CGFloat) -> Double {
        let long = max(model?.imageSize.width ?? 1, model?.imageSize.height ?? 1, 1)
        let magnification = model?.canvasScale.view?.magnification ?? 1
        return Double(points / max(magnification, 0.001) / long)
    }
    /// A point `length` long sides from `centre` at `angle` (radians, clockwise on screen).
    func offset(_ centre: CGPoint, _ length: Double, _ angle: Double) -> CGPoint {
        CGPoint(x: centre.x + cos(angle) * length / aspect.width, y: centre.y + sin(angle) * length / aspect.height)
    }
    func ring(_ centre: CGPoint, _ radius: Double, count: Int = 48) -> [CGPoint] {
        (0..<count).map { offset(centre, radius, Double($0) / Double(count) * 2 * .pi) }
    }
    func ellipse(_ mask: LabMask) -> [CGPoint] {
        guard let centre = mask.point.first else { return [] }
        let theta = mask.angle * .pi / 180
        return (0..<64).map { i in
            let t = Double(i) / 64 * 2 * .pi
            let (u, v) = (cos(t) * mask.radii[0], sin(t) * mask.radii[1])
            let (dx, dy) = (u * cos(theta) - v * sin(theta), u * sin(theta) + v * cos(theta))
            return CGPoint(x: centre.x + dx / aspect.width, y: centre.y + dy / aspect.height)
        }
    }
    /// The wand's four edge handles: along its first axis, its second, then the opposite ones.
    private func axes(_ mask: LabMask) -> [CGPoint] {
        guard let centre = mask.point.first else { return [] }
        let theta = mask.angle * .pi / 180
        return [offset(centre, mask.radii[0], theta), offset(centre, mask.radii[1], theta + .pi / 2),
                offset(centre, -mask.radii[0], theta), offset(centre, -mask.radii[1], theta + .pi / 2)]
    }
    /// The card's curve as the engine cuts it (`dodge_burn::smooth_closed`).
    static func smoothClosed(_ points: [CGPoint]) -> [CGPoint] {
        let n = points.count
        guard n >= 3 else { return points }
        var out: [CGPoint] = []
        for i in 0..<n {
            let (p0, p1, p2, p3) = (points[(i + n - 1) % n], points[i], points[(i + 1) % n], points[(i + 2) % n])
            for s in 0..<12 {
                let t = CGFloat(s) / 12, t2 = t * t, t3 = t2 * t
                func at(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
                }
                out.append(CGPoint(x: at(p0.x, p1.x, p2.x, p3.x), y: at(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        return out
    }
    private static func inside(_ polygon: [CGPoint], _ p: CGPoint) -> Bool {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let (a, b) = (polygon[i], polygon[j])
            if (a.y > p.y) != (b.y > p.y), p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x { inside.toggle() }
            j = i
        }
        return inside
    }
    func segmentDistance(_ a: CGPoint, _ b: CGPoint, _ p: CGPoint) -> Double {
        let (ax, ay, bx, by) = (a.x * aspect.width, a.y * aspect.height, b.x * aspect.width, b.y * aspect.height)
        let (px, py) = (p.x * aspect.width, p.y * aspect.height)
        let (dx, dy) = (bx - ax, by - ay)
        let length2 = dx * dx + dy * dy
        let t = length2 > 0 ? min(max(((px - ax) * dx + (py - ay) * dy) / length2, 0), 1) : 0
        return hypot(ax + t * dx - px, ay + t * dy - py)
    }

    /// ⇧: `p` from `from` on the nearest eighth of a turn, on screen.
    func snapped(_ p: CGPoint, from: CGPoint) -> CGPoint {
        let (dx, dy) = ((p.x - from.x) * aspect.width, (p.y - from.y) * aspect.height)
        let length = hypot(dx, dy)
        guard length > 0 else { return p }
        let step = Double.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        let along = dx * cos(angle) + dy * sin(angle)
        return offset(from, along, angle)
    }
    /// ⇧ while moving: across or up and down only.
    func level(_ dx: Double, _ dy: Double) -> (Double, Double) {
        abs(dx * aspect.width) >= abs(dy * aspect.height) ? (dx, 0) : (0, dy)
    }

    /// Where a click falls on a gradient: one of its end lines, or between them.
    enum GradientPart { case end(Int), centre, body }
    private func gradientPart(_ mask: LabMask, _ p: CGPoint, generous: Bool) -> GradientPart? {
        guard mask.kind == .gradient, mask.point.count == 2 else { return nil }
        let (a, b) = (mask.point[0], mask.point[1])
        let (ux, uy) = ((b.x - a.x) * aspect.width, (b.y - a.y) * aspect.height)
        let length = hypot(ux, uy)
        guard length > 0 else { return nil }
        let (px, py) = ((p.x - a.x) * aspect.width, (p.y - a.y) * aspect.height)
        let along = (px * ux + py * uy) / length
        let across = abs(-px * uy + py * ux) / length
        let near = onScreen(generous ? 12 : 8)
        guard across <= gradientReach + near else { return nil }
        if abs(along) < near { return .end(0) }
        if abs(along - length) < near { return .end(1) }
        if abs(along - length / 2) < near * 1.5, distance(CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), p) > onScreen(14) { return .centre }
        // Between the lines: the chosen gradient anywhere, another near its middle line.
        if along > 0, along < length, generous || across < near * 1.5 { return .body }
        return nil
    }

    // MARK: Grips

    /// What a press on the chosen mask does there.
    enum Grip: Equatable { case handle(Int), rotate, feather, scale, gradientEnd(Int), body }

    /// The middle of a mask's points, for turning and growing it.
    /// A mask's pin: where it is chosen and carried from, all a mask not chosen shows.
    func pin(_ mask: LabMask) -> CGPoint? {
        switch mask.kind {
        case .wand, .gradient: return middle(mask)
        case .card:
            let p = mask.point
            guard !p.isEmpty else { return nil }
            return CGPoint(x: p.map(\.x).reduce(0, +) / Double(p.count), y: p.map(\.y).reduce(0, +) / Double(p.count))
        case .hand: return mask.strokePoints.first?.first
        case .edges: return nil
        }
    }

    func middle(_ mask: LabMask) -> CGPoint {
        switch mask.kind {
        case .wand: return mask.point.first ?? .zero
        case .gradient where mask.point.count == 2:
            return CGPoint(x: (mask.point[0].x + mask.point[1].x) / 2, y: (mask.point[0].y + mask.point[1].y) / 2)
        default:
            let box = cardBox(mask)
            return CGPoint(x: box.midX, y: box.midY)
        }
    }
    /// A card's points' box, in frame fractions.
    private func cardBox(_ mask: LabMask) -> CGRect {
        let points = mask.point
        guard let first = points.first else { return .zero }
        var box = CGRect(origin: first, size: .zero)
        for p in points.dropFirst() { box = box.union(CGRect(origin: p, size: .zero)) }
        return box
    }
    func cardCorners(_ mask: LabMask) -> [CGPoint] {
        let box = cardBox(mask)
        return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
    }
    /// A wand's softness ring: as far out as its edge fades.
    func featherReach(_ mask: LabMask) -> Double { max(mask.height * 2, onScreen(8)) }
    func featherHandle(_ mask: LabMask) -> CGPoint? {
        guard mask.kind == .wand, let centre = mask.point.first else { return nil }
        return offset(centre, mask.radii[1] + featherReach(mask), mask.angle * .pi / 180 - .pi / 2)
    }
    /// How far `p` lies outside the wand's edge, in long sides (negative inside).
    private func outsideWand(_ mask: LabMask, _ p: CGPoint) -> Double {
        guard let centre = mask.point.first else { return .infinity }
        let theta = mask.angle * .pi / 180
        let (dx, dy) = ((p.x - centre.x) * aspect.width, (p.y - centre.y) * aspect.height)
        let (u, v) = (dx * cos(theta) + dy * sin(theta), -dx * sin(theta) + dy * cos(theta))
        let length = hypot(u, v)
        guard length > 0 else { return -min(mask.radii[0], mask.radii[1]) }
        let (c, s) = (u / length, v / length)
        let edge = 1 / max(((c * c) / max(mask.radii[0] * mask.radii[0], 1e-12) + (s * s) / max(mask.radii[1] * mask.radii[1], 1e-12)).squareRoot(), 1e-9)
        return length - edge
    }
    /// How far `p` lies from a card's outline (0 inside counts as inside).
    private func outsideCard(_ mask: LabMask, _ p: CGPoint) -> Double {
        let outline = Self.smoothClosed(mask.point)
        guard outline.count >= 3 else { return .infinity }
        if Self.inside(outline, p) { return 0 }
        return zip(outline, outline.dropFirst() + [outline[0]]).map { segmentDistance($0, $1, p) }.min() ?? .infinity
    }

    func grip(_ mask: LabMask, _ p: CGPoint) -> Grip? {
        let reach = onScreen(11)
        if let h = handles(mask).firstIndex(where: { distance($0, p) < reach }) { return .handle(h) }
        switch mask.kind {
        case .wand:
            if let f = featherHandle(mask), distance(f, p) < reach { return .feather }
            let out = outsideWand(mask, p)
            // On its outline, taken anywhere: the wand grows or shrinks about its middle.
            // A little further out, it turns.
            if abs(out) < onScreen(6) { return .scale }
            if out > 0, out < onScreen(24) { return .rotate }
            if out <= 0 { return .body }
        case .card:
            if cardCorners(mask).contains(where: { distance($0, p) < reach }) { return .scale }
            let out = outsideCard(mask, p)
            if out == 0 { return .body }
            if out < onScreen(18) { return .rotate }
        case .gradient:
            switch gradientPart(mask, p, generous: true) {
            case .end(let h): return .gradientEnd(h)
            case .centre: return .rotate
            case .body: return .body
            case nil: return nil
            }
        case .hand:
            return covers(mask, p) ? .body : nil
        case .edges:
            return nil
        }
        return nil
    }

    // MARK: Hits

    /// The handles of a mask, in the order `Drag.handle` counts them.
    func handles(_ mask: LabMask) -> [CGPoint] {
        switch mask.kind {
        case .card: mask.point
        case .gradient: mask.point.count == 2 ? [middle(mask)] : []
        case .wand: Array(mask.point.prefix(1)) + axes(mask)
        case .hand, .edges: []
        }
    }
    /// Whether `p` is on the mask itself.
    func covers(_ mask: LabMask, _ p: CGPoint) -> Bool {
        switch mask.kind {
        case .card: return Self.inside(Self.smoothClosed(mask.point), p)
        case .wand: return Self.inside(ellipse(mask), p)
        case .gradient: return gradientPart(mask, p, generous: false) != nil
        case .hand:
            return mask.strokePoints.enumerated().contains { j, stroke in
                let r = mask.strokeWidth(j)
                return stroke.count == 1 ? distance(stroke[0], p) < r
                    : zip(stroke, stroke.dropFirst()).contains { segmentDistance($0, $1, p) < r }
            }
        case .edges:
            let corners = mask.point
            guard corners.count == 4, Self.inside(corners, p) else { return false }
            return (0..<4).contains { segmentDistance(corners[$0], corners[($0 + 1) % 4], p) < mask.radius }
        }
    }
}
