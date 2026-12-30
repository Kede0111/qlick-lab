// Qlick Lab — GPL-3.0-only.
import Foundation

/// An Apply asked for, from the click until its last photograph is done. The one opened meanwhile goes before the others.
@MainActor final class ApplyRun {
    let turn: Int
    let edits: BatchEdits
    /// Those it isn't done with.
    var left: Set<URL>
    /// Those being done ahead of the others.
    var ahead: [URL: Task<Void, Never>] = [:]
    var changes: SidecarChanges = [:]
    var changed: Set<URL> = []
    var unread = 0
    /// What's the same for all of them (`EditorModel.batchChange`), made once.
    private var change: Task<(EditState, Bool) -> EditState?, Error>?

    init(turn: Int, edits: BatchEdits, items: [URL]) {
        self.turn = turn; self.edits = edits; left = Set(items)
    }

    /// Whether `item` is still to come, and not being done ahead of the others.
    func isWaiting(_ item: URL) -> Bool {
        guard left.contains(item) else { return false }
        return ahead[item] == nil
    }

    func change(in model: EditorModel) async throws -> (EditState, Bool) -> EditState? {
        let task = change ?? Task { try await model.batchChange(edits) }
        change = task
        return try await task.value
    }
}

/// What was changed by hand on a photograph while changes to several were still on their way to it: what was asked for
/// before leaves it as it is.
struct HandEdits {
    private struct Mark<Value: Equatable> {
        /// The last change to several asked for when it was made (`EditorModel.applyCount`).
        var turn: Int
        var was: Value
        func holds(_ now: Value, since asked: Int) -> Bool { turn >= asked && now != was }
    }
    private var params: [String: Mark<JSONValue>] = [:]
    private var film: Mark<String>?, paper: Mark<String>?, crop: Mark<CropSettings>?, border: Mark<BorderSettings>?

    mutating func note(from old: EditState, to new: EditState, turn: Int) {
        // Moved several times since the last thing asked for: what it was before the first.
        func mark<Value>(_ known: Mark<Value>?, _ old: Value, _ new: Value) -> Mark<Value>? {
            old == new || known?.turn == turn ? known : Mark(turn: turn, was: old)
        }
        for path in Self.changed(old.params, new.params) { params[path] = mark(params[path], old.params[path], new.params[path]) }
        film = mark(film, old.film, new.film)
        paper = mark(paper, old.paper, new.paper)
        crop = mark(crop, old.crop, new.crop)
        border = mark(border, old.border, new.border)
    }

    /// `next`, made of `now` by what was asked for as `turn`, with what was changed by hand since.
    func kept(from now: EditState, in next: EditState, since turn: Int) -> EditState {
        var next = next
        for (path, mark) in params where mark.holds(now.params[path], since: turn) { next.params[path] = now.params[path] }
        if film?.holds(now.film, since: turn) == true { next.film = now.film }
        if paper?.holds(now.paper, since: turn) == true { next.paper = now.paper }
        if crop?.holds(now.crop, since: turn) == true { next.crop = now.crop }
        if border?.holds(now.border, since: turn) == true { next.border = now.border }
        return next
    }

    /// The settings that differ, by their paths.
    private static func changed(_ old: JSONValue, _ new: JSONValue, under path: String = "") -> [String] {
        guard old != new else { return [] }
        guard case .object(let before) = old, case .object(let after) = new else { return path.isEmpty ? [] : [path] }
        return Set(before.keys).union(after.keys).flatMap { key in
            changed(before[key] ?? .null, after[key] ?? .null, under: path.isEmpty ? key : path + "." + key)
        }
    }
}

extension EditorModel {
    /// Whether something asked for on several photographs is still to come to `item`, soon enough to wait for it.
    private func waits(_ item: URL) -> Bool {
        applyRuns.contains { $0.left.contains(item) } || turnItems.values.contains { $0.once && $0.items.contains(item) }
    }

