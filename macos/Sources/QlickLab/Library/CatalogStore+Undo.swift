import Foundation

/// What Undo puts back. A gesture is undone as a change, not as a whole catalogue: each part it touched
/// (the removed photographs, the stacks, the Archives, the Boxes) goes back as it was before it, and what the catalogue
/// gained since by other means (an import adds Folders, keeps photographs out, files them in a Box, stacks bursts) stays.
extension CatalogStore.Snapshot {
    /// `current` with the change from `after` to `before` made: the gesture that went from `before` to `after`, undone.
    /// Called with the two swapped, it is done again (Redo).
    static func reverting(_ current: Self, from after: Self, to before: Self) -> Self {
        Self(boxes: reverting(boxes: current.boxes, from: after.boxes, to: before.boxes),
             archives: reverting(archives: current.archives, from: after.archives, to: before.archives),
             removed: current.removed.subtracting(after.removed.subtracting(before.removed))
                .union(before.removed.subtracting(after.removed)),
             stacks: reverting(current.stacks, from: after.stacks, to: before.stacks))
    }

    /// Things kept by identity: those the gesture made go, those it took away come back (where they were, as near as
    /// can be), those it changed are as they were before it; the others, and those made since, stay as they are now.
    static func reverting<T: Identifiable & Equatable>(_ current: [T], from after: [T], to before: [T],
                                                     merge: (_ now: T, _ after: T, _ before: T) -> T = { _, _, before in before }) -> [T] {
        guard after != before else { return current }
        let afterByID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [T] = []
        for item in current {
            if let old = beforeByID[item.id] {
                if let new = afterByID[item.id], new != old { result.append(merge(item, new, old)) } else { result.append(item) }
            } else if afterByID[item.id] == nil {
                result.append(item)
            }
        }
        let present = Set(result.map(\.id))
        for (index, old) in before.enumerated() where afterByID[old.id] == nil && !present.contains(old.id) {
            // After the one it followed before the gesture, if it's still there.
            let previous = index > 0 ? before[index - 1].id : nil
            let at = previous.flatMap { id in result.firstIndex { $0.id == id }.map { $0 + 1 } } ?? (index == 0 ? 0 : result.count)
            result.insert(old, at: at)
        }
        return result
    }

    /// The Archives: a field the gesture changed (a name, an order, its Folders) goes back; the rest is as it is now.
    /// An Archive made or removed since is left as it is.
    static func reverting(archives current: [Archive], from after: [Archive], to before: [Archive]) -> [Archive] {
        guard after != before else { return current }
        let afterByID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = current.map { now -> Archive in
            guard let old = beforeByID[now.id], let new = afterByID[now.id], old != new else { return now }
            var archive = now
            if new.name != old.name { archive.name = old.name }
            if new.notes != old.notes { archive.notes = old.notes }
            if new.archived != old.archived { archive.archived = old.archived }
            if new.order != old.order { archive.order = old.order }
            archive.folders = reverting(now.folders, from: new.folders, to: old.folders) { now, new, old in
                var entry = now
                if new.name != old.name { entry.name = old.name }
                if new.folder != old.folder { entry.folder = old.folder; entry.bookmark = old.bookmark }
                if new.film != old.film { entry.film = old.film }
                if new.camera != old.camera { entry.camera = old.camera }
                if new.notes != old.notes { entry.notes = old.notes }
                return entry
            }
            return archive
        }
        // The Archives' order in the sidebar, when the gesture moved them: as the catalogue reads it (`load`).
        if after.map(\.id) != before.map(\.id) || after.map(\.order) != before.map(\.order) {
            result.sort { ($0.order ?? Int.max, $0.createdAt) < ($1.order ?? Int.max, $1.createdAt) }
        }
        return result
    }

    /// The Boxes as they were before the gesture, with the photographs put in a Box or Roll, or taken out, since (an
    /// import filing them) done again on them; and the Boxes and Rolls made since, kept.
    static func reverting(boxes current: [LabBox], from after: [LabBox], to before: [LabBox]) -> [LabBox] {
        guard after != before else { return current }
        guard current != after else { return before }
        let afterLists = frameLists(after), currentLists = frameLists(current), known = ids(of: after).union(ids(of: before))
        func replay(_ frames: [String], _ id: UUID) -> [String] {
            guard let then = afterLists[id], let now = currentLists[id], then != now else { return frames }
            let gone = Set(then).subtracting(now), had = Set(then)
            var kept = frames.filter { !gone.contains($0) }
            for frame in now where !had.contains(frame) && !kept.contains(frame) { kept.append(frame) }
            return kept
        }
        func rebuild(_ box: LabBox) -> LabBox {
            var box = box
            box.frames = replay(box.frames, box.id)
            box.rolls = box.rolls.map { roll in var roll = roll; roll.frames = replay(roll.frames, roll.id); return roll }
            box.boxes = box.boxes.map(rebuild)
            return box
        }
        var result = before.map(rebuild)
        // Boxes and Rolls made since: in the Box they were made in, if it's there; a Box on top otherwise.
        func adopt(_ box: LabBox, parent: UUID?) {
            if !known.contains(box.id) {
                if let parent, let index = result.indices.first(where: { result[$0].path(to: parent) != nil }) {
                    _ = result[index].change(parent) { $0.boxes.append(box) }
                } else { result.append(box) }
                return
            }
            for roll in box.rolls where !known.contains(roll.id) {
                if let index = result.indices.first(where: { result[$0].path(to: box.id) != nil }) {
                    _ = result[index].change(box.id) { $0.rolls.append(roll) }
                }
            }
            for inner in box.boxes { adopt(inner, parent: box.id) }
        }
        for box in current { adopt(box, parent: nil) }
        return result
    }

    private static func frameLists(_ boxes: [LabBox]) -> [UUID: [String]] {
        var lists: [UUID: [String]] = [:]
        for box in boxes.flatMap(\.all) {
            lists[box.id] = box.frames
            for roll in box.rolls { lists[roll.id] = roll.frames }
        }
        return lists
    }

    private static func ids(of boxes: [LabBox]) -> Set<UUID> {
        Set(boxes.flatMap(\.all).flatMap { [$0.id] + $0.rolls.map(\.id) })
    }
}
