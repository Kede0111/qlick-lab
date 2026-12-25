// Qlick Lab — GPL-3.0-only.
import CoreGraphics
import Foundation

/// Something drawn on the contact sheet by hand: a line of the pencil or of the brush, one of the elements ready to
/// lay (`InkShapes`), or a few words (`InkLetters`). It belongs to the photograph it was drawn on and lies in that photograph's own space, so it
/// follows it wherever the sheet puts it: sorted, filtered, on strips that run down, larger, printed.
///
/// A drawing is only a drawing: it never picks, rejects or rates anything.
struct SheetMark: Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case pencil, brush, arrow, frame, ring, cross, scribble, line, block, star, text
        /// Drawn along the hand's own way, rather than laid between two points.
        var freehand: Bool { self == .pencil || self == .brush }
        /// Laid from one end to the other; the rest fill a box between two corners.
        var directed: Bool { self == .arrow || self == .line }
        var boxed: Bool { !freehand && !directed }
    }

    enum Ink: String, Codable, CaseIterable, Sendable {
        case red, white, black
        var colour: CGColor {
            switch self {
            case .red: SheetPalette.pencilRed
            case .white: CGColor(gray: 0.97, alpha: 1)
            case .black: CGColor(gray: 0.05, alpha: 1)
            }
        }
    }

    var id = UUID()
    var kind: Kind
    /// Which way of drawing the element (`InkShapes.count`).
    var variant = 0
    var seed: UInt32
    var ink = Ink.red
    /// The nib's width, in the photograph's unit.
    var weight: CGFloat
    /// In the photograph's space: its centre is the origin, its long side is 1. The hand's way, or an element's two points.
    var points: [CGPoint]
    /// The hand's pressure at each point, 1 as usual; empty for an element.
    var pressure: [CGFloat] = []
    /// How far a box is turned about its middle, in radians, clockwise as seen: its points are its corners before that.
    var turn: CGFloat = 0
    /// What a text says.
    var text = ""

    /// The box between its two points, before it's turned.
    var box: CGRect {
        guard points.count == 2 else { return .null }
        return CGRect(x: min(points[0].x, points[1].x), y: min(points[0].y, points[1].y), width: abs(points[0].x - points[1].x), height: abs(points[0].y - points[1].y))
    }

    /// Turns the box where it's to be seen.
    var spin: CGAffineTransform {
        guard kind.boxed, turn != 0, !box.isNull else { return .identity }
        return CGAffineTransform(translationX: box.midX, y: box.midY).rotated(by: turn).translatedBy(x: -box.midX, y: -box.midY)
    }

    /// The nib it's drawn with: a small element keeps its shape, however broad the nib.
    var line: CGFloat {
        guard !kind.freehand, points.count == 2 else { return weight }
        switch kind {
        case .text: return min(weight, capital * 0.17)
        case .arrow, .line: return min(weight, hypot(box.width, box.height) * 0.2)
        default: return min(weight, max(box.width, box.height) * 0.2)
        }
    }

    /// The height of a text's capitals.
    var capital: CGFloat { box.height / (CGFloat(InkLetters.lines(text) - 1) * InkLetters.pitch + 1) }

    /// The same text's box for other words, its first letter where it was; `capital` for another height.
    func saying(_ words: String, capital: CGFloat? = nil) -> SheetMark {
        var mark = self
        let k = capital ?? self.capital, size = InkLetters.size(words), before = box
        let w = size.width * k, h = size.height * k, a = CGPoint(x: before.minX, y: before.minY).applying(spin)
        let middle = CGPoint(x: a.x + (w * cos(turn) - h * sin(turn)) / 2, y: a.y + (w * sin(turn) + h * cos(turn)) / 2)
        mark.text = words
        mark.points = [CGPoint(x: middle.x - w / 2, y: middle.y - h / 2), CGPoint(x: middle.x + w / 2, y: middle.y + h / 2)]
        return mark
    }

    /// The signs of a text that have no strokes.
    var outlines: [CGPath] {
        guard kind == .text, points.count == 2 else { return [] }
        var spin = spin
        return InkLetters.ink(text, in: box, weight: line, seed: seed).outlines.compactMap { $0.copy(using: &spin) }
    }

    /// Its strokes, in the photograph's space.
    var strokes: [BristleInk.Stroke] {
        guard kind.freehand else {
            guard points.count == 2 else { return [] }
            let drawn = kind == .text ? InkLetters.ink(text, in: box, weight: line, seed: seed).strokes
                : InkShapes.strokes(kind, variant: variant, from: points[0], to: points[1], weight: line, seed: seed).map(\.bristled)
            guard turn != 0, kind.boxed else { return drawn }
            let spin = spin
            return drawn.map { var stroke = $0; stroke.points = stroke.points.map { $0.applying(spin) }; return stroke }
        }
        let nib: BristleInk.Nib = kind == .brush ? .brush : .pencil
        let n = points.count
        guard n > 1 else { return [BristleInk.Stroke(points: points, widths: [weight], nib: nib)] }
        // A smooth curve through the hand's points, so it stays round however close it's looked at.
        var way: [CGPoint] = [], widths: [CGFloat] = []
        let per = n > 400 ? 2 : 4
        func press(_ i: Int) -> CGFloat { pressure.indices.contains(i) ? pressure[i] : 1 }
        for i in 0..<(n - 1) {
            let p0 = points[max(i - 1, 0)], p1 = points[i], p2 = points[i + 1], p3 = points[min(i + 2, n - 1)]
            for j in 0..<per {
                let t = CGFloat(j) / CGFloat(per), t2 = t * t, t3 = t2 * t
                func f(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    let k1 = (c - a) * t, k2 = (2 * a - 5 * b + 4 * c - d) * t2, k3 = (3 * b - a - 3 * c + d) * t3
                    return 0.5 * (2 * b + k1 + k2 + k3)
                }
                way.append(CGPoint(x: f(p0.x, p1.x, p2.x, p3.x), y: f(p0.y, p1.y, p2.y, p3.y)))
                widths.append(weight * (press(i) + (press(i + 1) - press(i)) * t))
            }
        }
        way.append(points[n - 1]); widths.append(weight * press(n - 1))
        if kind == .pencil {
            // It lands and lifts off within a few widths of its ends.
            var from: [CGFloat] = [0]
            for i in 1..<way.count { from.append(from[i - 1] + hypot(way[i].x - way[i - 1].x, way[i].y - way[i - 1].y)) }
            let whole = from[way.count - 1], ease = min(weight * 2.5, whole / 3)
            if ease > 0 {
                for i in way.indices {
                    let near = min(from[i] / ease, 1), far = min((whole - from[i]) / ease, 1)
                    widths[i] *= (0.55 + 0.45 * near) * (0.35 + 0.65 * far)
                }
            }
        }
        return [BristleInk.Stroke(points: way, widths: widths, nib: nib, dries: weight * 60).bristled]
    }

    /// The same drawing moved, made larger or turned.
    func applying(_ transform: CGAffineTransform) -> SheetMark {
        var mark = self
        guard kind.boxed, points.count == 2 else { mark.points = points.map { $0.applying(transform) }; return mark }
        let k = hypot(transform.a, transform.b), middle = CGPoint(x: box.midX, y: box.midY).applying(transform)
        mark.points = [CGPoint(x: middle.x - box.width * k / 2, y: middle.y - box.height * k / 2), CGPoint(x: middle.x + box.width * k / 2, y: middle.y + box.height * k / 2)]
        mark.turn = Self.wrapped(turn + atan2(transform.b, transform.a))
        return mark
    }

    /// An angle between half a turn one way and the other, and none for as good as none.
    static func wrapped(_ angle: CGFloat) -> CGFloat {
        let round = atan2(sin(angle), cos(angle))
        return abs(round) < 1e-5 ? 0 : round
    }

    /// Another of the same, elsewhere.
    var copy: SheetMark { var mark = self; mark.id = UUID(); return mark }

    /// The nib at a size of the tools, `film` being the width of the film: the largest brush covers it from one edge to
    /// the other. An element's line grows more slowly than the element.
    static func weight(_ size: Double, kind: Kind, film: CGFloat) -> CGFloat {
        let usual: CGFloat = 0.014, brush: CGFloat = 2.7
        switch kind {
        case .brush: return usual * brush * AnnotateSize.times(size, most: film / (usual * brush))
        case .pencil, .text: return usual * AnnotateSize.times(size, most: film / (usual * brush))
        default: return usual * pow(AnnotateSize.times(size, most: film / 0.24), 0.75)
        }
    }
}

