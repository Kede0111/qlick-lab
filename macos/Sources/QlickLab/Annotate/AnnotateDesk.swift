// Qlick Lab — GPL-3.0-only.
import AppKit
import Observation

/// What's in hand in the Annotate room.
enum AnnotateTool: Hashable, Sendable {
    /// Takes a drawing to move, resize or remove it.
    case pointer
    /// Draws along the hand's way (the pencil, the brush), or lays an element.
    case draw(SheetMark.Kind)
    case eraser

    var kind: SheetMark.Kind? { if case .draw(let kind) = self { return kind }; return nil }
    static let elements: [SheetMark.Kind] = [.arrow, .line, .frame, .ring, .cross, .block, .scribble, .star]
    static let all: [AnnotateTool] = [.pointer, .draw(.pencil), .draw(.brush), .eraser, .draw(.text)] + elements.map { .draw($0) }

    var title: String {
        switch self {
        case .pointer: "Select"
        case .eraser: "Eraser"
        case .draw(let kind): kind.title
        }
    }

    /// The key that takes it.
    var key: String {
        switch self {
        case .pointer: "v"
        case .eraser: "e"
        case .draw(let kind):
            switch kind {
            case .pencil: "p"
            case .brush: "b"
            case .arrow: "a"
            case .frame: "r"
            case .ring: "o"
            case .cross: "x"
            case .scribble: "s"
            case .line: "l"
            case .block: "k"
            case .star: "*"
            case .text: "t"
            }
        }
    }

    var symbol: String {
        switch self {
        case .pointer: "cursorarrow"
        case .eraser: "eraser"
        case .draw(let kind):
            switch kind {
            case .pencil: "pencil"
            case .brush: "paintbrush.pointed"
            case .arrow: "arrow.up.right"
            case .frame: "rectangle"
            case .ring: "circle"
            case .cross: "xmark"
            case .scribble: "scribble"
            case .line: "line.diagonal"
            case .block: "rectangle.fill"
            case .star: "asterisk"
            case .text: "textformat"
            }
        }
    }
}

extension SheetMark.Kind {
    var title: String {
        switch self {
        case .pencil: "Pencil"
        case .brush: "Brush"
        case .arrow: "Arrow"
        case .frame: "Rectangle"
        case .ring: "Ring"
        case .cross: "Cross"
        case .scribble: "Scribble"
        case .line: "Line"
        case .block: "Block"
        case .star: "Star"
        case .text: "Text"
        }
    }
}

/// The Annotate room's choices, kept between launches.
struct AnnotateOptions: Codable, Equatable, Sendable {
    var ink = SheetMark.Ink.red
    /// The thickness of the line (`AnnotateSize`). Optional so options saved before read as the fine,
    /// medium or broad nib they held.
    private var reach: Double? = nil
    private var size = 1
    var scale: Double {
        get { reach ?? [0.13, AnnotateSize.usual, 0.44][min(max(size, 0), 2)] }
        set { reach = min(max(newValue, 0), 1) }
    }
    /// The last element of each kind drawn, from its first point to its second, in points on the screen: a click lays
    /// the same again. Optional as `reach` is.
    private var drawn: [String: [Double]]? = nil
    subscript(_ kind: SheetMark.Kind) -> CGSize? {
        get { drawn?[kind.rawValue].flatMap { $0.count == 2 ? CGSize(width: $0[0], height: $0[1]) : nil } }
        set { drawn = (drawn ?? [:]).merging([kind.rawValue: newValue.map { [$0.width, $0.height] } ?? []]) { $1 } }
    }
    /// The version held of each element; none, and each one laid is another version.
    var variants: [String: Int] = [:]
    /// The strips lie on a light table.
    var lightTable = true
    /// The picks' rings and the rejects' crosses, under what's drawn.
    var showsFlags = false

    static let key = "qlick.annotateOptions"
    static func load(_ defaults: UserDefaults = .standard) -> AnnotateOptions {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(AnnotateOptions.self, from: $0) } ?? AnnotateOptions()
    }
    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

