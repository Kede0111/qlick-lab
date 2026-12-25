// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// Dodging and burning: a press begins a mask or takes hold of one, and the chosen one is changed.
extension Retouch {
    func maskDown(_ p: CGPoint, modifiers: NSEvent.ModifierFlags, clicks: Int, model: EditorModel) {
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
}
