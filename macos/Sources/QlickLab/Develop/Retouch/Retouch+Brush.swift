// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The brush in the hand: its size and its softness, from the keys, the wheel or a drag.
extension Retouch {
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
}