/// The Annotate room's state: the tool in hand, its ink, and what's selected.
///
/// Drawing is one gesture for everything: an element is as large as the hand draws it, where the hand draws it; a click
/// lays the last one again. What was just laid stays in hand, to stretch, turn, move or change, until the next.
@MainActor @Observable final class AnnotateDesk {
    var tool = AnnotateTool.pointer {
        didSet {
            guard tool != oldValue else { return }
            canvas?.endTyping()
            if tool != .pointer { selected = [] }
            showsVersions = tool.kind.map { InkShapes.count($0) > 1 } ?? false
        }
    }
    var options = AnnotateOptions.load() { didSet { if options != oldValue { options.save() } } }
    var selected: Set<UUID> = []
    /// The tray of versions is open over the tools; it folds as soon as the hand draws.
    var showsVersions = false
    /// The thickness is being changed in the bar: it shows on the selection, or in the middle of the view.
    private(set) var sizing = false
    /// The photograph alone on the table; none, and the whole sheet is.
    var alone: URL?
    /// The view is close on a frame of the sheet.
    var zoomed = false
    /// The photograph to open alone, asked for from elsewhere (the contact sheet's menu, Develop's photograph).
    @ObservationIgnored var asked: URL?
    @ObservationIgnored weak var canvas: AnnotateCanvas?
    /// What the next element of each kind will be, shown under the pointer before it's laid.
    private(set) var coming: [SheetMark.Kind: Coming] = [:]
    struct Coming: Equatable, Sendable { var variant: Int, seed: UInt32 }
    /// The versions not laid yet, so that every one comes before any comes back.
    @ObservationIgnored private var bags: [SheetMark.Kind: [Int]] = [:]
    @ObservationIgnored private var last: [SheetMark.Kind: Int] = [:]

    /// Takes a tool; the one in hand opens and folds its versions.
    func take(_ next: AnnotateTool) {
        if tool == next, let kind = next.kind, InkShapes.count(kind) > 1 { showsVersions.toggle() } else { tool = next }
    }

    // MARK: Versions

    func variant(_ kind: SheetMark.Kind) -> Int? { options.variants[kind.rawValue].flatMap { $0 < InkShapes.count(kind) ? $0 : nil } }
    func hold(_ variant: Int?, of kind: SheetMark.Kind) {
        options.variants[kind.rawValue] = variant
        coming[kind] = nil
        if let variant { canvas?.restyle("Annotation Version", only: kind) { $0.variant = variant } }
    }

    /// The version the next element is drawn in: the one held, or another than the last.
    func next(_ kind: SheetMark.Kind) -> Int {
        if let held = variant(kind) { return held }
        var bag = bags[kind] ?? []
        if bag.isEmpty {
            bag = InkShapes.everyday(kind).shuffled()
            if bag.count > 1, bag.last == last[kind] { bag.swapAt(0, bag.count - 1) }
        }
        let variant = bag.removeLast()
        bags[kind] = bag; last[kind] = variant
        return variant
    }

    /// The next element of a kind, the same until it's laid.
    func upcoming(_ kind: SheetMark.Kind) -> Coming {
        if let one = coming[kind] { return one }
        let one = Coming(variant: kind.freehand || kind == .text ? 0 : next(kind), seed: .random(in: 1...UInt32.max))
        coming[kind] = one
        return one
    }
    func laid(_ kind: SheetMark.Kind) { coming[kind] = nil }

    /// Another version: of what's selected, or of what comes next.
    func another() {
        if !selected.isEmpty { canvas?.restyle("Annotation Version") { mark in
            if !mark.kind.freehand, mark.kind != .text { mark.variant = (mark.variant + 1) % InkShapes.count(mark.kind) }
            mark.seed = .random(in: 1...UInt32.max)
        } } else if let kind = tool.kind {
            if let held = variant(kind) { hold((held + 1) % InkShapes.count(kind), of: kind) } else { laid(kind) }
        }
    }

    // MARK: Ink and thickness

    func dip(_ ink: SheetMark.Ink) {
        options.ink = ink
        canvas?.restyle("Annotation Ink") { $0.ink = ink }
    }

    func size(_ changing: Bool) {
        guard sizing != changing else { return }
        sizing = changing
        if changing { canvas?.holdThickness() } else { canvas?.keepThickness() }
    }
    func thickness(_ scale: Double) {
        let alone = !sizing
        if alone { canvas?.holdThickness() }
        options.scale = scale
        canvas?.showThickness()
        if alone { canvas?.keepThickness() }
    }
}
