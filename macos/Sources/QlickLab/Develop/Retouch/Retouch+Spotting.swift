// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// Spotting: spots and heals, begun, taken hold of and removed.
extension Retouch {
    func spotDown(_ p: CGPoint, modifiers: NSEvent.ModifierFlags, model: EditorModel) {
        if brush == .heal { healDown(p, modifiers: modifiers, model: model); return }
        let spots = model.spots
        // ⌥-click on a spot takes it away.
        if modifiers.contains(.option) {
            if let i = spots.indices.reversed().first(where: { onSpot(spots[$0], p) }) {
                selectedSpot = i
                removeSelectedSpot()
                hoveredSpot = nil
            }
            return
        }
        // The chosen spot's edge grows or shrinks it.
        if let i = selectedSpot, spots.indices.contains(i), onSpotEdge(spots[i], p) {
            model.beginInteraction(); drag = .resizeSpot(i); refreshCursorNow(); return
        }
        // The chosen spot's source, then any spot under the click.
        if let i = selectedSpot, spots.indices.contains(i), let source = spots[i].sourcePoint,
           distance(source, p) < max(spots[i].radius, onScreen(6)) {
            model.beginInteraction(); drag = .source(i); refreshCursorNow(); return
        }
        if let i = spots.indices.reversed().first(where: { onSpot(spots[$0], p) }) {
            selectedSpot = i
            model.beginInteraction(); drag = .spot(i, from: p, original: spots[i])
            refreshCursorNow()
            return
        }
        if !inFrame(p) { tool = nil; return }
        guard pending == nil else { return }
        var spot = LabSpot(at: p, radius: spotSize)
        // ⇧-click: a line from the last spot, for a hair or a scratch.
        if modifiers.contains(.shift), let last = lastSpot {
            spot.centre = last
            spot.end = [p.x, p.y]
        }
        lastSpot = p
        pending = spot
        Task {
            let source = await model.findSpotSource(spot)
            pending = nil
            var spot = spot
            spot.sourcePoint = source ?? offset(spot.centre, spot.radius * 2.6, 0)
            let spots = model.spots
            model.setSpots(spots + [spot], action: "Add Spot")
            selectedSpot = spots.count
        }
    }

    /// A press there takes the spot: on its circle, or near its middle when it is small.
    func onSpot(_ spot: LabSpot, _ p: CGPoint) -> Bool { distance(spot.centre, p) < max(spot.radius, onScreen(6)) }
    /// On a round spot's edge, large enough on screen that its middle still carries it.
    func onSpotEdge(_ spot: LabSpot, _ p: CGPoint) -> Bool {
        spot.end == nil && spot.radius > onScreen(12) && abs(distance(spot.centre, p) - spot.radius) < onScreen(5)
    }

    /// The healing brush: a click or a stroke; ⇧-click a straight stroke from the last.
    private func healDown(_ p: CGPoint, modifiers: NSEvent.ModifierFlags, model: EditorModel) {
        // ⌥-click on a heal takes it away.
        if modifiers.contains(.option) {
            let heals = model.heals
            if let i = heals.indices.reversed().first(where: { hits(heals[$0], p) }) {
                selectedHeal = i
                removeSelectedHeal()
                hoveredHeal = nil
            }
            return
        }
        if modifiers.contains(.shift), let last = lastHeal {
            healing = [last, p]
            finishHeal(model: model)
            return
        }
        let heals = model.heals
        if let i = held(heals, p) {
            selectedHeal = i
            model.beginInteraction()
            drag = .healMove(i, from: p, original: heals[i])
            refreshCursorNow()
            return
        }
        if !inFrame(p) { tool = nil; return }
        healing = [p]
        drag = .heal
    }

    /// The stroke painted: a click on a stroke or a spot already there chooses it,
    /// anything else is healed, its sources asked of the helper once.
    func finishHeal(model: EditorModel) {
        let stroke = healing
        healing = []
        guard let first = stroke.first else { return }
        if stroke.count == 1 {
            let heals = model.heals
            if let i = heals.indices.reversed().first(where: { hits(heals[$0], first) }) { selectedHeal = i; return }
            let spots = model.spots
            if let i = spots.indices.reversed().first(where: { distance(spots[$0].centre, first) < max(spots[$0].radius, onScreen(6)) }) {
                selectedSpot = i; return
            }
        }
        guard pendingHeal == nil else { return }
        lastHeal = stroke.last
        let heal = LabHeal(points: stroke, radius: spotSize)
        pendingHeal = heal
        Task {
            // Its source chosen by the lab once and kept with it, so it heals the same each time.
            let offset = await model.findHealSource(heal)
            pendingHeal = nil
            var heal = heal
            heal.sourceOffset = offset
            model.setHeals(model.heals + [heal], action: "Heal")
            selectedHeal = nil
        }
    }

    /// The heal a press there carries: by its pin, or the chosen one anywhere on it.
    /// Elsewhere on a heal the brush paints on.
    func held(_ heals: [LabHeal], _ p: CGPoint) -> Int? {
        if let i = selectedHeal, heals.indices.contains(i), hits(heals[i], p) { return i }
        return heals.indices.reversed().first { heals[$0].point.first.map { distance($0, p) < onScreen(8) } ?? false }
    }

    func hits(_ heal: LabHeal, _ p: CGPoint) -> Bool {
        let points = heal.point
        if let pin = points.first, distance(pin, p) < onScreen(8) { return true }
        let reach = max(heal.radius, onScreen(6))
        if points.count == 1 { return distance(points[0], p) < reach }
        return zip(points, points.dropFirst()).contains { segmentDistance($0, $1, p) < reach }
    }

    func removeSelectedHeal() {
        guard let model, let i = selectedHeal else { return }
        var heals = model.heals
        guard heals.indices.contains(i) else { return }
        heals.remove(at: i)
        model.setHeals(heals, action: "Remove Heal")
        selectedHeal = nil
    }

    func removeSelectedSpot() {
        guard let model, let i = selectedSpot else { return }
        var spots = model.spots
        guard spots.indices.contains(i) else { return }
        spots.remove(at: i)
        model.setSpots(spots, action: "Remove Spot")
        selectedSpot = spots.isEmpty ? nil : min(i, spots.count - 1)
    }

    /// The chosen spot mended from the next good place round it.
    func otherSource() {
        guard let model, let i = selectedSpot, model.spots.indices.contains(i), pending == nil else { return }
        sourceVariant += 1
        let variant = sourceVariant, spot = model.spots[i]
        Task {
            guard let source = await model.findSpotSource(spot, variant: variant) else { return }
            var spots = model.spots
            guard spots.indices.contains(i), spots[i].centre == spot.centre else { return }
            spots[i].sourcePoint = source
            model.setSpots(spots, action: "Other Source")
        }
    }
}
