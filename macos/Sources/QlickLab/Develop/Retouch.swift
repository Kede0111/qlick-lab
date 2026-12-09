// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

// Spotting and dodging and burning, drawn on the photograph. The engine
// (`spektrafilm_core::spotting`, `dodge_burn`) does the work; here are the
// edit's lists, the tools on the canvas and what they draw over it.
// Positions are fractions of the frame's width and height from its top left,
// before the crop and the turns; sizes fractions of its long side.

/// The tool held over the photograph.
enum RetouchTool: String, Sendable {
    case spotting, dodgeBurn
}

/// The spotting brush in hand: Heal paints over a defect and mends it from
/// round it; Spot mends a round place from a source that can be moved.
enum SpotBrush: String, CaseIterable, Sendable, Identifiable {
    case heal, spot
    var id: String { rawValue }
    var title: String { self == .heal ? "Heal" : "Spot" }
    var symbol: String { self == .heal ? "bandage" : "circle.dotted" }
    var help: String { self == .heal ? "Heal: paint over a defect" : "Spot: mend a round place from a source" }
}

/// How a dodge or burn is shaped: the printer's card, wand, a card moved
/// steadily across, the hands, or the easel's edges.
enum MaskShape: String, CaseIterable, Codable, Sendable, Identifiable {
    case card, wand, gradient, hand, edges
    var id: String { rawValue }

    var title: String {
        switch self {
        case .card: "Card"
        case .wand: "Wand"
        case .gradient: "Gradient"
        case .hand: "Hand"
        case .edges: "Edges"
        }
    }
    var symbol: String {
        switch self {
        case .card: "scribble"
        case .wand: "circle.dashed"
        case .gradient: "square.bottomhalf.filled"
        case .hand: "hand.raised"
        case .edges: "square.dashed"
        }
    }
    var help: String {
        switch self {
        case .card: "Card: click round a shape"
        case .wand: "Wand: drag from the middle out"
        case .gradient: "Gradient: drag from strongest to none"
        case .hand: "Hand: paint"
        case .edges: "Edges: the print’s edges"
        }
    }
    /// What a new one does: cards and wands hold light back, the rest give more.
    var startingStops: Double { self == .card || self == .wand ? -0.5 : 0.5 }
}

/// A dodge or burn, as the engine reads it (`dodge_burn::Mask`).
struct LabMask: Codable, Equatable, Sendable {
    var kind = MaskShape.card
    var points: [[Double]] = []
    var strokes: [[[Double]]] = []
    var radius = 0.02
    var radii = [0.1, 0.1]
    var angle = 0.0
    var stops = 0.0
    /// The filter under the mask, in paper grades from the print's: + harder, − softer.
    var grade = 0.0
    var height = 0.01
    var invert = false
    var enabled = true

    init(kind: MaskShape) { self.kind = kind; stops = kind.startingStops }

    enum CodingKeys: String, CodingKey { case kind, points, strokes, radius, radii, angle, stops, grade, height, invert, enabled }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(MaskShape.self, forKey: .kind)) ?? .card
        points = (try? c.decodeIfPresent([[Double]].self, forKey: .points)) ?? []
        strokes = (try? c.decodeIfPresent([[[Double]]].self, forKey: .strokes)) ?? []
        radius = (try? c.decodeIfPresent(Double.self, forKey: .radius)) ?? 0.02
        radii = (try? c.decodeIfPresent([Double].self, forKey: .radii)) ?? [0.1, 0.1]
        angle = (try? c.decodeIfPresent(Double.self, forKey: .angle)) ?? 0
        stops = (try? c.decodeIfPresent(Double.self, forKey: .stops)) ?? 0
        grade = (try? c.decodeIfPresent(Double.self, forKey: .grade)) ?? 0
        height = (try? c.decodeIfPresent(Double.self, forKey: .height)) ?? 0.01
        invert = (try? c.decodeIfPresent(Bool.self, forKey: .invert)) ?? false
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
    }

    var point: [CGPoint] {
        get { points.map { CGPoint(x: $0[0], y: $0[1]) } }
        set { points = newValue.map { [Double($0.x), Double($0.y)] } }
    }
    var strokePoints: [[CGPoint]] { strokes.map { $0.map { CGPoint(x: $0[0], y: $0[1]) } } }

    /// "Burn ½ stop", "Dodge 1⅓ stops", "Grade +1".
    var words: String {
        let time = stops == 0 ? nil : "\(stops > 0 ? "Burn" : "Dodge") \(Self.stopsText(abs(stops)))"
        let filter = grade == 0 ? nil : "Grade \(Self.gradeText(grade))"
        let words = [time, filter].compactMap { $0 }.joined(separator: ", ")
        return words.isEmpty ? "No change" : words
    }
    /// A grade change in halves: "+1", "−½", "+2½".
    static func gradeText(_ grade: Double) -> String {
        let halves = Int((abs(grade) * 2).rounded())
        let number = halves / 2 == 0 && halves % 2 == 1 ? "½" : "\(halves / 2)\(halves % 2 == 1 ? "½" : "")"
        return (grade > 0 ? "+" : "−") + number
    }
    /// Stops as an f-stop timer shows them, in sixths: ½, ⅓, 1⅙…
    static func stopsText(_ stops: Double) -> String {
        let sixths = Int((stops * 6).rounded())
        let whole = sixths / 6
        let part = ["", "⅙", "⅓", "½", "⅔", "⅚"][sixths % 6]
        let number = whole == 0 && !part.isEmpty ? part : "\(whole)\(part)"
        return "\(number) stop" + (sixths > 6 ? "s" : "")
    }
}

/// A place mended before the film (`spotting::Spot`).
struct LabSpot: Codable, Equatable, Sendable {
    var x = 0.5
    var y = 0.5
    var radius = 0.01
    var source: [Double]?
    var end: [Double]?
    var found = false

    init(at point: CGPoint, radius: Double) { x = point.x; y = point.y; self.radius = radius }

