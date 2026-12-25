// Qlick Lab — GPL-3.0-only.
@preconcurrency import CoreGraphics
import Foundation
import os

/// Draws what's drawn on the photographs, wherever their pictures lie: the contact sheet, Develop, a print.
enum SheetMarkDrawing {
    /// How far past the print a drawing still shows in Develop, in the photograph's long side: a ring round a face at its
    /// edge is whole there, as on the film.
    static let margin: CGFloat = 0.05

    /// A mark's ink in its photograph's space, made once.
    final class Ink: Sendable {
        let paths: [CGPath]
        /// Everything it covers.
        let bounds: CGRect
        init(_ mark: SheetMark, plain: Bool) {
            let strokes = mark.strokes
            let outlines = mark.outlines
            paths = BristleInk.paths(strokes, seed: mark.seed, plain: plain) + outlines
            bounds = outlines.reduce(strokes.reduce(CGRect.null) { $0.union($1.bounds) }) { $0.union($1.boundingBoxOfPath) }
        }
    }

    private struct Key: Hashable { var mark: SheetMark; var plain: Bool }
    /// The inks made last: a sheet is redrawn many times for one line drawn.
    private static let made = OSAllocatedUnfairLock(initialState: [Key: Ink]())

    static func ink(_ mark: SheetMark, plain: Bool = false) -> Ink {
        let key = Key(mark: mark, plain: plain)
        if let ink = made.withLock({ $0[key] }) { return ink }
        let ink = Ink(mark, plain: plain)
        made.withLock { inks in
            if inks.count > 1200 { inks.removeAll(keepingCapacity: true) }
            inks[key] = ink
        }
        return ink
    }

    /// From a photograph's space to where its picture lies: `picture` on the sheet, `turned` when it lies on its side.
    static func place(_ picture: CGRect, turned: Bool) -> CGAffineTransform {
        var transform = CGAffineTransform(translationX: picture.midX, y: picture.midY)
        if turned { transform = transform.rotated(by: ContactSheetRenderer.turn(filling: picture)) }
        let long = max(picture.width, picture.height)
        return transform.scaledBy(x: long, y: long)
    }

    /// Draws `marks` in a context whose y axis points down. `scale` is the context's own, to leave out a grain too fine
    /// to be seen; marks that don't reach into `clip` are skipped.
    static func draw(_ marks: [SheetMark], at place: CGAffineTransform, scale: CGFloat = 1, clip: CGRect? = nil, in context: CGContext) {
        for mark in marks {
            let size = mark.weight * hypot(place.a, place.b) * scale
            let ink = ink(mark, plain: size < 1.1 && mark.kind != .block)
            if let clip, !ink.bounds.applying(place).intersects(clip) { continue }
            fill(ink.paths, mark.ink, at: place, in: context)
        }
    }

    /// `marks` as one picture, for a layer over the photograph, and the place it takes in the photograph's space: what
    /// they cover of it. `unit` is the photograph's long side in pixels.
    static func picture(_ marks: [SheetMark], unit: CGFloat = 4096) -> (image: CGImage, rect: CGRect)? {
        let covered = marks.reduce(CGRect.null) { $0.union(ink($1).bounds) }.intersection(CGRect(x: -0.5, y: -0.5, width: 1, height: 1).insetBy(dx: -margin, dy: -margin))
        guard !covered.isNull, covered.width > 0, covered.height > 0 else { return nil }
        let k = unit, width = Int((covered.width * k).rounded(.up)), height = Int((covered.height * k).rounded(.up))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.displayP3)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(marks, at: CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: -covered.minX * k, ty: -covered.minY * k), in: context)
        return context.makeImage().map { ($0, CGRect(x: covered.minX, y: covered.minY, width: CGFloat(width) / k, height: CGFloat(height) / k)) }
    }

    /// A mark part-way through its drawing.
    static func draw(_ mark: SheetMark, progress: CGFloat, at place: CGAffineTransform, in context: CGContext) {
        fill(BristleInk.paths(mark.strokes, seed: mark.seed, progress: progress) + (progress >= 1 ? mark.outlines : []), mark.ink, at: place, in: context)
    }

    static func fill(_ paths: [CGPath], _ ink: SheetMark.Ink, at place: CGAffineTransform, in context: CGContext) {
        context.saveGState()
        context.concatenate(place)
        context.setFillColor(ink.colour)
        for path in paths { context.addPath(path); context.fillPath() }
        context.restoreGState()
    }

    /// How far `point` is from the mark's ink, in the photograph's space; nothing inside it.
    static func distance(_ mark: SheetMark, to point: CGPoint) -> CGFloat {
        // A word is taken hold of anywhere in it.
        if mark.kind == .text { return mark.box.contains(point.applying(mark.spin.inverted())) ? 0 : .infinity }
        var nearest = CGFloat.infinity
        for stroke in mark.strokes {
            guard let first = stroke.points.first else { continue }
            if stroke.points.count == 1 { nearest = min(nearest, hypot(point.x - first.x, point.y - first.y) - (stroke.widths.first ?? 0) / 2) }
            for i in stroke.points.indices.dropFirst() {
                let a = stroke.points[i - 1], b = stroke.points[i], dx = b.x - a.x, dy = b.y - a.y, d = dx * dx + dy * dy
                let t = d > 0 ? min(max(((point.x - a.x) * dx + (point.y - a.y) * dy) / d, 0), 1) : 0
                let away = hypot(point.x - a.x - dx * t, point.y - a.y - dy * t)
                nearest = min(nearest, away - (stroke.widths.indices.contains(i) ? stroke.widths[i] : 0) / 2)
            }
        }
        return max(nearest, 0)
    }
}
