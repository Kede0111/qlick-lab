// Qlick Lab — GPL-3.0-only.
@preconcurrency import CoreGraphics
import Foundation
import os

/// Draws what's drawn on the photographs, wherever their pictures lie: the Annotate room, the contact sheet, a print.
enum SheetMarkDrawing {
    /// A mark's ink in its photograph's space, made once.
    final class Ink: Sendable {
        let paths: [CGPath]
        /// Everything it covers.
        let bounds: CGRect
        init(_ mark: SheetMark, plain: Bool) {
            let strokes = mark.strokes
            paths = BristleInk.paths(strokes, seed: mark.seed, plain: plain)
            bounds = strokes.reduce(CGRect.null) { $0.union($1.bounds) }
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

    /// A mark part-way through its drawing.
    static func draw(_ mark: SheetMark, progress: CGFloat, at place: CGAffineTransform, in context: CGContext) {
        fill(BristleInk.paths(mark.strokes, seed: mark.seed, progress: progress), mark.ink, at: place, in: context)
    }

    private static func fill(_ paths: [CGPath], _ ink: SheetMark.Ink, at place: CGAffineTransform, in context: CGContext) {
        context.saveGState()
        context.concatenate(place)
        context.setFillColor(ink.colour)
        for path in paths { context.addPath(path); context.fillPath() }
        context.restoreGState()
    }

    /// How far `point` is from the mark's ink, in the photograph's space; nothing inside it.
    static func distance(_ mark: SheetMark, to point: CGPoint) -> CGFloat {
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
