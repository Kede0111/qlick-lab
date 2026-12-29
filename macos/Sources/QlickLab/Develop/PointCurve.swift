// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// Where a curve works: on a lab's scan, on the scene before the film, or on the finished picture.
enum CurvePlace: String, CaseIterable, Sendable {
    case scan = "reprint", scene = "prep", print = "post"

    /// Its curves' parameters.
    var paths: [String] { PointCurve.allCases.map { $0.path(self) } }
    /// Those of a photograph a film develops.
    static let film: [String] = scene.paths + print.paths
}

/// The curves drawn through points: all three channels together, then each one's own. Points in and out, 0 to 1, as the
/// engine reads them (`curves.rs`), which draws the same smooth line through them. On the scene the scale is the tone
/// graph's: six stops either side of mid-grey.
enum PointCurve: String, CaseIterable, Sendable {
    case all = "RGB", red = "R", green = "G", blue = "B"

    func path(_ place: CurvePlace) -> String {
        switch self {
        case .all: "\(place.rawValue).curve"
        case .red: "\(place.rawValue).curve_red"
        case .green: "\(place.rawValue).curve_green"
        case .blue: "\(place.rawValue).curve_blue"
        }
    }
    var name: String {
        switch self {
        case .all: "All channels"
        case .red: "Red"
        case .green: "Green"
        case .blue: "Blue"
        }
    }
    var color: Color {
        switch self {
        case .all: Theme.paper
        case .red: Color(red: 0.93, green: 0.36, blue: 0.33)
        case .green: Color(red: 0.42, green: 0.76, blue: 0.45)
        case .blue: Color(red: 0.38, green: 0.6, blue: 0.96)
        }
    }

    static let straight: JSONValue = value([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)])
    static let most = 16
    /// How near two points come, in the picture's tones.
    static let gap = 0.01

    static func points(_ value: JSONValue) -> [CGPoint] {
        let points = value.array.map { CGPoint(x: $0["0"].double, y: $0["1"].double) }
        return points.count >= 2 ? points : [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)]
    }
    static func value(_ points: [CGPoint]) -> JSONValue {
        // Four decimals: a point is finer than any screen, and the sidecar stays short.
        func short(_ v: CGFloat) -> JSONValue { .number((Double(v) * 10_000).rounded() / 10_000) }
        return .array(points.map { .array([short($0.x), short($0.y)]) })
    }

    /// `points` with a new one at `point`, and its place; nil where there's no room for it.
    static func adding(_ point: CGPoint, to points: [CGPoint]) -> (points: [CGPoint], index: Int)? {
        guard points.count < most, points.allSatisfy({ abs($0.x - point.x) >= gap }) else { return nil }
        let index = points.firstIndex { $0.x > point.x } ?? points.count
        var next = points
        next.insert(point, at: index)
        return (next, index)
    }

    /// `points` with the one at `index` moved to `point`, between its neighbours and inside the graph.
    static func moving(_ index: Int, to point: CGPoint, in points: [CGPoint]) -> [CGPoint] {
        guard points.indices.contains(index) else { return points }
        let low = index > 0 ? points[index - 1].x + gap : 0
        let high = index < points.count - 1 ? points[index + 1].x - gap : 1
        var next = points
        next[index] = CGPoint(x: min(max(point.x, low), max(low, high)), y: min(max(point.y, 0), 1))
        return next
    }

    /// The smooth line through the points at `x`, flat past its ends: a monotone cubic (Fritsch and Carlson), so it
    /// never swings past a point.
    static func evaluate(_ points: [CGPoint], at x: Double) -> Double {
        guard let first = points.first, let last = points.last, points.count >= 2 else { return x }
        if x <= first.x { return first.y }
        if x >= last.x { return last.y }
        let slopes = tangents(points)
        let i = (points.firstIndex { $0.x > x } ?? points.count - 1) - 1
        let (a, b) = (points[i], points[i + 1])
        let h = b.x - a.x, t = (x - a.x) / h
        let t2 = t * t, t3 = t2 * t
        let y = (2 * t3 - 3 * t2 + 1) * a.y + (t3 - 2 * t2 + t) * h * slopes[i] + (3 * t2 - 2 * t3) * b.y + (t3 - t2) * h * slopes[i + 1]
        return min(max(y, 0), 1)
    }

    private static func tangents(_ points: [CGPoint]) -> [Double] {
        let n = points.count
        let secants = (0..<n - 1).map { Double((points[$0 + 1].y - points[$0].y) / max(points[$0 + 1].x - points[$0].x, 1e-6)) }
        var m = [Double](repeating: 0, count: n)
        m[0] = secants[0]; m[n - 1] = secants[n - 2]
        for i in 1..<max(n - 1, 1) where n > 2 { m[i] = secants[i - 1] * secants[i] <= 0 ? 0 : (secants[i - 1] + secants[i]) / 2 }
        for i in 0..<n - 1 {
            if secants[i] == 0 { m[i] = 0; m[i + 1] = 0; continue }
            let a = m[i] / secants[i], b = m[i + 1] / secants[i], s = a * a + b * b
            if s > 9 { let k = 3 / s.squareRoot(); m[i] = k * a * secants[i]; m[i + 1] = k * b * secants[i] }
        }
        return m
    }
}