/// The one thickness of the tools, from 0 to 1. A third of the way up
/// is the hand's usual; the top is as large as a strip of film allows.
enum AnnotateSize {
    static let usual = 1.0 / 3
    static let least: CGFloat = 0.4
    static let step = 0.05

    /// How many times the usual size, `most` at the top; by equal ratios, as the eye tells sizes.
    static func times(_ size: Double, most: CGFloat) -> CGFloat {
        let t = CGFloat(min(max(size, 0), 1)), u = CGFloat(usual)
        return t < u ? pow(least, (u - t) / u) : pow(max(most, 1), (t - u) / (1 - u))
    }
}

extension SheetMark: Codable {
    private enum Key: String, CodingKey { case id, kind, variant, seed, ink, weight, points, pressure, turn, text }
    /// Places are kept to a hundred-thousandth of the photograph: finer than any screen, and short to write.
    private static let unit: CGFloat = 100_000

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = try c.decode(Kind.self, forKey: .kind)
        variant = try c.decodeIfPresent(Int.self, forKey: .variant) ?? 0
        seed = try c.decode(UInt32.self, forKey: .seed)
        ink = try c.decodeIfPresent(Ink.self, forKey: .ink) ?? .red
        weight = CGFloat(try c.decode(Int.self, forKey: .weight)) / Self.unit
        let flat = try c.decode([Int].self, forKey: .points)
        points = stride(from: 0, to: flat.count - 1, by: 2).map { CGPoint(x: CGFloat(flat[$0]) / Self.unit, y: CGFloat(flat[$0 + 1]) / Self.unit) }
        pressure = (try c.decodeIfPresent([Int].self, forKey: .pressure) ?? []).map { CGFloat($0) / 100 }
        turn = CGFloat(try c.decodeIfPresent(Int.self, forKey: .turn) ?? 0) / Self.unit
        text = try c.decodeIfPresent(String.self, forKey: .text) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        func whole(_ value: CGFloat) -> Int { value.isFinite ? Int((min(max(value, -1000), 1000) * Self.unit).rounded()) : 0 }
        var c = encoder.container(keyedBy: Key.self)
        try c.encode(id, forKey: .id)
        try c.encode(kind, forKey: .kind)
        if variant != 0 { try c.encode(variant, forKey: .variant) }
        try c.encode(seed, forKey: .seed)
        try c.encode(ink, forKey: .ink)
        try c.encode(whole(weight), forKey: .weight)
        try c.encode(points.flatMap { [whole($0.x), whole($0.y)] }, forKey: .points)
        if !pressure.isEmpty { try c.encode(pressure.map { Int(($0 * 100).rounded()) }, forKey: .pressure) }
        if turn != 0 { try c.encode(whole(turn), forKey: .turn) }
        if !text.isEmpty { try c.encode(text, forKey: .text) }
    }
}

