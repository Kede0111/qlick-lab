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
    var help: String { self == .heal ? "Heal: paint · source chosen for you" : "Spot: click · move the source" }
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
        case .hand: "Hand: paint · ⌥ to erase"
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
    /// Hand: what was rubbed out again (⌥ while painting), as `strokes`.
    var erase: [[[Double]]] = []
    /// For each rubbed-out stroke, how many strokes were painted before it: painting
    /// after it covers again.
    var eraseAt: [Int] = []
    /// The rubbing brush's half width (0: the hand's own).
    var eraseRadius = 0.0
    /// Each stroke's own half width, the brush's size when it was painted (missing: `radius`).
    var strokeRadii: [Double] = []
    /// Each rubbing out's own half width (missing: `eraseRadius`, else `radius`).
    var eraseRadii: [Double] = []
    var radius = 0.02
    var radii = [0.1, 0.1]
    var angle = 0.0
    var stops = 0.0
    /// The filter under the mask, in paper grades from the print's: + harder, − softer.
    var grade = 0.0
    var height = 0.01
    var invert = false
    var enabled = true
    /// A brushed mask's strokes keep to the tones they were painted over. Written only when on.
    private var keepToEdges: Bool?
    var keepsToEdges: Bool {
        get { keepToEdges == true }
        set { keepToEdges = newValue ? true : nil }
    }

    init(kind: MaskShape) { self.kind = kind; stops = kind.startingStops }

    enum CodingKeys: String, CodingKey { case kind, points, strokes, erase, eraseAt = "erase_at", eraseRadius = "erase_radius", strokeRadii = "stroke_radii", eraseRadii = "erase_radii", radius, radii, angle, stops, grade, height, invert, enabled, keepToEdges = "keep_to_edges" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        kind = (try? c.decodeIfPresent(MaskShape.self, forKey: .kind)) ?? .card
        // A point cut short (a damaged file, or one changed by hand) is left out. A stroke with none left stays,
        // empty: `strokeRadii` and `eraseAt` count the strokes.
        points = ((try? c.decodeIfPresent([[Double]].self, forKey: .points)) ?? []).wholePoints
        strokes = ((try? c.decodeIfPresent([[[Double]]].self, forKey: .strokes)) ?? []).map(\.wholePoints)
        erase = ((try? c.decodeIfPresent([[[Double]]].self, forKey: .erase)) ?? []).map(\.wholePoints)
        eraseAt = (try? c.decodeIfPresent([Int].self, forKey: .eraseAt)) ?? []
        eraseRadius = (try? c.decodeIfPresent(Double.self, forKey: .eraseRadius)) ?? 0
        strokeRadii = (try? c.decodeIfPresent([Double].self, forKey: .strokeRadii)) ?? []
        eraseRadii = (try? c.decodeIfPresent([Double].self, forKey: .eraseRadii)) ?? []
        radius = (try? c.decodeIfPresent(Double.self, forKey: .radius)) ?? 0.02
        radii = (try? c.decodeIfPresent([Double].self, forKey: .radii)).flatMap { $0.count == 2 ? $0 : nil } ?? [0.1, 0.1]
        angle = (try? c.decodeIfPresent(Double.self, forKey: .angle)) ?? 0
        stops = (try? c.decodeIfPresent(Double.self, forKey: .stops)) ?? 0
        grade = (try? c.decodeIfPresent(Double.self, forKey: .grade)) ?? 0
        height = (try? c.decodeIfPresent(Double.self, forKey: .height)) ?? 0.01
        invert = (try? c.decodeIfPresent(Bool.self, forKey: .invert)) ?? false
        enabled = (try? c.decodeIfPresent(Bool.self, forKey: .enabled)) ?? true
        keepsToEdges = (try? c.decodeIfPresent(Bool.self, forKey: .keepToEdges)) ?? false
    }

    var point: [CGPoint] {
        get { points.map { CGPoint(x: $0[0], y: $0[1]) } }
        set { points = newValue.map { [Double($0.x), Double($0.y)] } }
    }
    var strokePoints: [[CGPoint]] { strokes.map { $0.map { CGPoint(x: $0[0], y: $0[1]) } } }

    /// Stroke `j`'s half width: its own, else the mask's.
    func strokeWidth(_ j: Int) -> Double {
        strokeRadii.indices.contains(j) && strokeRadii[j] > 0 ? strokeRadii[j] : radius
    }
    /// A stroke painted at `width`: the brush's size now, the strokes before keeping theirs.
    mutating func addStroke(_ stroke: [[Double]], width: Double) {
        while strokeRadii.count < strokes.count { strokeRadii.append(radius) }
        strokes.append(stroke)
        strokeRadii.append(width)
    }
    /// A rubbing out from `point` at `width`, after the strokes painted so far.
    mutating func addErase(at point: CGPoint, width: Double) {
        let before = eraseRadius > 0 ? eraseRadius : radius
        while eraseRadii.count < erase.count { eraseRadii.append(before) }
        erase.append([[point.x, point.y]])
        eraseRadii.append(width)
        eraseAt.append(strokes.count)
    }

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
        source = (try? c.decodeIfPresent([Double].self, forKey: .source)).flatMap { $0.count == 2 ? $0 : nil }
        end = (try? c.decodeIfPresent([Double].self, forKey: .end)).flatMap { $0.count == 2 ? $0 : nil }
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