/// The curve: a click on it sets a point, dragged where it should go; a double-click takes it away.
struct PointCurveView: View {
    let model: EditorModel
    let place: CurvePlace
    /// Whether each channel has its curve: not on a picture without colour.
    var colored = true
    @AppStorage("qlick.scanCurveChannel") private var chosen = PointCurve.all
    @State private var held: Int?
    @State private var hovered: Int?

    var body: some View {
        let curve = colored ? chosen : .all
        VStack(alignment: .leading, spacing: 6) {
            if colored { channels(curve) }
            graph(curve).frame(height: 190)
        }
        .padding(.horizontal, Theme.Size.gutter).padding(.vertical, 6)
    }

    /// The channels as words, as on the print's tone graph; one that's changed keeps its dot.
    private func channels(_ curve: PointCurve) -> some View {
        HStack(spacing: 0) {
            Spacer()
            ForEach(Array(PointCurve.allCases.enumerated()), id: \.element) { index, item in
                if index > 0 { Text(" · ").font(Theme.ui(11)).foregroundStyle(Theme.track).accessibilityHidden(true) }
                let on = item == curve
                Button { chosen = item } label: {
                    Text(item.rawValue).font(Theme.ui(11, weight: on ? .semibold : .regular)).foregroundStyle(on ? Theme.paper : Theme.dim)
                        .pencilUnderline(on, height: 4, offset: 3)
                        .overlay(alignment: .topTrailing) {
                            if model.isModified(item.path(place)) { Circle().fill(Theme.paper).frame(width: 3, height: 3).offset(x: 4, y: -1) }
                        }
                }
                .buttonStyle(InkPressStyle())
                .inkFocus(activate: { chosen = item })
                .accessibilityLabel(item.name)
                .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
            }
        }
    }

