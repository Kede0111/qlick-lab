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
    static let elements: [SheetMark.Kind] = [.arrow, .frame, .ring, .cross, .scribble, .line, .block, .star]
    static let all: [AnnotateTool] = [.pointer, .draw(.pencil), .draw(.brush)] + elements.map { .draw($0) } + [.eraser]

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
            case .frame: "c"
            case .ring: "o"
            case .cross: "x"
            case .scribble: "s"
            case .line: "l"
            case .block: "k"
            case .star: "t"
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
            case .frame: "viewfinder"
            case .ring: "circle"
            case .cross: "xmark"
            case .scribble: "scribble"
            case .line: "underline"
            case .block: "rectangle.fill"
            case .star: "asterisk"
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
        case .frame: "Crop Marks"
        case .ring: "Ring"
        case .cross: "Cross"
        case .scribble: "Scribble"
        case .line: "Line"
        case .block: "Block"
        case .star: "Star"
        }
    }
}

/// The Annotate room's choices, kept between launches.
struct AnnotateOptions: Codable, Equatable, Sendable {
    var ink = SheetMark.Ink.red
    /// The size of the nib and of the elements (`AnnotateSize`). Optional so options saved before read as the fine,
    /// medium or broad nib they held.
    private var reach: Double? = nil
    private var size = 1
    var scale: Double {
        get { reach ?? [0.13, AnnotateSize.usual, 0.44][min(max(size, 0), 2)] }
        set { reach = min(max(newValue, 0), 1) }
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
@MainActor @Observable final class AnnotateDesk {
    var tool = AnnotateTool.pointer { didSet { if tool != oldValue, tool != .pointer { selected = [] } } }
    var options = AnnotateOptions.load() { didSet { if options != oldValue { options.save() } } }
    var selected: Set<UUID> = []
    /// The size is being changed in the bar: it shows in the middle of the view.
    var sizing = false
    /// The view is close enough on a frame to draw in it; the bar offers the whole sheet back.
    var zoomed = false
    /// The frame to open on, asked for from elsewhere (the contact sheet's menu, Develop's photograph).
    @ObservationIgnored var asked: URL?
    @ObservationIgnored weak var canvas: AnnotateCanvas?
    /// The versions not laid yet, so that every one comes before any comes back.
    @ObservationIgnored private var bags: [SheetMark.Kind: [Int]] = [:]
    @ObservationIgnored private var last: [SheetMark.Kind: Int] = [:]

    func variant(_ kind: SheetMark.Kind) -> Int? { options.variants[kind.rawValue].flatMap { $0 < InkShapes.count(kind) ? $0 : nil } }
    func hold(_ variant: Int?, of kind: SheetMark.Kind) { options.variants[kind.rawValue] = variant }

    /// The version the next element is drawn in: the one held, or another than the last.
    func next(_ kind: SheetMark.Kind) -> Int {
        if let held = variant(kind) { return held }
        var bag = bags[kind] ?? []
        if bag.isEmpty {
            bag = Array(0..<InkShapes.count(kind)).shuffled()
            if bag.count > 1, bag.last == last[kind] { bag.swapAt(0, bag.count - 1) }
        }
        let variant = bag.removeLast()
        bags[kind] = bag; last[kind] = variant
        return variant
    }

    /// A new mark in the ink and the nib held; `film` is the film's width.
    func mark(_ kind: SheetMark.Kind, _ points: [CGPoint], film: CGFloat) -> SheetMark {
        SheetMark(kind: kind, variant: kind.freehand ? 0 : next(kind), seed: .random(in: 1...UInt32.max), ink: options.ink,
                  weight: SheetMark.weight(options.scale, kind: kind, film: film), points: points)
    }

    /// The two points of an element laid at a click: an arrow's tip there, coming in from the outside; crop marks round
    /// the picture; anything else centred on it. In the photograph's space, `half` the picture's half size. At the
    /// largest `size` it fills a whole strip of film (`strip`), as far as its shape goes, and never more.
    static func placed(_ kind: SheetMark.Kind, at p: CGPoint, half: CGSize, strip: CGSize, size: Double) -> [CGPoint] {
        let usual = placed(kind, at: p, half: half)
        guard usual.count == 2 else { return usual }
        let w = abs(usual[1].x - usual[0].x), h = abs(usual[1].y - usual[0].y)
        let k = AnnotateSize.times(size, most: min(strip.width / max(w, 1e-6), strip.height / max(h, 1e-6)))
        let still = kind == .frame ? .zero : p
        return usual.map { CGPoint(x: still.x + ($0.x - still.x) * k, y: still.y + ($0.y - still.y) * k) }
    }

    private static func placed(_ kind: SheetMark.Kind, at p: CGPoint, half: CGSize) -> [CGPoint] {
        func box(_ w: CGFloat, _ h: CGFloat) -> [CGPoint] { [CGPoint(x: p.x - w / 2, y: p.y - h / 2), CGPoint(x: p.x + w / 2, y: p.y + h / 2)] }
        switch kind {
        case .pencil, .brush: return [p]
        case .arrow:
            // From the side with the most room, a little slanted, as a hand points at something.
            let right = p.x < 0, below = p.y < 0
            let angle: CGFloat = .pi / 5, length: CGFloat = 0.3
            return [CGPoint(x: p.x + (right ? 1 : -1) * cos(angle) * length, y: p.y + (below ? 1 : -1) * sin(angle) * length), p]
        case .frame:
            let w = half.width * 0.9, h = half.height * 0.88
            return [CGPoint(x: -w, y: -h), CGPoint(x: w, y: h)]
        case .ring: return box(0.26, 0.24)
        case .cross: return box(0.2, 0.2)
        case .scribble: return box(0.3, 0.19)
        case .line: return [CGPoint(x: p.x - 0.19, y: p.y + 0.004), CGPoint(x: p.x + 0.19, y: p.y - 0.004)]
        case .block: return box(0.3, 0.15)
        case .star: return box(0.19, 0.19)
        }
    }
}
