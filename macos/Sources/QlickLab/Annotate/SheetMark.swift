// Qlick Lab — GPL-3.0-only.
import CoreGraphics
import Foundation

/// Something drawn on the contact sheet by hand: a line of the pencil or of the brush, or one of the elements ready to
/// lay (`InkShapes`). It belongs to the photograph it was drawn on and lies in that photograph's own space, so it
/// follows it wherever the sheet puts it: sorted, filtered, on strips that run down, larger, printed.
///
/// A drawing is only a drawing: it never picks, rejects or rates anything.
struct SheetMark: Identifiable, Hashable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable {
        case pencil, brush, arrow, frame, ring, cross, scribble, line, block, star
        /// Drawn along the hand's own way, rather than laid between two points.
        var freehand: Bool { self == .pencil || self == .brush }
        /// Laid from one end to the other; the rest fill a box between two corners.
        var directed: Bool { self == .arrow || self == .line }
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

    /// Its strokes, in the photograph's space.
    var strokes: [BristleInk.Stroke] {
        guard kind.freehand else {
            guard points.count == 2 else { return [] }
            return InkShapes.strokes(kind, variant: variant, from: points[0], to: points[1], weight: weight, seed: seed).map(\.bristled)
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

    /// The same drawing moved, or made larger.
    func applying(_ transform: CGAffineTransform) -> SheetMark {
        var mark = self
        mark.points = points.map { $0.applying(transform) }
        return mark
    }

    /// The nib at a size of the tools, `film` being the width of the film: the largest brush covers it from one edge to
    /// the other. An element's line grows more slowly than the element.
    static func weight(_ size: Double, kind: Kind, film: CGFloat) -> CGFloat {
        let usual: CGFloat = 0.014, brush: CGFloat = 2.7
        switch kind {
        case .brush: return usual * brush * AnnotateSize.times(size, most: film / (usual * brush))
        case .pencil: return usual * AnnotateSize.times(size, most: film / (usual * brush))
        default: return usual * pow(AnnotateSize.times(size, most: film / 0.24), 0.75)
        }
    }
}

/// The one size of the tools, from 0 to 1: the nib's, and that of the elements laid at a click. A third of the way up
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
    private enum Key: String, CodingKey { case id, kind, variant, seed, ink, weight, points, pressure }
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
    }
}

/// The catalogue's annotations, `annotations.json` beside the Archives, top-level key `qlick`: what's drawn on each
/// photograph, by its path (`ProjectStore.annotationKey`). Nothing beside the photographs changes.
enum AnnotationsFile {
    static let fileName = "annotations.json"
    static let schema = 1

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
                if self.workspace != .annotate { self.note(undoing ? "Undone" : "Redone", name) }
            }
        }
        undo.setActionName(name)
    }
}