    private static let inset: CGFloat = 8
    private func place(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: Self.inset + point.x * (size.width - 2 * Self.inset), y: Self.inset + (1 - point.y) * (size.height - 2 * Self.inset))
    }
    private func tone(_ point: CGPoint, _ size: CGSize) -> CGPoint {
        CGPoint(x: (point.x - Self.inset) / max(size.width - 2 * Self.inset, 1), y: 1 - (point.y - Self.inset) / max(size.height - 2 * Self.inset, 1))
    }

    private func graph(_ curve: PointCurve) -> some View {
        let points = PointCurve.points(model.value(curve.path(place))), histogram = histogram(curve)
        let shown = held ?? hovered
        return GeometryReader { geometry in
            let size = geometry.size
            Canvas { context, size in draw(&context, size, curve, points, histogram, shown) }
                .overlay {
                    CurvePad(press: { at, clicks in clicks == 2 ? remove(at: at, curve, size) : press(at, curve, size) },
                             drag: { at in drag(to: at, curve, size) },
                             release: { release() },
                             hover: { at in hovered = at.flatMap { hit($0, PointCurve.points(model.value(curve.path(place))), size) } })
                }
        }
        .background(Theme.bg, in: RoundedRectangle(cornerRadius: 3))
        .contextMenu { Button("Reset to Default") { model.resetValue(curve.path(place)) }.disabled(!model.isModified(curve.path(place))) }
        .help("Click to set a point, double-click it to take it away")
        .accessibilityElement()
        .accessibilityLabel("Curve, \(curve.name)")
        .accessibilityValue("\(points.count) points")
        .accessibilityAction(named: "Reset") { model.resetValue(curve.path(place)) }
    }

    /// The point under `at`, the nearest within a finger's width.
    private func hit(_ at: CGPoint, _ points: [CGPoint], _ size: CGSize) -> Int? {
        points.indices.map { ($0, hypot(place(points[$0], size).x - at.x, place(points[$0], size).y - at.y)) }
            .filter { $0.1 < 11 }.min { $0.1 < $1.1 }?.0
    }

    /// A press takes the point under it, or sets one there.
    private func press(_ at: CGPoint, _ curve: PointCurve, _ size: CGSize) {
        guard model.canChangeEdits else { return }
        let points = PointCurve.points(model.value(curve.path(place)))
        if let index = hit(at, points, size) { held = index; model.beginInteraction(); return }
        let point = tone(at, size)
        guard (0...1).contains(point.x), (0...1).contains(point.y), let added = PointCurve.adding(point, to: points) else { return }
        model.beginInteraction()
        held = added.index
        model.set(curve.path(place), PointCurve.value(added.points))
    }

    private func drag(to at: CGPoint, _ curve: PointCurve, _ size: CGSize) {
        guard let held else { return }
        model.set(curve.path(place), PointCurve.value(PointCurve.moving(held, to: tone(at, size), in: PointCurve.points(model.value(curve.path(place))))))
    }

    private func release() {
        guard held != nil else { return }
        held = nil
        model.endInteraction(action: "Change Curve")
    }

    /// The ends go back to their corners, the others go.
    private func remove(at: CGPoint, _ curve: PointCurve, _ size: CGSize) {
        var points = PointCurve.points(model.value(curve.path(place)))
        guard let index = hit(at, points, size) else { return }
        if index == 0 { points[0] = CGPoint(x: 0, y: 0) }
        else if index == points.count - 1 { points[index] = CGPoint(x: 1, y: 1) }
        else { points.remove(at: index) }
        hovered = nil
        model.set(curve.path(place), PointCurve.value(points))
    }

    /// What the picture holds along the curve's scale, its fullest tone at 1: the finished picture's tones, or the
    /// film's exposures for the scene.
    private func histogram(_ curve: PointCurve) -> [CGPoint] {
        let channel = PointCurve.allCases.firstIndex(of: curve).flatMap { $0 > 0 ? $0 - 1 : nil }
        if place == .scene {
            guard let film = model.filmHistogram else { return [] }
            let bins = film.bins(channel), peak = bins.dropFirst().dropLast().max() ?? 0
            guard peak > 0 else { return [] }
            let width = (film.range.upperBound - film.range.lowerBound) / Double(bins.count)
            return bins.enumerated().map { index, count in
                let stops = film.range.lowerBound + (Double(index) + 0.5) * width
                return CGPoint(x: (stops / 6 + 1) / 2, y: min(count / peak, 1))
            }
        }
        guard let picture = model.histogram, picture.peak > 0 else { return [] }
        let bins: [UInt32] = switch curve {
        case .all: zip(zip(picture.red, picture.green), picture.blue).map { ($0.0 / 3) + ($0.1 / 3) + ($1 / 3) }
        case .red: picture.red
        case .green: picture.green
        case .blue: picture.blue
        }
        let peak = Double(max(bins[1..<255].max() ?? 1, 1))
        return bins.enumerated().map { CGPoint(x: Double($0) / 255, y: min(Double($1) / peak, 1)) }
    }

    private func draw(_ context: inout GraphicsContext, _ size: CGSize, _ curve: PointCurve, _ points: [CGPoint], _ histogram: [CGPoint], _ shown: Int?) {
        let area = CGRect(origin: .zero, size: size).insetBy(dx: Self.inset, dy: Self.inset)
        if let first = histogram.first, let last = histogram.last {
            var fill = Path()
            fill.move(to: CGPoint(x: area.minX + area.width * first.x, y: area.maxY))
            for bin in histogram { fill.addLine(to: CGPoint(x: area.minX + area.width * bin.x, y: area.maxY - area.height * 0.9 * bin.y)) }
            fill.addLine(to: CGPoint(x: area.minX + area.width * last.x, y: area.maxY))
            fill.closeSubpath()
            var clipped = context
            clipped.clip(to: Path(area))
            clipped.fill(fill, with: .color(.white.opacity(0.06)))
        }
        var grid = Path()
        for step in 1..<4 {
            let x = area.minX + area.width * CGFloat(step) / 4, y = area.minY + area.height * CGFloat(step) / 4
            grid.move(to: CGPoint(x: x, y: area.minY)); grid.addLine(to: CGPoint(x: x, y: area.maxY))
            grid.move(to: CGPoint(x: area.minX, y: y)); grid.addLine(to: CGPoint(x: area.maxX, y: y))
        }
        context.stroke(grid, with: .color(.white.opacity(0.07)), lineWidth: 0.5)
        var straight = Path()
        straight.move(to: CGPoint(x: area.minX, y: area.maxY)); straight.addLine(to: CGPoint(x: area.maxX, y: area.minY))
        context.stroke(straight, with: .color(.white.opacity(0.12)), lineWidth: 0.5)
        var line = Path()
        let steps = max(Int(area.width), 2)
        for step in 0...steps {
            let x = Double(step) / Double(steps)
            let at = place(CGPoint(x: x, y: PointCurve.evaluate(points, at: x)), size)
            if step == 0 { line.move(to: at) } else { line.addLine(to: at) }
        }
        context.stroke(line, with: .color(curve.color), lineWidth: 1.4)
        for index in points.indices {
            let at = place(points[index], size), radius: CGFloat = index == shown ? 5 : 3.5
            let dot = Path(ellipseIn: CGRect(x: at.x - radius, y: at.y - radius, width: 2 * radius, height: 2 * radius))
            // As the print's tone graph: red once set, the corners hollow until they're moved, the one held in white.
            let corner = index == 0 && points[index] == .zero || index == points.count - 1 && points[index] == CGPoint(x: 1, y: 1)
            context.fill(dot, with: .color(index == held ? Theme.paper : corner ? Theme.bg : Theme.accent))
            context.stroke(dot, with: .color(index == shown ? Theme.paper : corner ? Theme.label : Theme.accent), lineWidth: 1.2)
        }
    }
}