    /// The photograph just opened, or open as Apply is asked for, gets what's still to come to it before the others do.
    /// It's developed once it has: never as it was, then again. Not held for long: a slow disk shows it as it is first.
    func applyToOpened(holding: Bool) {
        guard let item = sourceItem, applyTask != nil, waits(item) else { return }
        let id = UUID()
        if holding {
            applyHold = id
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(6))
                self?.endApplyHold(id)
            }
        }
        Task { [weak self] in
            // In the order they were asked for: each builds on the one before.
            for turn in 1...max(1, self?.applyCount ?? 1) {
                while let self, self.turnItems[turn]?.items.contains(item) == true { try? await Task.sleep(for: .milliseconds(30)) }
                guard let self else { return }
                guard let run = self.applyRuns.first(where: { $0.turn == turn }), run.left.contains(item) else { continue }
                let task = run.ahead[item] ?? Task { await self.applyAhead(run, item) }
                run.ahead[item] = task
                await task.value
            }
            self?.endApplyHold(id)
        }
    }

    func endApplyHold(_ id: UUID? = nil) {
        guard applyHold != nil, id == nil || id == applyHold else { return }
        applyHold = nil
        if ready, source != nil, !closing, !previewCurrent { scheduleRender() }
    }

    /// All of `run` on `item` alone, now.
    private func applyAhead(_ run: ApplyRun, _ item: URL) async {
        defer { run.left.remove(item); run.ahead[item] = nil }
        do {
            let change = try await run.change(in: self)
            guard !Task.isCancelled else { return }
            var developed = false
            run.changes.follow(await changeEditsInBatches([item], title: nil, turn: run.turn) { item, base in
                developed = !base.isScan
                return self.applying(run, change, to: item, base)
            })
            if developed, let preset = run.edits.recipe { run.changes.note(item.photoFile, notePresetApplied(preset.url, to: item)) }
            let photo = item.photoFile
            if developed, run.edits.balance == .auto, Self.isRaw(item), autoBalanceOpening.insert(photo).inserted {
                let found = await autoBalances([item])
                autoBalanceOpening.remove(photo)
                if !Task.isCancelled {
                    autoBalancePending.insert(photo)
                    let balanced = await writeBalances(found, to: [item], onlyPending: true, turn: run.turn)
                    if !balanced.isEmpty { run.changed.insert(item) }
                    run.changes.follow(balanced)
                }
                autoBalancePending.remove(photo)
            }
            guard run.edits.reads(scan: !developed), !Task.isCancelled, !resetSince(item, turn: run.turn) else { return }
            guard let read = try await readAhead(run.edits, item, scan: !developed), !Task.isCancelled else { return }
            run.changes.follow(await changeEditsInBatches([item], title: nil, turn: run.turn) { item, base in
                run.changed.insert(item)
                return read(base)
            })
        } catch {
            run.unread += 1
            FileHandle.standardError.write(Data("apply \(item.lastPathComponent): \(error.localizedDescription)\n".utf8))
        }
    }

    /// What's read on the picture of `item`. The helper that develops the open photograph reads a scan: it's the same file
    /// it needs next. One developed on a film to be levelled takes a helper of its own.
    private func readAhead(_ edits: BatchEdits, _ item: URL, scan: Bool) async throws -> ((EditState) -> EditState)? {
        if scan, item == sourceItem, let engine {
            if let read = try? await reading(edits, of: item, scan: true, generation: Double(sourceGeneration), helper: engine) { return read }
        }
        guard let paths = labEnginePaths else { throw CocoaError(.fileReadUnknown) }
        let helper = try EngineClient(paths: paths, quality: .userInitiated)
        helper.label = "points"
        defer { Task.detached(priority: .utility) { helper.stop() } }
        return try await reading(edits, of: item, scan: scan, generation: 1, helper: helper)
    }

    /// What `run` makes of `item`, but for what's read on its picture; nil when that's nothing.
    func applying(_ run: ApplyRun, _ change: (EditState, Bool) -> EditState?, to item: URL, _ base: EditState) -> EditState? {
        guard let next = change(base, Self.isRaw(item)) else { return nil }
        if next != base { run.changed.insert(item) }
        // Nothing but what's read on its picture, next: its sidecar isn't written twice.
        else if !run.edits.film, run.edits.pasted == nil { return nil }
        return next
    }

    /// A change to the open photograph that isn't made by hand.
    func notByHand(_ change: () -> Void) {
        let was = changingByHand
        changingByHand = false
        change()
        changingByHand = was
    }
}
