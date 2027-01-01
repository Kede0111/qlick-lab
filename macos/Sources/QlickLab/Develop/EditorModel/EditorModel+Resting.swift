// Qlick Lab — GPL-3.0-only. Part of EditorModel (Develop/EditorModel.swift holds its stored state).
import Foundation

/// A photograph opened on its kept develop (`renderArchive`, this engine's, of these very edits) already shows what
/// developing it again would. Its own develop, needed to work on it, waits until the photograph is rested on, so that
/// walking through a folder develops nothing. Whatever needs it meanwhile (an edit, a zoom, the crop) starts it at once.
extension EditorModel {
    /// How long a photograph is looked at before it's developed: longer than between two steps of an unhurried walk,
    /// shorter than it takes to look and reach for a control.
    nonisolated static let restDelay = Duration.milliseconds(600)

    /// The photograph just opened shows its kept develop, or is about to: its own waits.
    func rest() {
        hideActivity()
        resting = true
        restedRevision = revision
        let generation = sourceGeneration, delay = restDelay
        restTimer?.cancel()
        restTimer = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard let self, !Task.isCancelled, generation == self.sourceGeneration else { return }
            self.endRest()
        }
    }

    /// The photograph is developed now. `marked`: it says so if it takes a while, since what's asked for waits for it.
    func endRest(marked: Bool = false) {
        guard resting else { return }
        cancelRest()
        guard ready, source != nil, !closing, !previewCurrent else { return }
        if marked { restedRevision = nil; scheduleActivity() }
        scheduleRender()
    }

    func cancelRest() {
        restTimer?.cancel(); restTimer = nil
        if resting { resting = false }
    }

    /// The canvas shows a develop kept for the photograph as it is, whose own is still to come: nothing to say about it.
    var showsRestedRender: Bool { image == nil && restedRevision == revision }

    /// The photograph's own develop is still to come, under its kept one: what needs it can be asked for already.
    var awaitsDevelop: Bool { image == nil && source != nil && !renderFailed && (resting || showsKeptRender) }

    /// Does `action` once the photograph is developed, which starts now. Another photograph opened first forgets it.
    func onceDeveloped(_ action: @escaping @MainActor (EditorModel) -> Void) {
        guard awaitsDevelop else { return }
        afterDevelop = action
        endRest(marked: true)
    }

    func runAfterDevelop() {
        guard !interacting, image != nil, let action = afterDevelop else { return }
        afterDevelop = nil
        action(self)
    }
}
