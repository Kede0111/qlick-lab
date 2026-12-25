// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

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

/// What the canvas draws for the tool held, and what the masks cover, painted over the photograph.
extension Retouch {
    /// ⇧O: the next way of showing the masks, the overlay on.
    func nextMaskView() {
        let all = MaskView.allCases
        maskView = maskOverlay ? all[((all.firstIndex(of: maskView) ?? 0) + 1) % all.count] : maskView
        maskOverlay = true
    }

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