/// A stroke of the healing brush (`heal::Heal`): its dabs, its size, and where it is copied
/// from. The engine takes the place from there and blends it into the light round it.
struct LabHeal: Codable, Equatable, Sendable {
    var points: [[Double]] = []
    var radius = 0.01
    /// From the stroke to its source, chosen by the lab, as fractions of the frame's width and
    /// height; nil: the engine looks for one.
    var sourceOffset: [Double]?

    init(points: [CGPoint], radius: Double) { self.points = points.map { [$0.x, $0.y] }; self.radius = radius }

    enum CodingKeys: String, CodingKey { case points, radius, sourceOffset = "source_offset" }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        points = ((try? c.decodeIfPresent([[Double]].self, forKey: .points)) ?? []).wholePoints
        radius = (try? c.decodeIfPresent(Double.self, forKey: .radius)) ?? 0.01
        sourceOffset = (try? c.decodeIfPresent([Double].self, forKey: .sourceOffset)).flatMap { $0.count == 2 ? $0 : nil }
    }
    var point: [CGPoint] { points.compactMap { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil } }
}

private extension [[Double]] {
    /// The points that have both their coordinates.
    var wholePoints: [[Double]] { filter { $0.count == 2 } }
}

extension JSONValue {
    /// Whether every point of these masks, spots or heals has both its coordinates.
    fileprivate var pointsAreWhole: Bool {
        func whole(_ value: JSONValue, _ depth: Int) -> Bool {
            guard case .array(let items) = value else { return false }
            return depth == 0 ? items.count == 2 && items.allSatisfy { if case .number = $0 { true } else { false } } : items.allSatisfy { whole($0, depth - 1) }
        }
        let depths = ["radii": 0, "source": 0, "end": 0, "source_offset": 0, "points": 1, "strokes": 2, "erase": 2]
        return array.allSatisfy { item in depths.allSatisfy { item[$0.key] == .null || whole(item[$0.key], $0.value) } }
    }

    /// Settings read from a file whose retouching holds a point cut short, without it: the engine refuses them whole.
    mutating func mendRetouching() {
        func mended<T: Codable>(_ path: String, _ type: [T].Type) -> JSONValue? {
            let value = self[path]
            return value.pointsAreWhole ? nil : .encoding(value.decoded(type) ?? [])
        }
        if let masks = mended(EditorModel.masksPath, [LabMask].self) { self[EditorModel.masksPath] = masks }
        if let spots = mended(EditorModel.spotsPath, [LabSpot].self) { self[EditorModel.spotsPath] = spots }
        if let heals = mended(EditorModel.healsPath, [LabHeal].self) { self[EditorModel.healsPath] = heals }
    }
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
    nonisolated static let masksPath = "dodge_burn.masks", spotsPath = "spotting.spots", healsPath = "spotting.heals"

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

    /// The helper's source for a heal stroke, as the offset from it.
    func findHealSource(_ heal: LabHeal, variant: Int = 0) async -> [Double]? {
        guard let source, let engine else { return nil }
        var command: [String: JSONValue] = [
            "command": EngineCommand.findHealSource.json, "input": .string(source.path), "source_generation": .number(Double(sourceGeneration)),
            "params": renderState.params, "points": .encoding(heal.points), "radius": .number(heal.radius),
        ]
        if variant > 0 { command["variant"] = .number(Double(variant)) }
        guard let (_, result) = try? await engine.request(command) else { return nil }
        let found = result["offset"].array.map(\.double)
        return found.count == 2 && found.allSatisfy(\.isFinite) ? found : nil
    }

    /// What the masks cover (`selected` alone, or all in use), as the engine draws it: one byte a cell.
    func maskCoverage(_ masks: [LabMask], selected: Int?) async -> (bytes: [UInt8], width: Int, height: Int)? {
        guard let engine, imageSize.width > 0, imageSize.height > 0 else { return nil }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-mask-\(UUID().uuidString).gray")
        defer { try? FileManager.default.removeItem(at: file) }
        var command: [String: JSONValue] = [
            "command": EngineCommand.maskCoverage.json, "masks": .encoding(masks),
            "width": .number(Double(imageSize.width.rounded())), "height": .number(Double(imageSize.height.rounded())),
            "output": .string(file.path),
        ]
        // Strokes that keep to edges follow the photograph's.
        if let source, masks.contains(where: \.keepsToEdges) {
            command["input"] = .string(source.path)
            command["source_generation"] = .number(Double(sourceGeneration))
            command["params"] = renderState.params
        }
        if let selected { command["selected"] = .number(Double(selected)) }
        guard let (_, result) = try? await engine.request(command) else { return nil }
        let (width, height) = (Int(result["width"].double), Int(result["height"].double))
        guard width > 0, height > 0, let data = try? Data(contentsOf: file), data.count == width * height else { return nil }
        return ([UInt8](data), width, height)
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