    enum CodingKeys: String, CodingKey { case x, y, radius, source, end, found }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        x = (try? c.decodeIfPresent(Double.self, forKey: .x)) ?? 0.5
        y = (try? c.decodeIfPresent(Double.self, forKey: .y)) ?? 0.5
        radius = (try? c.decodeIfPresent(Double.self, forKey: .radius)) ?? 0.01
        source = try? c.decodeIfPresent([Double].self, forKey: .source)
        end = try? c.decodeIfPresent([Double].self, forKey: .end)
        found = (try? c.decodeIfPresent(Bool.self, forKey: .found)) ?? false
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(x, forKey: .x); try c.encode(y, forKey: .y); try c.encode(radius, forKey: .radius)
        // The engine reads a missing source as "look for one", and null as the same.
        if let source { try c.encode(source, forKey: .source) }
        if let end { try c.encode(end, forKey: .end) }
        try c.encode(found, forKey: .found)
    }

    var centre: CGPoint {
        get { CGPoint(x: x, y: y) }
        set { x = newValue.x; y = newValue.y }
    }
    var sourcePoint: CGPoint? {
        get { source.map { CGPoint(x: $0[0], y: $0[1]) } }
        set { source = newValue.map { [Double($0.x), Double($0.y)] } }
    }
    var endPoint: CGPoint? { end.map { CGPoint(x: $0[0], y: $0[1]) } }
}

/// A stroke of the healing brush (`heal::Heal`): its dabs, its size, and
/// where each piece of it takes its texture from, found once by the helper.
struct LabHeal: Codable, Equatable, Sendable {
    var points: [[Double]] = []
    var radius = 0.01
    var offsets: [[Double]] = []

    init(points: [CGPoint], radius: Double) { self.points = points.map { [$0.x, $0.y] }; self.radius = radius }

    enum CodingKeys: String, CodingKey { case points, radius, offsets }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = (try? c.decodeIfPresent([[Double]].self, forKey: .points)) ?? []
        radius = (try? c.decodeIfPresent(Double.self, forKey: .radius)) ?? 0.01
        offsets = (try? c.decodeIfPresent([[Double]].self, forKey: .offsets)) ?? []
    }
    var point: [CGPoint] { points.compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil } }
}

