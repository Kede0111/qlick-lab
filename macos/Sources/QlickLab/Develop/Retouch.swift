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
    var erasePoints: [[CGPoint]] { erase.map { $0.map { CGPoint(x: $0[0], y: $0[1]) } } }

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
        /// Only the band, no line along it.
        var bare = false
        /// With `thickness`: the band's outline only, no safelight over it.
        var outlined = false
    }
    var paths: [Path] = []
    var handles: [CGPoint] = []
    /// What the masks cover, painted as the overlay shows it, over the whole frame; with
    /// `grey`, the photograph under it is shown without its colour.
    var coverage: CGImage?
    var grey = false

    static func == (a: Self, b: Self) -> Bool {
        a.paths == b.paths && a.handles == b.handles && a.coverage === b.coverage && a.grey == b.grey
    }
}

/// How the masks' overlay shows what they cover (⇧O goes round them).
enum MaskView: String, CaseIterable, Sendable, Identifiable {
    case colour, colourOnGrey, white, onBlack, onWhite
    var id: String { rawValue }
    var title: String {
        switch self {
        case .colour: "Colour"
        case .colourOnGrey: "Colour on Grey"
        case .white: "White on Black"
        case .onBlack: "Print on Black"
        case .onWhite: "Print on White"
        }
    }
}

/// The overlay's colour: the safelight's red first.
enum MaskTint: String, CaseIterable, Sendable, Identifiable {
    case red, amber, green, white
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var rgb: (Double, Double, Double) {
        switch self {
        case .red: (0.86, 0.1, 0.12)
        case .amber: (0.95, 0.6, 0.1)
        case .green: (0.2, 0.8, 0.35)
        case .white: (1, 1, 1)
        }
    }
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
            if tool != nil { model?.lab.annotating = false; model?.lab.developLoupe = false; model?.lab.pickingWhite = false }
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
    var selectedHeal: Int? {
        didSet {
            if selectedHeal != nil, selectedSpot != nil { selectedSpot = nil }
        }
    }
    /// The healing stroke being painted.
    var healing: [CGPoint] = []
    /// The card being cut: its points so far.
    var draft: [CGPoint] = []
    /// The pointer over the photograph, for the brush's ring and the card's next edge.
    var hover: CGPoint?
    /// A new spot's size, and the hand's.
    var spotSize = UserDefaults.standard.object(forKey: "qlick.spotSize") as? Double ?? 0.004 {
        didSet { UserDefaults.standard.set(spotSize, forKey: "qlick.spotSize") }
    }
    var handSize = UserDefaults.standard.object(forKey: "qlick.handSize") as? Double ?? 0.05 {
        didSet { UserDefaults.standard.set(handSize, forKey: "qlick.handSize") }
    }
    /// The feather a new brushed mask starts with.
    var handKeepsToEdges = UserDefaults.standard.bool(forKey: "qlick.handKeepsToEdges") {
        didSet { UserDefaults.standard.set(handKeepsToEdges, forKey: "qlick.handKeepsToEdges") }
    }
    var handFeather = UserDefaults.standard.object(forKey: "qlick.handFeather") as? Double ?? 0.02 {
        didSet { UserDefaults.standard.set(handFeather, forKey: "qlick.handFeather") }
    }
    /// A spot waiting for its source.
    var pending: LabSpot?
    /// A heal stroke waiting for its source.
    var pendingHeal: LabHeal?
    @ObservationIgnored private var drag: Drag?
    @ObservationIgnored private var lastSpot: CGPoint?
    @ObservationIgnored private var lastHeal: CGPoint?
    @ObservationIgnored private var lastHand: CGPoint?

    private enum Drag {
        /// A new wand, gradient or hand stroke, from where it began.
        case create(Int, from: CGPoint)
        case handle(Int, Int, original: LabMask)
        case move(Int, from: CGPoint, original: LabMask)
        /// The whole mask turned about its middle, from where the drag began.
        case rotate(Int, from: CGPoint, original: LabMask)
        /// A card grown or shrunk about its middle from a corner of its box, a wand from its outline.
        case scale(Int, from: CGPoint, original: LabMask)
        /// A wand's softness, from its outer ring.
        case feather(Int)
        case stroke(Int)
        /// ⌥ held with the brush: rubbing out.
        case erase(Int)
        case spot(Int, from: CGPoint, original: LabSpot)
        /// A spot's circle grown or shrunk from its edge.
        case resizeSpot(Int)
        case source(Int)
        /// A gradient's end line moved along its axis.
        case gradientEnd(Int, Int, from: CGPoint, original: LabMask)
        case heal
        /// A heal carried elsewhere, whole.
        case healMove(Int, from: CGPoint, original: LabHeal)
    }