/// The mouse over the curve, taken by AppKit as the sliders': a press is felt at once, and never moves the window.
private struct CurvePad: NSViewRepresentable {
    let press: (CGPoint, Int) -> Void
    let drag: (CGPoint) -> Void
    let release: () -> Void
    let hover: (CGPoint?) -> Void

    func makeNSView(context: Context) -> Pad { Pad() }
    func updateNSView(_ pad: Pad, context: Context) { pad.actions = self }

    final class Pad: NSView {
        var actions: CurvePad?
        private var start: CGPoint?

        override var isFlipped: Bool { true }
        override var mouseDownCanMoveWindow: Bool { false }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            trackingAreas.forEach(removeTrackingArea)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .inVisibleRect, .mouseMoved, .mouseEnteredAndExited], owner: self))
        }
        private func place(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
        override func mouseDown(with event: NSEvent) {
            let at = place(event)
            start = at
            actions?.press(at, event.clickCount)
        }
        override func mouseDragged(with event: NSEvent) {
            let at = place(event)
            // A click on a point leaves it where it is: it follows once the pointer has really moved.
            if let start, hypot(at.x - start.x, at.y - start.y) < 2 { return }
            start = nil
            actions?.drag(at)
        }
        override func mouseUp(with event: NSEvent) { start = nil; actions?.release() }
        override func mouseMoved(with event: NSEvent) { actions?.hover(place(event)) }
        override func mouseExited(with event: NSEvent) { actions?.hover(nil) }
    }
}
