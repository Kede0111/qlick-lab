// Qlick Lab — GPL-3.0-only.
import Foundation

/// A sealed Roll: photographs kept out of sight, as on a film still in its cartridge, until the Roll is developed. A
/// choice made for one Roll, never a default. Only the catalogue knows of it (`BoxRoll.sealedAt`): the files, their
/// marks and their edits stay as they are, and unsealing or deleting the Roll shows them again.
///
/// Its photographs are left out of every listing as those removed from the lab are (`PhotoFolder.excluded`): their
/// Folder's, their Archive's, All, Picks, the search, the counts. Opening the Roll shows the darkroom instead of the
/// contact sheet (`DarkroomRoom`).
enum SealedRoll {
    /// The photographs of every sealed Roll of `boxes`, by path.
    static func frames(in boxes: [LabBox]) -> Set<String> {
        var frames: Set<String> = []
        func look(_ box: LabBox) {
            for roll in box.rolls where roll.isSealed { frames.formUnion(roll.frames) }
            box.boxes.forEach(look)
        }
        boxes.forEach(look)
        return frames
    }

    /// The seal of the Roll as it is `now` on `roll`, an earlier copy of it put back by an undo, when it was sealed or
    /// developed since `then`: undoing an older gesture never seals a Roll that has been developed.
    static func keeping(_ now: BoxRoll?, since then: BoxRoll?, on roll: BoxRoll) -> BoxRoll {
        guard let now, let then, now.sealedAt != then.sealedAt || now.developedAt != then.developedAt else { return roll }
        var roll = roll
        roll.sealedAt = now.sealedAt; roll.developedAt = now.developedAt
        return roll
    }
}

extension BoxRoll {
    /// Its photographs wait to be developed. A Smart Roll never is: its rules fill it as it's looked at.
    var isSealed: Bool { sealedAt != nil && !isSmart }

    /// The film stock loaded in it, by its id, when its look is a film.
    var filmID: String? { look.flatMap { $0.hasPrefix("film:") ? String($0.dropFirst(5)) : nil } }
}

extension ProjectStore {
    /// Seals a Roll, or lifts its seal without developing it.
    func setSealed(_ on: Bool, roll id: UUID, in boxID: UUID) {
        changeRoll(id, in: boxID) { roll in
            guard !roll.isSmart, roll.isSealed != on else { return }
            roll.sealedAt = on ? Date() : nil
            if on { roll.developedAt = nil }
        }
    }

    /// The Roll is developed: its photographs are listed again, and it says when.
    func setDeveloped(roll id: UUID, in boxID: UUID) {
        changeRoll(id, in: boxID) { roll in
            guard roll.isSealed else { return }
            roll.sealedAt = nil
            roll.developedAt = Date()
        }
    }

    /// Whether the photograph at `url` waits in a sealed Roll.
    func isSealed(_ url: URL) -> Bool { sealed.contains(url.photoFile.labStandardized.path) }

    /// The first frames drawn on a Roll's leader: never one that waits in a sealed Roll, this one or another.
    func leader(_ frames: [String]) -> [String] {
        Array((sealed.isEmpty ? frames[...] : frames.filter { !sealed.contains($0) }[...]).prefix(2))
    }

    /// Whether the holder is a sealed Roll.
    func isSealed(_ holder: Holder?) -> Bool {
        guard case .roll(let id, let box)? = holder else { return false }
        return boxRoll(id, in: box)?.roll.isSealed == true
    }

    func changeRoll(_ id: UUID, in boxID: UUID, _ change: (inout BoxRoll) -> Void) {
        changeBox(boxID) { box in
            if let index = box.rolls.firstIndex(where: { $0.id == id }) { change(&box.rolls[index]) }
        }
    }
}

extension LabState {
    /// The sealed Roll open in the lab, with where it is: the darkroom shows it in place of the contact sheet.
    var openSealedRoll: (holder: Holder, roll: BoxRoll)? {
        guard case .roll(let id, let box)? = openView, let roll = projects.boxRoll(id, in: box)?.roll, roll.isSealed else { return nil }
        return (.roll(id, box: box), roll)
    }

    /// Seals the Roll, as one undo step, and opens it: its photographs leave every list until it's developed.
    func sealRoll(_ id: UUID, in box: UUID) {
        guard !model.cropping else { return }
        if undoable("Seal Roll", { projects.setSealed(true, roll: id, in: box); return true }) { open(.roll(id, box: box)) }
    }

    /// Lifts the seal without developing: the photographs are listed again as they were. One undo step.
    func unsealRoll(_ id: UUID, in box: UUID) {
        undoable("Open Roll Without Developing") { projects.setSealed(false, roll: id, in: box); return true }
    }

    /// What's listed follows the photographs sealed or unsealed, as `followRemoved` does; the Folders' trees are read
    /// off the main thread. A photograph open that has just been sealed closes.
    func followSealed(_ changed: Set<String>) {
        for root in projects.folders.roots where changed.contains(where: { $0.hasPrefix(root.path + "/") }) {
            projects.folders.rescan(root)
        }
        projects.countAll()
        if let source = model.source, projects.isSealed(source) { model.flushSidecar(); model.forgetPhotograph() }
        model.library.refreshNow()
    }
}