    /// Another photograph: nothing of this one's stays chosen.
    func photographChanged() {
        selectedMask = nil; selectedSpot = nil; selectedHeal = nil; draft = []; pending = nil; pendingHeal = nil; lastSpot = nil; lastHeal = nil; lastHand = nil
        healing = []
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
    private enum GradientPart { case end(Int), centre, body }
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
    /// How far a gradient's lines reach either side of its middle, in long sides.
    private let gradientReach = 0.6

    // MARK: Grips

    /// What a press on the chosen mask does there.
    private enum Grip: Equatable { case handle(Int), rotate, feather, scale, gradientEnd(Int), body }

    /// The middle of a mask's points, for turning and growing it.
    /// A mask's pin: where it is chosen and carried from, all a mask not chosen shows.
    private func pin(_ mask: LabMask) -> CGPoint? {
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

    private func middle(_ mask: LabMask) -> CGPoint {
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
    private func cardCorners(_ mask: LabMask) -> [CGPoint] {
        let box = cardBox(mask)
        return [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
    }
    /// A wand's softness ring: as far out as its edge fades.
    private func featherReach(_ mask: LabMask) -> Double { max(mask.height * 2, onScreen(8)) }
    private func featherHandle(_ mask: LabMask) -> CGPoint? {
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

    private func grip(_ mask: LabMask, _ p: CGPoint) -> Grip? {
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
    private func handles(_ mask: LabMask) -> [CGPoint] {
        switch mask.kind {
        case .card: mask.point
        case .gradient: mask.point.count == 2 ? [middle(mask)] : []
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

    // MARK: The canvas

    var markCursor: NSCursor { cursor }
    @ObservationIgnored private var cursor = NSCursor.arrow

    /// What the pointer would do here, as its look.
    private func cursorHere() -> NSCursor {
        switch tool {
        case .spotting:
            if let drag {
                switch drag {
                case .healMove, .spot, .source: return .closedHand
                case .resizeSpot: return Self.growCursor
                default: return .crosshair
                }
            }
            // Over a heal: a hand to carry it, ⌥ scissors to take it away.
            if brush == .heal, hoveredHeal != nil, let hover, let model {
                if NSEvent.modifierFlags.contains(.option) { return Self.cutCursor }
                if held(model.heals, hover) != nil { return .openHand }
            }
            // Over a spot, as over a heal: its edge grows it, its source and itself are carried, ⌥ cuts it.
            if brush == .spot, let hover, let model {
                let spots = model.spots
                let option = NSEvent.modifierFlags.contains(.option)
                if !option, let i = selectedSpot, spots.indices.contains(i) {
                    if onSpotEdge(spots[i], hover) { return Self.growCursor }
                    if let source = spots[i].sourcePoint, distance(source, hover) < max(spots[i].radius, onScreen(6)) { return .openHand }
                }
                if hoveredSpot != nil { return option ? Self.cutCursor : .openHand }
            }
            return .crosshair
        case nil: return .arrow
        case .dodgeBurn:
            if let drag {
                switch drag {
                case .move: return .closedHand
                case .handle(let i, let h, _):
                    // A card's point or a wand's middle carried in a closed hand; a wand's edge keeps its look.
                    if let model, model.masks.indices.contains(i), model.masks[i].kind == .wand, h != 0 { return cursor }
                    return .closedHand
                case .rotate: return Self.turnCursor
                case .stroke, .erase: return brushCursor
                case .create: return .crosshair
                default: return cursor
                }
            }
            // ⌥ with the brush: it rubs out wherever it is, over a grip too.
            if shape == .hand, optionHeld { return Self.minusCursor }
            guard draft.isEmpty, let hover, let model else { return shape == .hand ? brushCursor : .crosshair }
            let masks = model.masks
            let flags = NSEvent.modifierFlags
            if let i = selectedMask, masks.indices.contains(i), let grip = grip(masks[i], hover) {
                let mask = masks[i]
                // ⌘⌥: a copy carried away.
                if flags.contains(.command), flags.contains(.option), grip == .body || mask.kind == .gradient { return .dragCopy }
                switch grip {
                case .handle(let h):
                    // What carries shows a hand, the wand's edges grow, ⌥ over a card's point takes it away.
                    switch mask.kind {
                    case .gradient: return .openHand
                    case .wand: return h == 0 ? .openHand : Self.growCursor
                    case .card: return flags.contains(.option) ? Self.cutCursor : .openHand
                    default: return .crosshair
                    }
                case .rotate: return Self.turnCursor
                case .feather: return Self.softCursor
                case .scale: return Self.growCursor
                case .gradientEnd: return Self.slideCursor
                case .body:
                    // The brush paints on over its own mask: its pin, if under it, still carries.
                    if !(shape == .hand && mask.kind == .hand) { return .openHand }
                }
            }
            // A pin: a hand to carry it.
            if let i = hoveredPin, masks.indices.contains(i), masks[i].kind != .edges { return .openHand }
            // Another mask under the pointer: a press chooses it and carries it (the edges only chosen).
            if let i = hoveredMask, masks.indices.contains(i), shape != .hand { return masks[i].kind == .edges ? .pointingHand : .openHand }
            return shape == .hand ? brushCursor : .crosshair
        }
    }
    /// The mask under the pointer, outlined brighter.
    var hoveredMask: Int?
    /// The heal under the pointer, its place shown.
    var hoveredHeal: Int?
    /// The spot under the pointer, outlined brighter.
    var hoveredSpot: Int?
    /// The mask whose pin is under the pointer: what it covers is shown.
    var hoveredPin: Int?
    /// ⌥ held: the brush takes away.
    var optionHeld = false
    /// The brush's ring: the width the next stroke or rubbing out takes; each stroke keeps its own.
    private var brushRadius: Double { handSize }

    /// ⌥ pressed or let go: the pointer's look follows at once, and a brush at work
    /// turns between painting and rubbing out without lifting.
    func modifiersChanged() {
        let option = NSEvent.modifierFlags.contains(.option)
        if optionHeld != option { optionHeld = option; brushTurned(option: option) }
        guard tool != nil else { return }
        refreshCursorNow()
    }

    /// ⌥ held, the brush rubs out; let go, it paints again, on the same mask and in the
    /// same undo step, from where the brush is. A shape other than a brushed one is only
    /// rubbed out: let go, the brush rests until ⌥ again.
    private func brushTurned(option: Bool) {
        guard let model, let drag, let at = hover else { return }
        var masks = model.masks
        switch drag {
        case .stroke(let i) where option:
            guard masks.indices.contains(i) else { return }
            masks[i].addErase(at: at, width: handSize)
            self.drag = .erase(i)
        case .erase(let i) where !option:
            guard masks.indices.contains(i), masks[i].kind == .hand else { return }
            masks[i].addStroke([[at.x, at.y]], width: handSize)
            self.drag = .stroke(i)
        case .erase(let i) where option:
            // ⌥ again over a shape: a new rubbing from here, not a line across the pause.
            guard masks.indices.contains(i) else { return }
            masks[i].addErase(at: at, width: handSize)
        default: return
        }
        model.setMasks(masks)
    }

    func markMoved(to point: CGPoint?) {
        if hover != point { hover = point }
        if drag == nil, tool == .dodgeBurn, let model {
            let masks = model.masks
            let under = point.flatMap { p in masks.indices.reversed().first { masks[$0].enabled && covers(masks[$0], p) } }
            if hoveredMask != under { hoveredMask = under }
            let pinned = point.flatMap { p in masks.indices.reversed().first { pin(masks[$0]).map { distance($0, p) < onScreen(8) } ?? false } }
            if hoveredPin != pinned { hoveredPin = pinned }
        }
        if drag == nil, tool == .spotting, brush == .heal, let model {
            let heals = model.heals
            let under = point.flatMap { p in heals.indices.reversed().first { hits(heals[$0], p) } }
            if hoveredHeal != under { hoveredHeal = under }
        } else if hoveredHeal != nil {
            hoveredHeal = nil
        }
        if drag == nil, tool == .spotting, brush == .spot, let model {
            let spots = model.spots
            let under = point.flatMap { p in spots.indices.reversed().first { onSpot(spots[$0], p) } }
            if hoveredSpot != under { hoveredSpot = under }
        } else if drag == nil, hoveredSpot != nil {
            hoveredSpot = nil
        }
        let next = cursorHere()
        if next !== cursor { cursor = next; model?.canvasScale.refreshCursor() }
    }

    /// A cursor from a symbol, white with a dark edge, its hot spot in the middle.
    private static func symbolCursor(_ name: String) -> NSCursor {
        let size = NSSize(width: 22, height: 22)
        let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
        guard let symbol = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(config) else { return .crosshair }
        func tinted(_ color: NSColor) -> NSImage {
            NSImage(size: symbol.size, flipped: false) { rect in symbol.draw(in: rect); color.set(); rect.fill(using: .sourceAtop); return true }
        }
        let white = tinted(.white), dark = tinted(NSColor(white: 0, alpha: 0.85))
        let image = NSImage(size: size, flipped: false) { _ in
            let origin = NSPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2)
            for dx in [-1.0, 0, 1] { for dy in [-1.0, 0, 1] where dx != 0 || dy != 0 {
                dark.draw(at: NSPoint(x: origin.x + dx, y: origin.y + dy), from: .zero, operation: .sourceOver, fraction: 1)
            } }
            white.draw(at: origin, from: .zero, operation: .sourceOver, fraction: 1)
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }
    /// The brush's pointer: + paints, − (⌥ held) rubs out.
    private var brushCursor: NSCursor { optionHeld ? Self.minusCursor : Self.plusCursor }
    private static let plusCursor = symbolCursor("plus")
    private static let minusCursor = symbolCursor("minus")
    private static let turnCursor = symbolCursor("arrow.clockwise")
    private static let cutCursor = symbolCursor("scissors")
    private static let softCursor = symbolCursor("circle.dotted")
    private static let growCursor = symbolCursor("arrow.up.left.and.arrow.down.right")
    private static let slideCursor = symbolCursor("arrow.up.and.down")

    private func inFrame(_ p: CGPoint) -> Bool { (0...1).contains(p.x) && (0...1).contains(p.y) }

    func markDown(at p: CGPoint, modifiers: NSEvent.ModifierFlags, clicks: Int) {
        guard let model, model.canChangeEdits else { NSSound.beep(); return }
        // The press says whether ⌥ is held, should its key have been missed.
        let option = modifiers.contains(.option)
        if optionHeld != option { optionHeld = option }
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
        case .healMove(let i, let from, let original):
            var heals = model.heals
            guard heals.indices.contains(i) else { return }
            let (dx, dy) = (p.x - from.x, p.y - from.y)
            heals[i].points = original.points.map { [$0[0] + dx, $0[1] + dy] }
            // Somewhere else, the lab chooses where to copy it from again.
            heals[i].sourceOffset = dx == 0 && dy == 0 ? original.sourceOffset : nil
            model.setHeals(heals)
        case .heal:
            guard let last = healing.last else { return }
            if distance(last, p) >= spotSize * 0.25 { healing.append(p) }
        case .erase(let i):
            // ⌥ let go over a shape that is not brushed: the brush rests.
            if !modifiers.contains(.option), model.masks.indices.contains(i), model.masks[i].kind != .hand { return }
            var masks = model.masks
            guard masks.indices.contains(i), var stroke = masks[i].erase.last else { return }
            if let last = stroke.last, distance(CGPoint(x: last[0], y: last[1]), p) < handSize * 0.3 { return }
            stroke.append([p.x, p.y])
            masks[i].erase[masks[i].erase.count - 1] = stroke
            model.setMasks(masks)
        case .rotate(let i, let from, let original):
            var masks = model.masks
            guard masks.indices.contains(i) else { return }
            let centre = middle(original)
            let start = atan2((from.y - centre.y) * aspect.height, (from.x - centre.x) * aspect.width)
            let now = atan2((p.y - centre.y) * aspect.height, (p.x - centre.x) * aspect.width)
            var turn = now - start
            if original.kind == .wand {
                var angle = original.angle + turn * 180 / .pi
                // ⇧: in fifteen-degree steps.
                if modifiers.contains(.shift) { angle = (angle / 15).rounded() * 15 }
                masks[i].angle = angle.truncatingRemainder(dividingBy: 360)
            } else {
                if modifiers.contains(.shift) {
                    if original.kind == .gradient, original.point.count == 2 {
                        // ⇧: the gradient level, upright or at an eighth of a turn.
                        let (a, b) = (original.point[0], original.point[1])
                        let was = atan2((b.y - a.y) * aspect.height, (b.x - a.x) * aspect.width)
                        let step = Double.pi / 4
                        turn = ((was + turn) / step).rounded() * step - was
                    } else {
                        let step = Double.pi / 12
                        turn = (turn / step).rounded() * step
                    }
                }
                masks[i].point = original.point.map { q in
                    let (dx, dy) = ((q.x - centre.x) * aspect.width, (q.y - centre.y) * aspect.height)
                    let (x, y) = (dx * cos(turn) - dy * sin(turn), dx * sin(turn) + dy * cos(turn))
                    return CGPoint(x: centre.x + x / aspect.width, y: centre.y + y / aspect.height)
                }
            }
            model.setMasks(masks)
        case .scale(let i, let from, let original):
            var masks = model.masks
            guard masks.indices.contains(i) else { return }
            let centre = middle(original)
            let k = max(distance(centre, p), onScreen(4)) / max(distance(centre, from), 1e-9)
            if original.kind == .wand {
                // ⇧ or not, a wand keeps its proportions when taken by its outline.
                masks[i].radii = original.radii.map { max($0 * k, onScreen(3)) }
            } else {
                masks[i].point = original.point.map { CGPoint(x: centre.x + ($0.x - centre.x) * k, y: centre.y + ($0.y - centre.y) * k) }
            }
            model.setMasks(masks)
        case .feather(let i):
            var masks = model.masks
            guard masks.indices.contains(i), let centre = masks[i].point.first else { return }
            let theta = masks[i].angle * .pi / 180 - .pi / 2
            let (dx, dy) = ((p.x - centre.x) * aspect.width, (p.y - centre.y) * aspect.height)
            let along = dx * cos(theta) + dy * sin(theta)
            masks[i].height = min(max((along - masks[i].radii[1]) / 2, 0.001), 0.12)
            model.setMasks(masks)
        case .stroke(let i):
            var masks = model.masks
            guard masks.indices.contains(i), var stroke = masks[i].strokes.last else { return }
            // Points a fraction of the brush apart: enough for a smooth stroke, few for the file.
            if let last = stroke.last, distance(CGPoint(x: last[0], y: last[1]), p) < masks[i].strokeWidth(masks[i].strokes.count - 1) * 0.3 { return }
            stroke.append([p.x, p.y])
            masks[i].strokes[masks[i].strokes.count - 1] = stroke
            model.setMasks(masks)
        case .handle(let i, let h, let original):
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
                guard let centre = original.point.first else { return }
                if h == 0 {
                    masks[i].points[0] = [p.x, p.y]
                } else {
                    // An edge handle: its own axis, about the middle; ⇧ keeps the proportions,
                    // ⌥ leaves the opposite edge where it is.
                    let axis = (h - 1) % 2, sign = h <= 2 ? 1.0 : -1.0
                    let theta = original.angle * .pi / 180 + (axis == 1 ? .pi / 2 : 0)
                    let (ex, ey) = (cos(theta) * sign, sin(theta) * sign)
                    let (dx, dy) = ((p.x - centre.x) * aspect.width, (p.y - centre.y) * aspect.height)
                    let along = dx * ex + dy * ey
                    let old = max(original.radii[axis], 1e-9)
                    let least = onScreen(3)
                    if modifiers.contains(.shift) {
                        let k = max(along, least) / old
                        masks[i].radii = original.radii.map { max($0 * k, least) }
                        masks[i].points = original.points
                    } else if modifiers.contains(.option) {
                        let radius = max((along + old) / 2, least)
                        let shift = radius - old
                        masks[i].radii[axis] = radius
                        masks[i].point = [offset(centre, shift, theta + (sign < 0 ? .pi : 0))]
                    } else {
                        masks[i].radii[axis] = max(along, least)
                        masks[i].points = original.points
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
            // What the brush rubbed out goes with it.
            moved.erase = original.erase.map { $0.map { [$0[0] + dx, $0[1] + dy] } }
            masks[i] = moved
            model.setMasks(masks)
        case .spot(let i, let from, let original):
            var spots = model.spots
            guard spots.indices.contains(i) else { return }
            spots[i].centre = CGPoint(x: original.x + p.x - from.x, y: original.y + p.y - from.y)
            if let end = original.end { spots[i].end = [end[0] + p.x - from.x, end[1] + p.y - from.y] }
            model.setSpots(spots)
        case .resizeSpot(let i):
            var spots = model.spots
            guard spots.indices.contains(i) else { return }
            spots[i].radius = min(max(distance(spots[i].centre, p), 0.001), 0.1)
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
        case .handle, .move, .rotate, .scale, .feather, .erase:
            model.endInteraction(action: "Dodge & Burn")
        case .gradientEnd:
            model.endInteraction(action: "Dodge & Burn")
        case .spot, .source:
            model.endInteraction(action: "Spotting")
        case .resizeSpot:
            model.endInteraction(action: "Spot Size")
        case .heal:
            finishHeal(model: model)
        case .healMove:
            model.endInteraction(action: "Move Heal")
        }
        refreshCursorNow()
    }

    private func refreshCursorNow() {
        let next = cursorHere()
        if next !== cursor { cursor = next }
        model?.canvasScale.refreshCursor()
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
        let pinned = masks.indices.reversed().first(where: { pin(masks[$0]).map { distance($0, p) < onScreen(8) } ?? false })
        // The chosen mask's grips first, then any mask under the click, the last drawn on top.
        if let i = selectedMask, masks.indices.contains(i), !(shape == .hand && flip) {
            let mask = masks[i]
            // A double-click: a wand to fill the frame, a point added to a card's edge.
            if clicks >= 2, mask.kind == .wand, covers(mask, p) {
                change(i, action: "Wand to Frame") {
                    $0.point = [CGPoint(x: 0.5, y: 0.5)]
                    $0.radii = [aspect.width / 2, aspect.height / 2]
                    $0.angle = 0
                }
                return
            }
            if clicks >= 2, mask.kind == .card, mask.point.count >= 3 {
                let points = mask.point
                let near = points.indices.min { a, b in
                    segmentDistance(points[a], points[(a + 1) % points.count], p) < segmentDistance(points[b], points[(b + 1) % points.count], p)
                }
                if let k = near, segmentDistance(points[k], points[(k + 1) % points.count], p) < onScreen(14) {
                    change(i, action: "Add Point") { $0.point.insert(p, at: k + 1) }
                    return
                }
            }
            // Another mask's pin over the chosen one's body: the pin is taken, as its hand says.
            if let grip = grip(mask, p), !(grip == .body && pinned != nil && pinned != i) {
                // ⌘⌥: a copy, moved away.
                if modifiers.contains(.command), modifiers.contains(.option), grip == .body || mask.kind == .gradient {
                    model.beginInteraction()
                    model.setMasks(masks + [mask])
                    selectedMask = masks.count
                    drag = .move(masks.count, from: p, original: mask)
                    return
                }
                switch grip {
                case .handle(let h):
                    // ⌥ on a card's point takes it away.
                    if mask.kind == .card, modifiers.contains(.option) {
                        if mask.points.count > 3 { change(i, action: "Remove Point") { $0.points.remove(at: h) } } else { NSSound.beep() }
                        return
                    }
                    model.beginInteraction()
                    // A gradient's middle, or a wand's: the whole mask carried, what was rubbed out with it.
                    drag = mask.kind == .gradient || (mask.kind == .wand && h == 0) ? .move(i, from: p, original: mask) : .handle(i, h, original: mask)
                case .rotate: model.beginInteraction(); drag = .rotate(i, from: p, original: mask)
                case .feather: model.beginInteraction(); drag = .feather(i)
                case .scale: model.beginInteraction(); drag = .scale(i, from: p, original: mask)
                case .gradientEnd(let h): model.beginInteraction(); drag = .gradientEnd(i, h, from: p, original: mask)
                case .body:
                    // The hand paints on over its own mask; ⌥ rubs out.
                    if mask.kind == .hand, shape == .hand { break }
                    model.beginInteraction(); drag = .move(i, from: p, original: mask)
                }
                if drag != nil { refreshCursorNow(); return }
            }
        }
        // A mask's pin chooses it, and carries it.
        if !(shape == .hand && flip), let i = pinned {
            selectedMask = i
            if masks[i].kind != .edges { model.beginInteraction(); drag = .move(i, from: p, original: masks[i]) }
            return
        }
        let order = masks.indices.reversed().sorted { a, b in a == selectedMask && b != selectedMask }
        if !(shape == .hand && flip), !(shape == .hand && selectedMask.map { masks.indices.contains($0) && masks[$0].kind == .hand } == true),
           let i = order.first(where: { masks[$0].enabled && covers(masks[$0], p) }) {
            // Its grips work at once: a gradient turns by its middle line on the first press.
            if i != selectedMask, masks[i].kind != .edges, grip(masks[i], p) != nil {
                selectedMask = i
                maskDown(p, modifiers: modifiers, clicks: 1, model: model)
                return
            }
            selectedMask = i
            if masks[i].kind != .edges { model.beginInteraction(); drag = .move(i, from: p, original: masks[i]) }
            return
        }
        // A press beside the photograph, on nothing: the tool is put down, its marks with it.
        if !inFrame(p) { tool = nil; return }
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
            // ⌥: the brush takes away from the chosen mask (or the one under it), whatever its shape.
            if flip {
                let target = selectedMask.flatMap { masks.indices.contains($0) && masks[$0].kind != .edges ? $0 : nil }
                    ?? masks.indices.reversed().first { masks[$0].kind != .edges && covers(masks[$0], p) }
                guard let i = target else { NSSound.beep(); return }
                selectedMask = i
                model.beginInteraction()
                var all = masks
                all[i].addErase(at: p, width: handSize)
                model.setMasks(all)
                drag = .erase(i)
                return
            }
            model.beginInteraction()
            if let i = selectedMask, masks.indices.contains(i), masks[i].kind == .hand {
                var all = masks
                // ⇧: a straight stroke from where the last ended.
                if modifiers.contains(.shift), let last = lastHand {
                    all[i].addStroke([[last.x, last.y], [p.x, p.y]], width: handSize)
                } else {
                    all[i].addStroke([[p.x, p.y]], width: handSize)
                }
                model.setMasks(all)
                drag = .stroke(i)
            } else {
                mask.radius = handSize
                mask.height = handFeather
                mask.keepsToEdges = handKeepsToEdges
                mask.addStroke([[p.x, p.y]], width: handSize)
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

    /// A copy of mask `i`, on top of it and chosen.
    func duplicateMask(_ i: Int) {
        guard let model else { return }
        let masks = model.masks
        guard masks.indices.contains(i), masks[i].kind != .edges else { return }
        model.setMasks(masks + [masks[i]], action: "Duplicate Dodge & Burn")
        selectedMask = masks.count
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
        // ⌥-click on a spot takes it away.
        if modifiers.contains(.option) {
            if let i = spots.indices.reversed().first(where: { onSpot(spots[$0], p) }) {
                selectedSpot = i
                removeSelectedSpot()
                hoveredSpot = nil
            }
            return
        }
        // The chosen spot's edge grows or shrinks it.
        if let i = selectedSpot, spots.indices.contains(i), onSpotEdge(spots[i], p) {
            model.beginInteraction(); drag = .resizeSpot(i); refreshCursorNow(); return
        }
        // The chosen spot's source, then any spot under the click.
        if let i = selectedSpot, spots.indices.contains(i), let source = spots[i].sourcePoint,
           distance(source, p) < max(spots[i].radius, onScreen(6)) {
            model.beginInteraction(); drag = .source(i); refreshCursorNow(); return
        }
        if let i = spots.indices.reversed().first(where: { onSpot(spots[$0], p) }) {
            selectedSpot = i
            model.beginInteraction(); drag = .spot(i, from: p, original: spots[i])
            refreshCursorNow()
            return
        }
        if !inFrame(p) { tool = nil; return }
        guard pending == nil else { return }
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

    /// A press there takes the spot: on its circle, or near its middle when it is small.
    private func onSpot(_ spot: LabSpot, _ p: CGPoint) -> Bool { distance(spot.centre, p) < max(spot.radius, onScreen(6)) }
    /// On a round spot's edge, large enough on screen that its middle still carries it.
    private func onSpotEdge(_ spot: LabSpot, _ p: CGPoint) -> Bool {
        spot.end == nil && spot.radius > onScreen(12) && abs(distance(spot.centre, p) - spot.radius) < onScreen(5)
    }

    /// The healing brush: a click or a stroke; ⇧-click a straight stroke from the last.
    private func healDown(_ p: CGPoint, modifiers: NSEvent.ModifierFlags, model: EditorModel) {
        // ⌥-click on a heal takes it away.
        if modifiers.contains(.option) {
            let heals = model.heals
            if let i = heals.indices.reversed().first(where: { hits(heals[$0], p) }) {
                selectedHeal = i
                removeSelectedHeal()
                hoveredHeal = nil
            }
            return
        }
        if modifiers.contains(.shift), let last = lastHeal {
            healing = [last, p]
            finishHeal(model: model)
            return
        }
        let heals = model.heals
        if let i = held(heals, p) {
            selectedHeal = i
            model.beginInteraction()
            drag = .healMove(i, from: p, original: heals[i])
            refreshCursorNow()
            return
        }
        if !inFrame(p) { tool = nil; return }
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
        guard pendingHeal == nil else { return }
        lastHeal = stroke.last
        let heal = LabHeal(points: stroke, radius: spotSize)
        pendingHeal = heal
        Task {
            // Its source chosen by the lab once and kept with it, so it heals the same each time.
            let offset = await model.findHealSource(heal)
            pendingHeal = nil
            var heal = heal
            heal.sourceOffset = offset
            model.setHeals(model.heals + [heal], action: "Heal")
            selectedHeal = nil
        }
    }

    /// The heal a press there carries: by its pin, or the chosen one anywhere on it.
    /// Elsewhere on a heal the brush paints on.
    private func held(_ heals: [LabHeal], _ p: CGPoint) -> Int? {
        if let i = selectedHeal, heals.indices.contains(i), hits(heals[i], p) { return i }
        return heals.indices.reversed().first { heals[$0].point.first.map { distance($0, p) < onScreen(8) } ?? false }
    }

    private func hits(_ heal: LabHeal, _ p: CGPoint) -> Bool {
        let points = heal.point
        if let pin = points.first, distance(pin, p) < onScreen(8) { return true }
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

    /// [ and ]: the chosen spot, wand or card, or the brush, smaller or larger.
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
            // A wand or a card chosen, the brush not held: [ ] grow or shrink that mask about its middle.
            if shape != .hand, let model, let i = selectedMask, model.masks.indices.contains(i),
               model.masks[i].kind == .wand || model.masks[i].kind == .card {
                let c = middle(model.masks[i])
                change(i, action: "Dodge & Burn Size") { m in
                    if m.kind == .wand {
                        m.radii = m.radii.map { min(max($0 * factor, 0.002), 1) }
                    } else {
                        m.point = m.point.map { CGPoint(x: c.x + ($0.x - c.x) * factor, y: c.y + ($0.y - c.y) * factor) }
                    }
                }
            } else {
                // The brush: the strokes to come, those painted keep their width.
                handSize = min(max(handSize * factor, 0.004), 0.3)
            }
        }
    }

    /// ⇧[ and ⇧]: the chosen mask's edge softer or harder; the brush held with no shape chosen,
    /// the feather the next brushed mask starts with.
    func soften(more: Bool) {
        guard tool == .dodgeBurn, let model else { return }
        let factor = more ? 1.25 : 1 / 1.25
        if let i = selectedMask, model.masks.indices.contains(i), model.masks[i].kind != .gradient {
            change(i, action: "Softness") { $0.height = min(max($0.height * factor, 0.001), 0.12) }
        } else if shape == .hand {
            handFeather = min(max(handFeather * factor, 0.001), 0.12)
        }
    }

    /// The brush's feather now: the chosen brushed mask's, else the one a new one starts with.
    var brushFeather: Double {
        if let model, let i = selectedMask, model.masks.indices.contains(i), model.masks[i].kind == .hand { return model.masks[i].height }
        return handFeather
    }
    func setBrushFeather(_ height: Double, action: String? = "Softness") {
        let height = min(max(height, 0.001), 0.12)
        if let model, let i = selectedMask, model.masks.indices.contains(i), model.masks[i].kind == .hand {
            if let action { change(i, action: action) { $0.height = height } } else {
                var masks = model.masks; masks[i].height = height; model.setMasks(masks)
            }
        } else {
            handFeather = height
        }
    }

    /// Whether the brush keeps to edges: the chosen brushed mask's, else what a new one starts with.
    var brushKeepsToEdges: Bool {
        if let model, let i = selectedMask, model.masks.indices.contains(i), model.masks[i].kind == .hand { return model.masks[i].keepsToEdges }
        return handKeepsToEdges
    }
    func setBrushKeepsToEdges(_ on: Bool) {
        handKeepsToEdges = on
        if let model, let i = selectedMask, model.masks.indices.contains(i), model.masks[i].kind == .hand {
            change(i, action: "Keep to Edges") { $0.keepsToEdges = on }
        }
    }

    /// Whether a brush is in the hand: the dodge and burn's, or spotting's.
    var brushHeld: Bool { tool == .spotting || (tool == .dodgeBurn && shape == .hand) }

    /// The mouse's wheel with a brush held: its size (⇧: its feather), as [ ] and ⇧[ ].
    func markWheel(_ delta: CGFloat, shift: Bool) -> Bool {
        guard brushHeld, delta != 0, drag == nil else { return false }
        let notches = max(min(Int(delta.rounded(delta > 0 ? .up : .down)), 4), -4)
        for _ in 0..<abs(notches) {
            if shift { if tool == .dodgeBurn { soften(more: notches < 0) } } else { resize(larger: notches > 0) }
        }
        markMoved(to: hover)
        return true
    }

    /// ⌃⌥-drag with a brush: across its size, up and down its feather; the ring stays where the press was.
    @ObservationIgnored private var sizing: (size: Double, feather: Double)?
    var sizingBrush: Bool { sizing != nil }
    func sizeDragBegan() -> Bool {
        guard brushHeld, drag == nil else { return false }
        // What changes in the photograph's edits (a chosen brushed mask's feather, a chosen spot's size) is one undo step.
        if let model, tool == .dodgeBurn, let i = selectedMask, model.masks.indices.contains(i), model.masks[i].kind == .hand { model.beginInteraction() }
        if let model, tool == .spotting, brush == .spot, let i = selectedSpot, model.spots.indices.contains(i) { model.beginInteraction() }
        sizing = (tool == .spotting ? spotSize : handSize, brushFeather)
        return true
    }
    /// `dx`, `dy`: points on screen from the press, right and up.
    func sizeDragged(dx: CGFloat, dy: CGFloat) {
        guard let sizing else { return }
        // Twice as large every 150 points to the right; twice as soft every 150 points down.
        let size = sizing.size * pow(2, Double(dx) / 150)
        if tool == .spotting {
            if brush == .spot, let model, let i = selectedSpot, model.spots.indices.contains(i) {
                var spots = model.spots
                spots[i].radius = min(max(size, 0.001), 0.1)
                model.setSpots(spots)
            }
            spotSize = min(max(size, 0.001), 0.1)
        } else {
            handSize = min(max(size, 0.004), 0.3)
            if abs(dy) > 2 { setBrushFeather(sizing.feather * pow(2, -Double(dy) / 150), action: nil) }
        }
    }
    func sizeDragEnded() {
        guard sizing != nil else { return }
        sizing = nil
        if let model, model.interactionStart != nil {
            model.endInteraction(action: tool == .spotting ? "Spot Size" : "Softness")
        }
    }

    /// H: the marks and handles hidden, to judge the print.
    var marksHidden = false
    /// O: what the masks cover laid over the photograph, as `maskView` shows it.
    var maskOverlay = UserDefaults.standard.bool(forKey: "qlick.maskOverlay") {
        didSet { UserDefaults.standard.set(maskOverlay, forKey: "qlick.maskOverlay") }
    }
    var maskView = MaskView(rawValue: UserDefaults.standard.string(forKey: "qlick.maskView") ?? "") ?? .colour {
        didSet { UserDefaults.standard.set(maskView.rawValue, forKey: "qlick.maskView") }
    }
    var maskTint = MaskTint(rawValue: UserDefaults.standard.string(forKey: "qlick.maskTint") ?? "") ?? .red {
        didSet { UserDefaults.standard.set(maskTint.rawValue, forKey: "qlick.maskTint") }
    }
    var maskOpacity = UserDefaults.standard.object(forKey: "qlick.maskOpacity") as? Double ?? 0.5 {
        didSet { UserDefaults.standard.set(maskOpacity, forKey: "qlick.maskOpacity") }
    }
    /// ⇧O: the next way of showing the masks, the overlay on.
    func nextMaskView() {
        let all = MaskView.allCases
        maskView = maskOverlay ? all[((all.firstIndex(of: maskView) ?? 0) + 1) % all.count] : maskView
        maskOverlay = true
    }
    /// The coverage last drawn by the engine, and what it was drawn for.
    private var cover: (bytes: [UInt8], width: Int, height: Int)? { didSet { coverGeneration += 1 } }
    @ObservationIgnored private var coverGeneration = 0
    @ObservationIgnored private var coverFor: String?
    @ObservationIgnored private var coverTask: Task<Void, Never>?
    @ObservationIgnored private var coverWaiting: ([LabMask], Int?)?
    @ObservationIgnored private var painted: (key: String, image: CGImage)?

    /// Asks the engine again when the masks or the choice changed; the newest answer wins.
    private func refreshCover(_ masks: [LabMask], only: Int?) {
        guard let model else { return }
        let key = (String(data: (try? JSONEncoder().encode(masks)) ?? Data(), encoding: .utf8) ?? "") + "|\(only ?? -1)|\(model.imageSize)"
        guard key != coverFor else { return }
        coverFor = key
        // One asked at a time: during a drag the overlay keeps up with the newest shape
        // instead of waiting for the hand to stop.
        if coverTask != nil { coverWaiting = (masks, only); return }
        let selected = only.flatMap { masks.indices.contains($0) ? $0 : nil }
        coverTask = Task { [weak self] in
            let found = await model.maskCoverage(masks, selected: selected)
            guard let self else { return }
            if let found { self.cover = found }
            self.coverTask = nil
            if let next = self.coverWaiting {
                self.coverWaiting = nil
                self.coverFor = nil
                self.refreshCover(next.0, only: next.1)
            }
        }
    }

    /// The coverage painted as `maskView` shows it.
    private func paintedCover(view: MaskView) -> CGImage? {
        guard let cover else { return nil }
        let key = "\(coverGeneration)|\(view)|\(maskTint)|\(maskOpacity)"
        if let painted, painted.key == key { return painted.image }
        let (w, h) = (cover.width, cover.height)
        let (r, g, b) = maskTint.rgb
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        for i in 0..<(w * h) {
            let c = Double(cover.bytes[i]) / 255
            let (alpha, rgb): (Double, (Double, Double, Double)) = switch view {
            case .colour, .colourOnGrey: (c * maskOpacity, (r, g, b))
            case .white: (1, (c, c, c))
            case .onBlack: (1 - c, (0, 0, 0))
            case .onWhite: (1 - c, (1, 1, 1))
            }
            let q = i * 4
            pixels[q] = UInt8((rgb.0 * alpha * 255).rounded())
            pixels[q + 1] = UInt8((rgb.1 * alpha * 255).rounded())
            pixels[q + 2] = UInt8((rgb.2 * alpha * 255).rounded())
            pixels[q + 3] = UInt8((alpha * 255).rounded())
        }
        let image = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
        if let image { painted = (key, image) }
        return image
    }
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
            case "[", "{":
                if event.modifierFlags.contains(.shift) { soften(more: false) } else { resize(larger: false) }
                return true
            case "]", "}":
                if event.modifierFlags.contains(.shift) { soften(more: true) } else { resize(larger: true) }
                return true
            case "'":
                guard tool == .dodgeBurn, let i = selectedMask else { return false }
                change(i, action: "Invert") { $0.invert.toggle() }
                return true
            case "o", "O" where !event.modifierFlags.contains(.option) && !event.modifierFlags.contains(.command):
                if !event.isARepeat {
                    if event.modifierFlags.contains(.shift) { nextMaskView() } else { maskOverlay.toggle() }
                }
                return true
            case "h", "H" where !event.modifierFlags.contains(.option) && !event.modifierFlags.contains(.command):
                if !event.isARepeat { marksHidden.toggle() }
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
        // O: what the masks cover, over the photograph.
        // A pin pointed at, or the brush at work: that mask's cover, in colour, for as long.
        var brushing = false
        if let drag { switch drag { case .stroke, .erase: brushing = true; default: break } }
        let glimpse = hoveredPin.flatMap { masks.indices.contains($0) ? $0 : nil } ?? (brushing ? selectedMask : nil)
        if tool == .dodgeBurn, maskOverlay || glimpse != nil {
            refreshCover(masks, only: maskOverlay ? selectedMask : glimpse)
            overlay.coverage = paintedCover(view: maskOverlay ? maskView : .colour)
            overlay.grey = maskOverlay && maskView == .colourOnGrey
        }
        // H: the print without the marks, the tool still held; the brush's ring stays.
        if marksHidden {
            if let hover, tool == .spotting || shape == .hand {
                overlay.paths.append(.init(points: ring(hover, tool == .spotting ? spotSize : brushRadius), closed: true, ink: .brush))
            }
            return overlay
        }
        switch tool {
        case .dodgeBurn:
            for (i, mask) in masks.enumerated() {
                let chosen = i == selectedMask
                let ink: RetouchOverlay.Ink = chosen ? .selected : !mask.enabled ? .off : i == hoveredMask ? .brush : .outline
                // A burn's outline is drawn whole, a dodge's dashed: which is which reads at a glance.
                let dashed = mask.stops < 0
                // What a mask covers is shown by the overlay (O) or its pin pointed at. Not chosen,
                // a mask is its pin alone; chosen, its handles too. A brushed mask never shows its strokes.
                if let at = pin(mask) {
                    // Pointed at, a pin grows a little: it can be taken.
                    let dot = ring(at, onScreen(i == hoveredPin ? 6 : 4.5), count: 20)
                    overlay.paths.append(.init(points: dot, closed: true, ink: chosen ? .selected : i == hoveredPin ? .brush : .outline,
                                               fill: chosen))
                }
                guard chosen else { continue }
                switch mask.kind {
                case .card:
                    overlay.paths.append(.init(points: Self.smoothClosed(mask.point), closed: true, ink: ink, dashed: dashed))
                    if chosen { overlay.paths.append(.init(points: cardCorners(mask), closed: true, ink: .off, dashed: true)) }
                case .wand:
                    overlay.paths.append(.init(points: ellipse(mask), closed: true, ink: ink, dashed: dashed))
                    if chosen {
                        // Its softness: a faint ring as far out as the edge fades, and a grip on it.
                        var outer = mask
                        outer.radii = mask.radii.map { $0 + featherReach(mask) }
                        overlay.paths.append(.init(points: ellipse(outer), closed: true, ink: .off, dashed: true))
                    }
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
                    // The middle line, which turns it.
                    let mid = middle(mask)
                    overlay.paths.append(.init(points: [offset(mid, reach, across), offset(mid, -reach, across)], closed: false,
                                               ink: chosen ? ink : .off, dashed: true))
                case .hand:
                    break
                case .edges:
                    overlay.paths.append(.init(points: mask.point, closed: true, ink: ink, dashed: true))
                }
                if chosen {
                    overlay.handles = handles(mask)
                    if let f = featherHandle(mask) { overlay.handles.append(f) }
                    if mask.kind == .card { overlay.handles += cardCorners(mask) }
                }
            }
            if !draft.isEmpty {
                overlay.paths.append(.init(points: draft + (hover.map { [$0] } ?? []), closed: false, ink: .draft))
                overlay.handles = draft
            }
            if shape == .hand, let hover {
                // Its ring; the pointer in the middle says + (paints) or − (⌥, rubs out).
                overlay.paths.append(.init(points: ring(hover, brushRadius), closed: true, ink: .brush))
            }
        case .spotting:
            // Healed strokes: a pin each; the place healed in the safelight's red when
            // pointed at or chosen (O: all of them).
            for (i, heal) in heals.enumerated() {
                let chosen = i == selectedHeal
                guard let pin = heal.point.first else { continue }
                if chosen {
                    // The chosen heal drawn round, the repair left to be seen.
                    overlay.paths.append(.init(points: heal.point, closed: false, ink: .selected, thickness: heal.radius * 2, outlined: true))
                } else if i == hoveredHeal || maskOverlay {
                    overlay.paths.append(.init(points: heal.point, closed: false, ink: .found, thickness: heal.radius * 2, bare: true))
                }
                overlay.paths.append(.init(points: ring(pin, onScreen(4)), closed: true, ink: chosen ? .selected : .outline))
            }
            if !healing.isEmpty {
                overlay.paths.append(.init(points: healing, closed: false, ink: .draft, thickness: spotSize * 2, bare: true))
            }
            if let pendingHeal {
                overlay.paths.append(.init(points: pendingHeal.point, closed: false, ink: .draft, thickness: pendingHeal.radius * 2, bare: true))
            }
            for (i, spot) in spots.enumerated() {
                let chosen = i == selectedSpot
                let ink: RetouchOverlay.Ink = chosen ? .selected : i == hoveredSpot ? .brush : spot.found ? .found : .outline
                if let end = spot.endPoint {
                    overlay.paths.append(.init(points: [spot.centre, end], closed: false, ink: ink, thickness: spot.radius * 2))
                } else {
                    overlay.paths.append(.init(points: ring(spot.centre, spot.radius), closed: true, ink: ink, dashed: spot.found && !chosen))
                }
                if chosen, let source = spot.sourcePoint {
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