extension JSONValue {
    /// `value` as the engine's JSON.
    static func encoding<T: Encodable>(_ value: T) -> JSONValue {
        guard let data = try? JSONEncoder().encode(value), let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { return .null }
        return json
    }
    func decoded<T: Decodable>(_ type: T.Type) -> T? {
        guard let data = try? JSONEncoder().encode(self) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

extension EditorModel {
    static let masksPath = "dodge_burn.masks", spotsPath = "spotting.spots", healsPath = "spotting.heals"

    var masks: [LabMask] { value(Self.masksPath).decoded([LabMask].self) ?? [] }
    var spots: [LabSpot] { value(Self.spotsPath).decoded([LabSpot].self) ?? [] }
    var heals: [LabHeal] { value(Self.healsPath).decoded([LabHeal].self) ?? [] }

    func setMasks(_ masks: [LabMask], action: String = "Dodge & Burn") {
        var next = state; next.params[Self.masksPath] = .encoding(masks)
        apply(next, action: action)
    }
    func setSpots(_ spots: [LabSpot], action: String = "Spotting") {
        var next = state; next.params[Self.spotsPath] = .encoding(spots)
        apply(next, action: action)
    }

    func setHeals(_ heals: [LabHeal], action: String = "Heal") {
        var next = state; next.params[Self.healsPath] = .encoding(heals)
        apply(next, action: action)
    }

    /// Sensor dust stays where it is from frame to frame: the spots go to the
    /// other photographs chosen in the film strip, or the Box's selection.
    /// What was healed belongs to this photograph and stays.
    func applySpotsToSelection() {
        let others = editTargets.filter { $0 != sourceItem }
        guard !others.isEmpty else { return }
        let spots = state.params[Self.spotsPath]
        changeEdits(others, action: "Apply Spotting", note: "Spotting Applied") { target in
            var next = target; next.params[Self.spotsPath] = spots; return next
        }
    }
    var canApplySpotsToSelection: Bool { canChangeEdits && !spots.isEmpty && editTargets.contains { $0 != sourceItem } }

    /// The helper's source for a spot: where, near it, the photograph looks most like what is round it.
    func findSpotSource(_ spot: LabSpot, variant: Int = 0) async -> CGPoint? {
        guard let source, let engine else { return nil }
        var command: [String: JSONValue] = [
            "command": EngineCommand.findSpotSource.json, "input": .string(source.path), "source_generation": .number(Double(sourceGeneration)),
            "params": renderState.params, "x": .number(spot.x), "y": .number(spot.y), "radius": .number(spot.radius),
        ]
        if let end = spot.end { command["end"] = .array(end.map(JSONValue.number)) }
        if variant > 0 { command["variant"] = .number(Double(variant)) }
        guard let (_, result) = try? await engine.request(command) else { return nil }
        let found = result["source"].array.map(\.double)
        return found.count == 2 ? CGPoint(x: found[0], y: found[1]) : nil
    }

    /// Where each piece of a healing stroke takes its texture from, as the helper finds it.
    func findHealSources(_ heal: LabHeal) async -> [[Double]]? {
        guard let source, let engine else { return nil }
        let command: [String: JSONValue] = [
            "command": EngineCommand.findHealSources.json, "input": .string(source.path), "source_generation": .number(Double(sourceGeneration)),
            "params": renderState.params, "points": .encoding(heal.points), "radius": .number(heal.radius),
        ]
        guard let (_, result) = try? await engine.request(command) else { return nil }
        return result["offsets"].decoded([[Double]].self)
    }

    /// The sensor dust the helper finds, as spots with their sources.
    func findDust(sensitivity: Double) async -> [LabSpot]? {
        guard let source, let engine else { return nil }
        let command: [String: JSONValue] = [
            "command": EngineCommand.findDust.json, "input": .string(source.path), "source_generation": .number(Double(sourceGeneration)),
            "params": renderState.params, "sensitivity": .number(sensitivity),
        ]
        do {
            let (_, result) = try await engine.request(command)
            return result["spots"].decoded([LabSpot].self)
        } catch {
            self.error = error.localizedDescription
            return nil
        }
    }
}

extension EditState {
    /// The Edges masks on the print's corners: the crop's, straightened, in the
    /// frame. Kept with every edit, so the edges burn follows the crop.
    func edgesOnPrint(frame size: CGSize) -> EditState {
        guard size.width > 0, size.height > 0, case .array(let list) = params[EditorModel.masksPath],
              list.contains(where: { $0["kind"] == .string(MaskShape.edges.rawValue) }) else { return self }
        let corners = crop.corners(in: size).map { [Double($0.x), Double($0.y)] }
        var next = self
        next.params[EditorModel.masksPath] = .array(list.map { mask in
            guard mask["kind"] == .string(MaskShape.edges.rawValue) else { return mask }
            var mask = mask
            mask["points"] = .encoding(corners)
            return mask
        })
        return next
    }
}

extension CropSettings {
    /// The crop's four corners as fractions of the frame (top left, top right, bottom right, bottom left of the
    /// print before its quarter turns), the straightening undone, as the canvas lays them (`PhotographView.layout`).
    func corners(in size: CGSize) -> [CGPoint] {
        let pixels = pixels(in: size)
        // Layers are y-up: the crop's corners in the clip, the photograph's middle there, and its turn.
        let middle = CGPoint(x: size.width / 2 - pixels.minX, y: pixels.height - (size.height / 2 - pixels.minY))
        let theta = angle * .pi / 180
        let (s, c) = (sin(theta), cos(theta))
        let clip = [CGPoint(x: 0, y: pixels.height), CGPoint(x: pixels.width, y: pixels.height), CGPoint(x: pixels.width, y: 0), .zero]
        return clip.map { q in
            let (dx, dy) = (q.x - middle.x, q.y - middle.y)
            let p = CGPoint(x: size.width / 2 + c * dx - s * dy, y: size.height / 2 + s * dx + c * dy)
            return CGPoint(x: p.x / size.width, y: 1 - p.y / size.height)
        }
    }
}

// MARK: - What the canvas draws

/// What the tools draw over the photograph, in the frame's fractions.
struct RetouchOverlay: Equatable {
    enum Ink: Equatable { case outline, selected, draft, source, found, brush, off }
    struct Path: Equatable {
        var points: [CGPoint]
        var closed: Bool
        var ink: Ink
        /// The safelight's red over what it covers.
        var fill = false
        var dashed = false
        /// A hand stroke's width, as a fraction of the long side; else a hairline.
        var thickness: Double?
    }
    var paths: [Path] = []
    var handles: [CGPoint] = []
}

// MARK: - The tools

/// The spotting and dodge & burn tools: what is chosen, what is being drawn,
/// and the canvas's clicks and drags.
@MainActor @Observable final class Retouch: CanvasMarking {
    @ObservationIgnored weak var model: EditorModel?

    var tool: RetouchTool? {
        didSet {
            guard tool != oldValue else { return }
            draft = []; drag = nil; hover = nil; healing = []
            model?.canvasScale.marking = tool == nil ? nil : self
            if tool != nil { model?.lab.developLoupe = false; model?.lab.pickingWhite = false }
            model?.canvasScale.refreshCursor()
        }
    }
    var shape = MaskShape(rawValue: UserDefaults.standard.string(forKey: "qlick.maskShape") ?? "") ?? .card {
        didSet { UserDefaults.standard.set(shape.rawValue, forKey: "qlick.maskShape"); draft = [] }
    }
    var brush = SpotBrush(rawValue: UserDefaults.standard.string(forKey: "qlick.spotBrush") ?? "") ?? .heal {
        didSet { UserDefaults.standard.set(brush.rawValue, forKey: "qlick.spotBrush") }
    }
    var selectedMask: Int?
    var selectedSpot: Int? {
        didSet { if selectedSpot != oldValue { sourceVariant = 0; if selectedSpot != nil { selectedHeal = nil } } }
    }
    var selectedHeal: Int? { didSet { if selectedHeal != nil, selectedSpot != nil { selectedSpot = nil } } }
    /// The healing stroke being painted, and those waiting for their sources.
    var healing: [CGPoint] = []
    var healsPending: [LabHeal] = []
    /// The card being cut: its points so far.
    var draft: [CGPoint] = []
    /// The pointer over the photograph, for the brush's ring and the card's next edge.
    var hover: CGPoint?
    /// A new spot's size, and the hand's.
    var spotSize = UserDefaults.standard.object(forKey: "qlick.spotSize") as? Double ?? 0.012 {
        didSet { UserDefaults.standard.set(spotSize, forKey: "qlick.spotSize") }
    }
    var handSize = UserDefaults.standard.object(forKey: "qlick.handSize") as? Double ?? 0.05 {
        didSet { UserDefaults.standard.set(handSize, forKey: "qlick.handSize") }
    }
    var sensitivity = UserDefaults.standard.object(forKey: "qlick.dustSensitivity") as? Double ?? 50 {
        didSet { UserDefaults.standard.set(sensitivity, forKey: "qlick.dustSensitivity") }
    }
    var findingDust = false
    /// A spot waiting for its source.
    var pending: LabSpot?
    @ObservationIgnored private var drag: Drag?
    @ObservationIgnored private var lastSpot: CGPoint?
    @ObservationIgnored private var lastHeal: CGPoint?
    @ObservationIgnored private var lastHand: CGPoint?

    private enum Drag {
        /// A new wand, gradient or hand stroke, from where it began.
        case create(Int, from: CGPoint)
        case handle(Int, Int)
        case move(Int, from: CGPoint, original: LabMask)
        case stroke(Int)
        case spot(Int, from: CGPoint, original: LabSpot)
        case source(Int)
        /// A gradient's end line moved along its axis.
        case gradientEnd(Int, Int, from: CGPoint, original: LabMask)
        case heal
    }

    /// Another photograph: nothing of this one's stays chosen.
    func photographChanged() {
        selectedMask = nil; selectedSpot = nil; selectedHeal = nil; draft = []; pending = nil; lastSpot = nil; lastHeal = nil; lastHand = nil
        healing = []; healsPending = []; dustNote = nil
        if drag != nil { drag = nil }
    }

    func take(_ new: RetouchTool) {
        tool = tool == new ? nil : new
        // Its settings in view: the tab it is on, its section open.
        if tool == .dodgeBurn { UserDefaults.standard.set(InspectorTab.lab.rawValue, forKey: "inspectorTab"); InkFolds.shared.open("develop", "Dodge & Burn") }
        if tool == .spotting { UserDefaults.standard.set(InspectorTab.prep.rawValue, forKey: "inspectorTab"); InkFolds.shared.open("develop", "Spotting") }
    }

    // MARK: Geometry

    /// The frame's width and height over its long side: what turns fractions into lengths.
    private var aspect: CGSize {
        let size = model?.imageSize ?? .zero
        let long = max(size.width, size.height)
        return long > 0 ? CGSize(width: size.width / long, height: size.height / long) : CGSize(width: 1, height: 1)
    }
    /// The distance between two points, in long sides.
    private func distance(_ a: CGPoint, _ b: CGPoint) -> Double {
        hypot((a.x - b.x) * aspect.width, (a.y - b.y) * aspect.height)
    }
    /// A screen distance, in long sides: how near a click must be.
    private func onScreen(_ points: CGFloat) -> Double {
        let long = max(model?.imageSize.width ?? 1, model?.imageSize.height ?? 1, 1)
        let magnification = model?.canvasScale.view?.magnification ?? 1
        return Double(points / max(magnification, 0.001) / long)
    }
    /// A point `length` long sides from `centre` at `angle` (radians, clockwise on screen).
    private func offset(_ centre: CGPoint, _ length: Double, _ angle: Double) -> CGPoint {
        CGPoint(x: centre.x + cos(angle) * length / aspect.width, y: centre.y + sin(angle) * length / aspect.height)
    }
    private func ring(_ centre: CGPoint, _ radius: Double, count: Int = 48) -> [CGPoint] {
        (0..<count).map { offset(centre, radius, Double($0) / Double(count) * 2 * .pi) }
    }
    private func ellipse(_ mask: LabMask) -> [CGPoint] {
        guard let centre = mask.point.first else { return [] }
        let theta = mask.angle * .pi / 180
        return (0..<64).map { i in
            let t = Double(i) / 64 * 2 * .pi
            let (u, v) = (cos(t) * mask.radii[0], sin(t) * mask.radii[1])
            let (dx, dy) = (u * cos(theta) - v * sin(theta), u * sin(theta) + v * cos(theta))
            return CGPoint(x: centre.x + dx / aspect.width, y: centre.y + dy / aspect.height)
        }
    }
    /// The wand's two axis handles.
    private func axes(_ mask: LabMask) -> [CGPoint] {
        guard let centre = mask.point.first else { return [] }
        let theta = mask.angle * .pi / 180
        return [offset(centre, mask.radii[0], theta), offset(centre, mask.radii[1], theta + .pi / 2)]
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
    private func segmentDistance(_ a: CGPoint, _ b: CGPoint, _ p: CGPoint) -> Double {
        let (ax, ay, bx, by) = (a.x * aspect.width, a.y * aspect.height, b.x * aspect.width, b.y * aspect.height)
        let (px, py) = (p.x * aspect.width, p.y * aspect.height)
        let (dx, dy) = (bx - ax, by - ay)
        let length2 = dx * dx + dy * dy
        let t = length2 > 0 ? min(max(((px - ax) * dx + (py - ay) * dy) / length2, 0), 1) : 0
        return hypot(ax + t * dx - px, ay + t * dy - py)
    }

    /// ⇧: `p` from `from` on the nearest eighth of a turn, on screen.
    private func snapped(_ p: CGPoint, from: CGPoint) -> CGPoint {
        let (dx, dy) = ((p.x - from.x) * aspect.width, (p.y - from.y) * aspect.height)
        let length = hypot(dx, dy)
        guard length > 0 else { return p }
        let step = Double.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        let along = dx * cos(angle) + dy * sin(angle)
        return offset(from, along, angle)
    }
    /// ⇧ while moving: across or up and down only.
    private func level(_ dx: Double, _ dy: Double) -> (Double, Double) {
        abs(dx * aspect.width) >= abs(dy * aspect.height) ? (dx, 0) : (0, dy)
    }

    /// Where a click falls on a gradient: one of its end lines, or between them.
    private enum GradientPart { case end(Int), body }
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
        // Between the lines: the chosen gradient anywhere, another near its middle line.
        if along > 0, along < length, generous || across < near * 1.5 { return .body }
        return nil
    }
    /// How far a gradient's lines reach either side of its middle, in long sides.
    private let gradientReach = 0.6

    // MARK: Hits

    /// The handles of a mask, in the order `Drag.handle` counts them.
    private func handles(_ mask: LabMask) -> [CGPoint] {
        switch mask.kind {
        case .card, .gradient: mask.point
        case .wand: Array(mask.point.prefix(1)) + axes(mask)
        case .hand, .edges: []
        }
    }
    /// Whether `p` is on the mask itself.
    private func covers(_ mask: LabMask, _ p: CGPoint) -> Bool {
        let near = onScreen(6)
        switch mask.kind {
        case .card: return Self.inside(Self.smoothClosed(mask.point), p)
        case .wand: return Self.inside(ellipse(mask), p)
        case .gradient: return gradientPart(mask, p, generous: false) != nil
        case .hand:
            return mask.strokePoints.contains { stroke in
                stroke.count == 1 ? distance(stroke[0], p) < mask.radius
                    : zip(stroke, stroke.dropFirst()).contains { segmentDistance($0, $1, p) < mask.radius }
            }
        case .edges:
            let corners = mask.point
            guard corners.count == 4, Self.inside(corners, p) else { return false }
            return (0..<4).contains { segmentDistance(corners[$0], corners[($0 + 1) % 4], p) < mask.radius }
        }
    }

    // MARK: The canvas

    var markCursor: NSCursor {
        switch tool {
        case .spotting: .crosshair
        case .dodgeBurn: shape == .hand ? .crosshair : drag == nil && draft.isEmpty ? .arrow : .crosshair
        case nil: .arrow
        }
    }

    func markMoved(to point: CGPoint?) { if hover != point { hover = point } }

    func markDown(at p: CGPoint, modifiers: NSEvent.ModifierFlags, clicks: Int) {
        guard let model, model.canChangeEdits else { NSSound.beep(); return }
        switch tool {
        case .spotting: spotDown(p, modifiers: modifiers, model: model)
        case .dodgeBurn: maskDown(p, modifiers: modifiers, clicks: clicks, model: model)
        case nil: break
        }
    }

    func markDragged(to p: CGPoint, modifiers: NSEvent.ModifierFlags) {
        guard let model, let drag else { return }
        hover = p
        switch drag {
        case .create(let i, let from):
            var masks = model.masks
            guard masks.indices.contains(i) else { return }
            switch masks[i].kind {
            case .wand:
                let radius = max(distance(from, p), onScreen(2))
                masks[i].radii = [radius, radius]
            case .gradient:
                masks[i].point = [from, modifiers.contains(.shift) ? snapped(p, from: from) : p]
            default: return
            }
            model.setMasks(masks)
        case .gradientEnd(let i, let h, let from, let original):
            var masks = model.masks
            guard masks.indices.contains(i), original.point.count == 2 else { return }
            // The line slides along the axis, square to it, as a card held level.
            let (a, b) = (original.point[0], original.point[1])
            let (ux, uy) = ((b.x - a.x) * aspect.width, (b.y - a.y) * aspect.height)
            let length = max(hypot(ux, uy), 1e-9)
            let along = ((p.x - from.x) * aspect.width * ux + (p.y - from.y) * aspect.height * uy) / length
            let end = original.point[h]
            masks[i].points[h] = [end.x + along * ux / length / aspect.width, end.y + along * uy / length / aspect.height]
            model.setMasks(masks)
        case .heal:
            guard let last = healing.last else { return }
            if distance(last, p) >= spotSize * 0.25 { healing.append(p) }
        case .stroke(let i):
            var masks = model.masks
            guard masks.indices.contains(i), var stroke = masks[i].strokes.last else { return }
            // Points a fraction of the brush apart: enough for a smooth stroke, few for the file.
            if let last = stroke.last, distance(CGPoint(x: last[0], y: last[1]), p) < masks[i].radius * 0.3 { return }
            stroke.append([p.x, p.y])
            masks[i].strokes[masks[i].strokes.count - 1] = stroke
            model.setMasks(masks)
        case .handle(let i, let h):
            var masks = model.masks
            guard masks.indices.contains(i) else { return }
            switch masks[i].kind {
            case .card, .gradient:
                guard masks[i].points.indices.contains(h) else { return }
                var p = p
                // ⇧ holds a gradient level, upright or at an eighth of a turn.
                if masks[i].kind == .gradient, modifiers.contains(.shift), masks[i].point.count == 2 { p = snapped(p, from: masks[i].point[1 - h]) }
                masks[i].points[h] = [p.x, p.y]
            case .wand:
                guard let centre = masks[i].point.first else { return }
                if h == 0 {
                    masks[i].points[0] = [p.x, p.y]
                } else {
                    let (dx, dy) = ((p.x - centre.x) * aspect.width, (p.y - centre.y) * aspect.height)
                    let length = max(hypot(dx, dy), onScreen(3))
                    if modifiers.contains(.shift) {
                        // ⇧ keeps the wand's proportions.
                        let old = max(masks[i].radii[h - 1], 1e-9)
                        masks[i].radii = masks[i].radii.map { max($0 * length / old, onScreen(3)) }
                    } else if h == 1 {
                        // The first axis turns the wand as it is dragged round.
                        masks[i].radii[0] = length
                        masks[i].angle = atan2(dy, dx) * 180 / .pi
                    } else {
                        let theta = masks[i].angle * .pi / 180
                        masks[i].radii[1] = max(abs(-dx * sin(theta) + dy * cos(theta)), onScreen(3))
                    }
                }
            default: return
            }
            model.setMasks(masks)
        case .move(let i, let from, let original):
            var masks = model.masks
            guard masks.indices.contains(i) else { return }
            var (dx, dy) = (Double(p.x - from.x), Double(p.y - from.y))
            if modifiers.contains(.shift) { (dx, dy) = level(dx, dy) }
            var moved = original
            moved.points = original.points.map { [$0[0] + dx, $0[1] + dy] }
            moved.strokes = original.strokes.map { $0.map { [$0[0] + dx, $0[1] + dy] } }
            masks[i] = moved
            model.setMasks(masks)
        case .spot(let i, let from, let original):
            var spots = model.spots
            guard spots.indices.contains(i) else { return }
            spots[i].centre = CGPoint(x: original.x + p.x - from.x, y: original.y + p.y - from.y)
            if let end = original.end { spots[i].end = [end[0] + p.x - from.x, end[1] + p.y - from.y] }
            model.setSpots(spots)
        case .source(let i):
            var spots = model.spots
            guard spots.indices.contains(i) else { return }
            spots[i].sourcePoint = p
            model.setSpots(spots)
        }
    }

    func markUp(at p: CGPoint) {
        guard let model, let ended = drag else { return }
        drag = nil
        switch ended {
        case .create(let i, let from):
            // A click without a drag makes nothing: the wand needs a size, the gradient a length.
            if distance(from, p) < onScreen(4), let start = model.interactionStart {
                model.replaceState(start)
                model.interactionStart = nil
                selectedMask = model.masks.isEmpty ? nil : min(selectedMask ?? 0, model.masks.count - 1)
                return
            }
            selectedMask = i
            model.endInteraction(action: "Dodge & Burn")
        case .stroke(let i):
            lastHand = model.masks.indices.contains(i) ? model.masks[i].strokes.last?.last.map { CGPoint(x: $0[0], y: $0[1]) } : nil
            model.endInteraction(action: "Dodge & Burn")
        case .handle, .move:
            model.endInteraction(action: "Dodge & Burn")
        case .gradientEnd:
            model.endInteraction(action: "Dodge & Burn")
        case .spot, .source:
            model.endInteraction(action: "Spotting")
        case .heal:
            finishHeal(model: model)
        }
        model.canvasScale.refreshCursor()
    }

    // MARK: Dodge and burn

    private func maskDown(_ p: CGPoint, modifiers: NSEvent.ModifierFlags, clicks: Int, model: EditorModel) {
        let flip = modifiers.contains(.option)
        // A card being cut: each click a point, the first point (or a double-click) closes it.
        if shape == .card, !draft.isEmpty {
            if (draft.count >= 3 && distance(draft[0], p) < onScreen(9)) || (clicks >= 2 && draft.count >= 3) {
                closeCard(flip: flip)
            } else if clicks < 2 {
                draft.append(modifiers.contains(.shift) ? snapped(p, from: draft[draft.count - 1]) : p)
            }
            return
        }
        let masks = model.masks
        // The chosen mask's handles first, then any mask under the click, the last drawn on top.
        if let i = selectedMask, masks.indices.contains(i) {
            if let h = handles(masks[i]).firstIndex(where: { distance($0, p) < onScreen(11) }) {
                model.beginInteraction(); drag = .handle(i, h); return
            }
            // The chosen gradient: its end lines slide, anywhere between them moves it.
            switch gradientPart(masks[i], p, generous: true) {
            case .end(let h): model.beginInteraction(); drag = .gradientEnd(i, h, from: p, original: masks[i]); return
            case .body: model.beginInteraction(); drag = .move(i, from: p, original: masks[i]); return
            case nil: break
            }
        }
        let order = masks.indices.reversed().sorted { a, b in a == selectedMask && b != selectedMask }
        if !(shape == .hand && selectedMask.map { masks.indices.contains($0) && masks[$0].kind == .hand } == true),
           let i = order.first(where: { masks[$0].enabled && covers(masks[$0], p) }) {
            selectedMask = i
            if masks[i].kind != .edges { model.beginInteraction(); drag = .move(i, from: p, original: masks[i]) }
            return
        }
        var mask = LabMask(kind: shape)
        if flip { mask.stops = -mask.stops }
        switch shape {
        case .card:
            selectedMask = nil
            draft = [p]
        case .wand:
            mask.point = [p]
            let radius = onScreen(2)
            mask.radii = [radius, radius]
            mask.height = 0.02
            model.beginInteraction()
            model.setMasks(masks + [mask])
            drag = .create(masks.count, from: p)
        case .gradient:
            mask.point = [p, p]
            model.beginInteraction()
            model.setMasks(masks + [mask])
            drag = .create(masks.count, from: p)
        case .hand:
            model.beginInteraction()
            if let i = selectedMask, masks.indices.contains(i), masks[i].kind == .hand {
                var all = masks
                // ⇧: a straight stroke from where the last ended.
                if modifiers.contains(.shift), let last = lastHand {
                    all[i].strokes.append([[last.x, last.y], [p.x, p.y]])
                } else {
                    all[i].strokes.append([[p.x, p.y]])
                }
                model.setMasks(all)
                drag = .stroke(i)
            } else {
                mask.radius = handSize
                mask.height = 0.02
                mask.strokes = [[[p.x, p.y]]]
                model.setMasks(masks + [mask])
                selectedMask = masks.count
                drag = .stroke(masks.count)
            }
        case .edges:
            addEdges(flip: flip)
        }
    }

    func closeCard(flip: Bool = false) {
        guard let model, draft.count >= 3 else { draft = []; return }
        var mask = LabMask(kind: .card)
        if flip { mask.stops = -mask.stops }
        mask.point = draft
        mask.height = 0.015
        draft = []
        let masks = model.masks
        model.setMasks(masks + [mask], action: "Add Card")
        selectedMask = masks.count
    }

    /// The edges of the print, burned in: one per print.
    func addEdges(flip: Bool = false) {
        guard let model else { return }
        let masks = model.masks
        if let i = masks.firstIndex(where: { $0.kind == .edges }) { selectedMask = i; return }
        var mask = LabMask(kind: .edges)
        if flip { mask.stops = -mask.stops }
        mask.radius = 0.12
        mask.point = model.crop.corners(in: model.imageSize == .zero ? CGSize(width: 3, height: 2) : model.imageSize)
        model.setMasks(masks + [mask], action: "Add Edges")
        selectedMask = masks.count
    }

    func removeSelectedMask() {
        guard let model, let i = selectedMask else { return }
        var masks = model.masks
        guard masks.indices.contains(i) else { return }
        masks.remove(at: i)
        model.setMasks(masks, action: "Remove Dodge & Burn")
        selectedMask = masks.isEmpty ? nil : min(i, masks.count - 1)
    }

    /// Changes the chosen mask as one undoable edit.
    func change(_ i: Int, action: String = "Dodge & Burn", _ edit: (inout LabMask) -> Void) {
        guard let model else { return }
        var masks = model.masks
        guard masks.indices.contains(i) else { return }
        edit(&masks[i])
        model.setMasks(masks, action: action)
    }

    // MARK: Spotting

    private func spotDown(_ p: CGPoint, modifiers: NSEvent.ModifierFlags, model: EditorModel) {
        if brush == .heal { healDown(p, modifiers: modifiers, model: model); return }
        let spots = model.spots
        // The chosen spot's source, then any spot under the click.
        if let i = selectedSpot, spots.indices.contains(i), let source = spots[i].sourcePoint,
           distance(source, p) < max(spots[i].radius, onScreen(6)) {
            model.beginInteraction(); drag = .source(i); return
        }
        if let i = spots.indices.reversed().first(where: { distance(spots[$0].centre, p) < max(spots[$0].radius, onScreen(6)) }) {
            selectedSpot = i
            model.beginInteraction(); drag = .spot(i, from: p, original: spots[i])
            return
        }
        guard pending == nil, (0...1).contains(p.x), (0...1).contains(p.y) else { return }
        var spot = LabSpot(at: p, radius: spotSize)
        // ⇧-click: a line from the last spot, for a hair or a scratch.
        if modifiers.contains(.shift), let last = lastSpot {
            spot.centre = last
            spot.end = [p.x, p.y]
        }
        lastSpot = p
        pending = spot
        Task {
            let source = await model.findSpotSource(spot)
            pending = nil
            var spot = spot
            spot.sourcePoint = source ?? offset(spot.centre, spot.radius * 2.6, 0)
            let spots = model.spots
            model.setSpots(spots + [spot], action: "Add Spot")
            selectedSpot = spots.count
        }
    }

    /// The healing brush: a click or a stroke; ⇧-click a straight stroke from the last.
    private func healDown(_ p: CGPoint, modifiers: NSEvent.ModifierFlags, model: EditorModel) {
        if modifiers.contains(.shift), let last = lastHeal {
            healing = [last, p]
            finishHeal(model: model)
            return
        }
        healing = [p]
        drag = .heal
    }

    /// The stroke painted: a click on a stroke or a spot already there chooses it,
    /// anything else is healed, its sources asked of the helper once.
    private func finishHeal(model: EditorModel) {
        let stroke = healing
        healing = []
        guard let first = stroke.first else { return }
        if stroke.count == 1 {
            let heals = model.heals
            if let i = heals.indices.reversed().first(where: { hits(heals[$0], first) }) { selectedHeal = i; return }
            let spots = model.spots
            if let i = spots.indices.reversed().first(where: { distance(spots[$0].centre, first) < max(spots[$0].radius, onScreen(6)) }) {
                selectedSpot = i; return
            }
        }
        lastHeal = stroke.last
        let heal = LabHeal(points: stroke, radius: spotSize)
        healsPending.append(heal)
        Task {
            var heal = heal
            heal.offsets = await model.findHealSources(heal) ?? []
            healsPending.removeAll { $0 == LabHeal(points: stroke, radius: heal.radius) }
            let heals = model.heals
            model.setHeals(heals + [heal])
            selectedHeal = nil
        }
    }

    private func hits(_ heal: LabHeal, _ p: CGPoint) -> Bool {
        let points = heal.point
        let reach = max(heal.radius, onScreen(6))
        if points.count == 1 { return distance(points[0], p) < reach }
        return zip(points, points.dropFirst()).contains { segmentDistance($0, $1, p) < reach }
    }

    func removeSelectedHeal() {
        guard let model, let i = selectedHeal else { return }
        var heals = model.heals
        guard heals.indices.contains(i) else { return }
        heals.remove(at: i)
        model.setHeals(heals, action: "Remove Heal")
        selectedHeal = nil
    }

    func removeSelectedSpot() {
        guard let model, let i = selectedSpot else { return }
        var spots = model.spots
        guard spots.indices.contains(i) else { return }
        spots.remove(at: i)
        model.setSpots(spots, action: "Remove Spot")
        selectedSpot = spots.isEmpty ? nil : min(i, spots.count - 1)
    }

    /// [ and ]: the chosen spot or the brush smaller or larger.
    func resize(larger: Bool) {
        let factor = larger ? 1.2 : 1 / 1.2
        if tool == .spotting {
            if brush == .spot, let model, let i = selectedSpot, model.spots.indices.contains(i) {
                var spots = model.spots
                spots[i].radius = min(max(spots[i].radius * factor, 0.001), 0.1)
                model.setSpots(spots, action: "Spot Size")
            } else {
                spotSize = min(max(spotSize * factor, 0.001), 0.1)
            }
        } else if tool == .dodgeBurn {
            handSize = min(max(handSize * factor, 0.004), 0.3)
        }
    }

    /// What the last search found, said in the panel until the photograph changes.
    var dustNote: String?
    /// O: the marks hidden, to judge the print; H: only the handles and sources hidden.
    var linesHidden = false
    var handlesHidden = false
    /// How many times the chosen spot's source was asked again.
    private var sourceVariant = 0

    /// The chosen spot mended from the next good place round it.
    func otherSource() {
        guard let model, let i = selectedSpot, model.spots.indices.contains(i), pending == nil else { return }
        sourceVariant += 1
        let variant = sourceVariant, spot = model.spots[i]
        Task {
            guard let source = await model.findSpotSource(spot, variant: variant) else { return }
            var spots = model.spots
            guard spots.indices.contains(i), spots[i].centre == spot.centre else { return }
            spots[i].sourcePoint = source
            model.setSpots(spots, action: "Other Source")
        }
    }

    func findDust() {
        guard let model, !findingDust else { return }
        findingDust = true
        Task {
            defer { findingDust = false }
            guard let found = await model.findDust(sensitivity: sensitivity) else { return }
            // Found again: the last search's spots go, those placed by hand stay.
            let kept = model.spots.filter { !$0.found }
            model.setSpots(kept + found, action: "Find Dust")
            selectedSpot = nil
            dustNote = found.isEmpty ? "No dust found" : found.count == 1 ? "1 speck found" : "\(found.count) specks found"
        }
    }

    func clearFound() {
        guard let model else { return }
        model.setSpots(model.spots.filter { !$0.found }, action: "Clear Found Dust")
        selectedSpot = nil
    }

    // MARK: Keys

    /// Esc, Delete, Return, [ and ] while a tool is held. True if used.
    func key(_ event: NSEvent) -> Bool {
        guard tool != nil, event.type == .keyDown else { return false }
        switch event.keyCode {
        case 53: // Esc: the card being cut, else the choice, else the tool.
            if !draft.isEmpty { draft = [] } else if tool == .dodgeBurn, selectedMask != nil { selectedMask = nil }
            else if tool == .spotting, selectedSpot != nil || selectedHeal != nil { selectedSpot = nil; selectedHeal = nil } else { tool = nil }
            return true
        case 51, 117: // Delete
            if !draft.isEmpty { draft.removeLast(); return true }
            if tool == .dodgeBurn, selectedMask != nil { removeSelectedMask(); return true }
            if tool == .spotting, selectedSpot != nil { removeSelectedSpot(); return true }
            if tool == .spotting, selectedHeal != nil { removeSelectedHeal(); return true }
            return false
        case 36, 76: // Return closes the card.
            guard !draft.isEmpty else { return false }
            closeCard(flip: event.modifierFlags.contains(.option))
            return true
        default:
            switch event.charactersIgnoringModifiers {
            case "[": resize(larger: false); return true
            case "]": resize(larger: true); return true
            case "o", "O" where !event.modifierFlags.contains(.option):
                if !event.isARepeat { linesHidden.toggle() }
                return true
            case "h", "H" where !event.modifierFlags.contains(.option):
                if !event.isARepeat { handlesHidden.toggle() }
                return true
            default: return false
            }
        }
    }

    // MARK: The overlay

    /// What the canvas draws over the photograph for the tool held; nil without one.
    func overlay(masks: [LabMask], spots: [LabSpot], heals: [LabHeal]) -> RetouchOverlay? {
        guard let tool else { return nil }
        var overlay = RetouchOverlay()
        defer { if handlesHidden { overlay.handles = [] } }
        // O: the print without the marks, the tool still held; the brush's ring stays.
        if linesHidden {
            if let hover, tool == .spotting || shape == .hand {
                overlay.paths.append(.init(points: ring(hover, tool == .spotting ? spotSize : handSize), closed: true, ink: .brush))
            }
            return overlay
        }
        switch tool {
        case .dodgeBurn:
            for (i, mask) in masks.enumerated() {
                let chosen = i == selectedMask
                let ink: RetouchOverlay.Ink = chosen ? .selected : mask.enabled ? .outline : .off
                // A burn's outline is drawn whole, a dodge's dashed: which is which reads at a glance.
                let dashed = mask.stops < 0
                switch mask.kind {
                case .card:
                    overlay.paths.append(.init(points: Self.smoothClosed(mask.point), closed: true, ink: ink, fill: chosen && !mask.invert, dashed: dashed))
                case .wand:
                    overlay.paths.append(.init(points: ellipse(mask), closed: true, ink: ink, fill: chosen && !mask.invert, dashed: dashed))
                case .gradient:
                    guard mask.point.count == 2 else { continue }
                    let (a, b) = (mask.point[0], mask.point[1])
                    let (dx, dy) = ((b.x - a.x) * aspect.width, (b.y - a.y) * aspect.height)
                    let across = atan2(dy, dx) + .pi / 2
                    let reach = gradientReach
                    for end in [a, b] {
                        overlay.paths.append(.init(points: [offset(end, reach, across), offset(end, -reach, across)], closed: false, ink: ink,
                                                   dashed: end == b || dashed))
                    }
                    overlay.paths.append(.init(points: [a, b], closed: false, ink: ink, dashed: dashed))
                case .hand:
                    for stroke in mask.strokePoints {
                        overlay.paths.append(.init(points: stroke, closed: false, ink: ink, fill: chosen, dashed: dashed, thickness: mask.radius * 2))
                    }
                case .edges:
                    overlay.paths.append(.init(points: mask.point, closed: true, ink: ink, dashed: true))
                }
                if chosen { overlay.handles = handles(mask) }
            }
            if !draft.isEmpty {
                overlay.paths.append(.init(points: draft + (hover.map { [$0] } ?? []), closed: false, ink: .draft))
                overlay.handles = draft
            }
            if shape == .hand, let hover {
                overlay.paths.append(.init(points: ring(hover, handSize), closed: true, ink: .brush))
            }
        case .spotting:
            // Healed strokes: a hairline, the chosen one its width in red.
            for (i, heal) in heals.enumerated() {
                let points = heal.point
                if i == selectedHeal {
                    overlay.paths.append(.init(points: points, closed: false, ink: .selected, thickness: heal.radius * 2))
                } else if points.count == 1 {
                    overlay.paths.append(.init(points: ring(points[0], heal.radius), closed: true, ink: .off))
                } else {
                    overlay.paths.append(.init(points: points, closed: false, ink: .off))
                }
            }
            for heal in healsPending {
                overlay.paths.append(.init(points: heal.point, closed: false, ink: .draft, thickness: heal.radius * 2))
            }
            if !healing.isEmpty {
                overlay.paths.append(.init(points: healing, closed: false, ink: .draft, thickness: spotSize * 2))
            }
            for (i, spot) in spots.enumerated() {
                let chosen = i == selectedSpot
                let ink: RetouchOverlay.Ink = chosen ? .selected : spot.found ? .found : .outline
                if let end = spot.endPoint {
                    overlay.paths.append(.init(points: [spot.centre, end], closed: false, ink: ink, thickness: spot.radius * 2))
                } else {
                    overlay.paths.append(.init(points: ring(spot.centre, spot.radius), closed: true, ink: ink, dashed: spot.found && !chosen))
                }
                if chosen, !handlesHidden, let source = spot.sourcePoint {
                    overlay.paths.append(.init(points: ring(source, spot.radius), closed: true, ink: .source, dashed: true))
                    overlay.paths.append(.init(points: [source, spot.centre], closed: false, ink: .source, dashed: true))
                }
            }
            if let pending {
                overlay.paths.append(.init(points: ring(pending.centre, pending.radius), closed: true, ink: .draft, dashed: true))
            }
            if let hover {
                overlay.paths.append(.init(points: ring(hover, spotSize), closed: true, ink: .brush))
            }
        }
        return overlay
    }

}