/// The catalogue's annotations, `annotations.json` beside the Archives, top-level key `qlick`: what's drawn on each
/// photograph, by its path (`ProjectStore.annotationKey`). Nothing beside the photographs changes.
enum AnnotationsFile {
    static let fileName = "annotations.json"
    /// 2: texts, and boxes turned.
    static let schema = 2

    private struct File: Codable { var qlick: Content }
    private struct Content: Codable { var schema: Int; var marks: [String: [SheetMark]] }

    static func url(inCatalog directory: URL) -> URL { directory.appendingPathComponent(fileName) }

    /// What's drawn, or nil when there's no file, or one this version can't read (a newer schema is left alone).
    static func read(inCatalog directory: URL) -> [String: [SheetMark]]? {
        guard let data = try? Data(contentsOf: url(inCatalog: directory)),
              let file = try? JSONDecoder().decode(File.self, from: data), file.qlick.schema <= schema else { return nil }
        return file.qlick.marks
    }

    static func isForeign(inCatalog directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(inCatalog: directory).path) && read(inCatalog: directory) == nil
    }

    static func write(_ marks: [String: [SheetMark]], inCatalog directory: URL) throws {
        guard !isForeign(inCatalog: directory) else { throw CatalogPart.Unreadable(name: fileName) }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(File(qlick: Content(schema: schema, marks: marks))).write(to: url(inCatalog: directory), options: .atomic)
    }
}

extension ProjectStore {
    /// A photograph's place in the annotations: its path in one spelling, and its version's id for a version.
    nonisolated static func annotationKey(_ item: URL) -> String {
        let path = ManualOrder.canonical(item.photoFile.labStandardized.path)
        return item.variantID.map { path + "#" + $0 } ?? path
    }

    func annotations(on item: URL) -> [SheetMark] { annotations.isEmpty ? [] : annotations[Self.annotationKey(item)] ?? [] }

    /// `changes` in place of what's drawn on those photographs.
    func setAnnotations(_ changes: [String: [SheetMark]]) {
        var all = annotations
        for (key, marks) in changes { all[key] = marks.isEmpty ? nil : marks }
        replaceAnnotations(all)
    }
}

extension LabState {
    /// Changes what's drawn on some photographs, as one undo step named `name`.
    func annotate(_ name: String, _ changes: [String: [SheetMark]]) {
        let before = changes.reduce(into: [String: [SheetMark]]()) { $0[$1.key] = projects.annotations[$1.key] ?? [] }
        guard before != changes else { return }
        projects.setAnnotations(changes)
        registerAnnotationUndo(name, now: changes, back: before)
    }

    private func registerAnnotationUndo(_ name: String, now: [String: [SheetMark]], back: [String: [SheetMark]]) {
        guard let undo = model.undoManager else { return }
        undo.registerUndo(withTarget: libraryEdits) { [weak self, weak undo] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let undoing = undo?.isRedoing != true
                self.projects.setAnnotations(back)
                self.registerAnnotationUndo(name, now: back, back: now)
                if self.annotateDesk.canvas?.shows(now.keys) != true { self.note(undoing ? "Undone" : "Redone", name) }
            }
        }
        undo.setActionName(name)
    }
}
