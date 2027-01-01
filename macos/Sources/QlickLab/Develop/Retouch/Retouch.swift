// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The spotting and dodge & burn tools: what is chosen, what is being drawn,
/// and the canvas's clicks and drags.
@MainActor @Observable final class Retouch: CanvasMarking {
    @ObservationIgnored weak var model: EditorModel?

    var tool: RetouchTool? {
        didSet {
            guard tool != oldValue else { return }
            draft = []; drag = nil; hover = nil; healing = []
            if tool != nil { model?.endRest(marked: true) }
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
    @ObservationIgnored var drag: Drag?
    @ObservationIgnored var lastSpot: CGPoint?
    @ObservationIgnored var lastHeal: CGPoint?
    @ObservationIgnored var lastHand: CGPoint?

    enum Drag {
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
        if tool == .dodgeBurn { UserDefaults.standard.set(InspectorTab.emulsion.rawValue, forKey: "inspectorTab"); InkFolds.shared.open("develop", "Dodge & Burn") }
        if tool == .spotting { UserDefaults.standard.set(InspectorTab.develop.rawValue, forKey: "inspectorTab"); InkFolds.shared.open("develop", "Spotting") }
    }

    /// How far a gradient's lines reach either side of its middle, in long sides.
    let gradientReach = 0.6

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
    var brushRadius: Double { handSize }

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

    func inFrame(_ p: CGPoint) -> Bool { (0...1).contains(p.x) && (0...1).contains(p.y) }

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

    func refreshCursorNow() {
        let next = cursorHere()
        if next !== cursor { cursor = next }
        model?.canvasScale.refreshCursor()
    }

    /// ⌃⌥-drag with a brush: across its size, up and down its feather; the ring stays where the press was.
    @ObservationIgnored var sizing: (size: Double, feather: Double)?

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

    /// The coverage last drawn by the engine, and what it was drawn for.
    var cover: (bytes: [UInt8], width: Int, height: Int)? { didSet { coverGeneration += 1 } }
    @ObservationIgnored var coverGeneration = 0
    @ObservationIgnored var coverFor: String?
    @ObservationIgnored var coverTask: Task<Void, Never>?
    @ObservationIgnored var coverWaiting: ([LabMask], Int?)?
    @ObservationIgnored var painted: (key: String, image: CGImage)?

    /// How many times the chosen spot's source was asked again.
    var sourceVariant = 0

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
            case "o", "O":
                guard event.modifierFlags.isDisjoint(with: [.option, .command]) else { return false }
                if !event.isARepeat {
                    if event.modifierFlags.contains(.shift) { nextMaskView() } else { maskOverlay.toggle() }
                }
                return true
            case "h", "H":
                guard event.modifierFlags.isDisjoint(with: [.option, .command]) else { return false }
                if !event.isARepeat { marksHidden.toggle() }
                return true
            default: return false
            }
        }
    }
}
