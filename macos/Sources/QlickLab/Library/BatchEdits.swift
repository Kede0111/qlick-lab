// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// What Apply does to the photographs chosen, all at once: edits pasted first; then, to those a film develops, a recipe,
/// saved grain and halation, each one's own exposure and white balance; to a lab's scans, a saved setting and each one's
/// own black and white points.
struct BatchEdits: Equatable {
    /// Edits already made on another photograph: those copied, or those of the one developed before.
    enum Pasted: Equatable { case copied, previous }
    var pasted: Pasted?
    var recipe: PresetFile?
    var exposure: LabExposure?
    var whiteBalance = false
    var grain: SectionPreset?
    var halation: SectionPreset?
    var blackPoint = false
    var whitePoint = false
    /// A saved setting for the scans, by their kind.
    var scanPresets: [PresetSection: SectionPreset] = [:]

    var film: Bool { recipe != nil || whiteBalance || exposure != nil || grain != nil || halation != nil }
    var scan: Bool { blackPoint || whitePoint || !scanPresets.isEmpty }
    var isEmpty: Bool { pasted == nil && !film && !scan }

    /// Whether some of it, the same whatever the picture, is for a photograph of `kind`.
    func changes(_ kind: ScanKind) -> Bool {
        pasted != nil || (kind == .off && (recipe != nil || exposure != nil)) || !settings(for: kind).isEmpty
    }

    /// What it writes of a scan's points, as the helper read them: none it wasn't asked for, nor one that's no black or white.
    func points(black: JSONValue, white: JSONValue) -> [(String, JSONValue)] {
        [(blackPoint, ScanControls.blackPoint, black), (whitePoint, ScanControls.whitePoint, white)].compactMap { wanted, path, read in
            wanted && read.array.count == 3 && ScanControls.level(read) <= 0.5 ? (path, ScanControls.point(read)) : nil
        }
    }

    /// The settings it gives a photograph of `kind` as they are, whatever the picture.
    func settings(for kind: ScanKind) -> [(String, JSONValue)] {
        guard kind != .off else { return (grain?.settings(.grain) ?? []) + (halation?.settings(.halation) ?? []) }
        return PresetSection(kind).flatMap { section in scanPresets[section]?.settings(section) } ?? []
    }
}

/// The photographs Apply was opened on.
struct ApplyTargets: Identifiable {
    let id = UUID()
    /// In the order they're shown.
    let all: [URL]
    let film: [URL]
    let scans: [URL]
    /// What's chosen as it opens.
    var edits = BatchEdits()
}

extension EditorModel {
    /// Opens Apply on `items`.
    func chooseApplying(to items: [URL], edits: BatchEdits = BatchEdits()) {
        guard canChangeEdits, !items.isEmpty else { return NSSound.beep() }
        let scans = Set(items.filter { onlyScans([$0]) })
        lab.applying = ApplyTargets(all: items, film: items.filter { !scans.contains($0) }, scans: items.filter(scans.contains), edits: edits)
    }

    /// The edits Apply can paste: those copied, unless the photograph they came from had none, and the last one's.
    func edits(pasted: BatchEdits.Pasted) -> (state: EditState, groups: Set<EditGroup>)? {
        switch pasted {
        case .copied: copiedEdits.flatMap { $0.edited ? ($0.state, $0.groups) : nil }
        case .previous: previousEdits.map { ($0, EditGroup.standard) }
        }
    }

    /// A section's settings to apply: as the film has it, off, or one the photographer saved.
    func batchPresets(_ section: PresetSection) -> [SectionPreset] {
        let plain = plainState.params
        return [SectionPreset(name: "As the Film", values: Dictionary(uniqueKeysWithValues: section.paths.map { ($0, plain[$0]) })),
                SectionPreset(name: "Off", values: ["film_render.\(section.rawValue).active": .bool(false)])] + SectionPresets.shared.list(section)
    }

    /// The same for the scans among `items`: as the lab scanned them, or one saved for their kind.
    func batchScanPresets(for items: [URL]) -> [(name: String, presets: [PresetSection: SectionPreset])] {
        let plain = Dictionary(uniqueKeysWithValues: [ScanKind.color, .blackAndWhite].compactMap { kind in
            PresetSection(kind).map { section in
                let params = plainState.declared(kind, defaults: defaults).params
                return (section, SectionPreset(name: "As Scanned", values: Dictionary(uniqueKeysWithValues: section.paths.map { ($0, params[$0]) })))
            }
        })
        return [("As Scanned", plain)] + scanPresets(for: items).map { ($0.preset.name, [$0.section: $0.preset]) }
    }

    /// Everything of `edits` that's the same whatever the picture, as one change to a photograph's edits. What's measured
    /// on each one (its white balance, a scan's points) comes after. Nil for a photograph none of it is for.
    func batchChange(_ edits: BatchEdits) async throws -> (EditState) -> EditState? {
        var recipe: ((EditState) -> EditState)?
        if let preset = edits.recipe, let engine { recipe = try await recipeChange(preset, with: engine) }
        let pasted = edits.pasted.flatMap { self.edits(pasted: $0) }
        return { base in
            guard edits.changes(base.scan) else { return nil }
            var next = base
            if let pasted { next = EditGroup.merge(pasted.groups, from: pasted.state, into: next) }
            if !base.isScan {
                if let recipe { next = recipe(next) }
                edits.exposure?.apply(to: &next)
            }
            for (path, value) in edits.settings(for: base.scan) { next.params[path] = value }
            return next
        }
    }

    /// Everything Apply was asked for, on the photographs given, as one undo step, those on screen first:
    /// what each one's edits take at once, then what's read on each picture, written as it's found. Stop ends it between
    /// photographs; what's done stays.
    func labApply(_ edits: BatchEdits, to items: [URL]) {
        guard canChangeOthers, !items.isEmpty, !edits.isEmpty, engine != nil else { return }
        applyTask?.cancel()
        let previous = applyTask
        let raws = edits.whiteBalance ? items.filter { Self.rawExtensions.contains($0.photoFile.pathExtension.lowercased()) } : []
        applyTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            defer { self.backgroundWork = nil }
            self.autoBalancePending.formUnion(raws.map(\.photoFile))
            defer { self.autoBalancePending.subtract(raws.map(\.photoFile)) }
            let onScreen = self.thumbnailsOnScreen
            let ordered = items.filter { onScreen.contains($0) } + items.filter { !onScreen.contains($0) }
            var changes: SidecarChanges = [:], changed: Set<URL> = [], developed: [URL] = [], scans: [URL] = []
            do {
                let change = try await self.batchChange(edits)
                guard !Task.isCancelled else { return }
                changes = await self.changeEditsInBatches(ordered, title: "Applying") { item, base in
                    if base.isScan { scans.append(item) } else { developed.append(item) }
                    guard let next = change(base) else { return nil }
                    if next != base { changed.insert(item) }
                    return next
                }
                if let preset = edits.recipe { for item in developed { changes.note(item.photoFile, self.notePresetApplied(preset.url, to: item)) } }
                if !raws.isEmpty, !Task.isCancelled {
                    let balanced = await self.balanceInBatches(ordered, onlyPending: true)
                    changes.follow(balanced)
                    changed.formUnion(items.filter { balanced.keys.contains($0.photoFile) })
                }
                if edits.blackPoint || edits.whitePoint, !Task.isCancelled {
                    let (written, read) = await self.readScanPoints(edits, of: scans)
                    changes.follow(written)
                    changed.formUnion(read)
                }
            } catch {
                self.report(error)
            }
            self.registerSidecarUndo(changes, action: "Apply")
            self.libraryNote = LibraryNote(text: "Applied", detail: nil, count: changed.count, serial: (self.libraryNote?.serial ?? 0) + 1)
            guard !Task.isCancelled else { return }
            self.backgroundWork = nil
            let stale = self.lab.previewBuilder.automatic ? items.filter(self.lab.previewBuilder.needs) : []
            if !stale.isEmpty { self.lab.previewBuilder.build(stale) }
        }
    }

    /// The black and white points `edits` asks for, read by `helper` on `scan`.
    func scanPoints(_ edits: BatchEdits, of scan: URL, generation: Double, helper: EngineClient) async -> [(String, JSONValue)] {
        let command: [String: JSONValue] = ["command": EngineCommand.scanPoints.json, "input": .string(scan.photoFile.path),
                                            "source_generation": .number(generation), "params": labEdits(for: scan).state.params]
        guard let (_, result) = try? await helper.request(command) else { return [] }
        return edits.points(black: result["black"], white: result["white"])
    }

    /// Each scan's own black and white points, read by a helper of their own and written a few at a time. What was changed
    /// in the sidecars, and the scans given theirs.
    private func readScanPoints(_ edits: BatchEdits, of scans: [URL]) async -> (SidecarChanges, Set<URL>) {
        guard !scans.isEmpty, let paths = labEnginePaths, let helper = try? EngineClient(paths: paths, quality: .utility) else { return ([:], []) }
        helper.label = "points"
        defer { Task.detached(priority: .utility) { helper.stop() } }
        var changes: SidecarChanges = [:], written: Set<URL> = []
        for start in stride(from: 0, to: scans.count, by: 4) {
            var found: [URL: [(String, JSONValue)]] = [:]
            let batch = Array(scans[start..<min(start + 4, scans.count)])
            for (index, scan) in batch.enumerated() {
                if Task.isCancelled { break }
                backgroundWork = ("Reading the points", start + index, scans.count)
                let points = await scanPoints(edits, of: scan, generation: Double(start + index + 1), helper: helper)
                if !points.isEmpty { found[scan] = points }
            }
            if !found.isEmpty {
                let points = found
                changes.follow(await changeEditsInBatches(batch.filter { points[$0] != nil }, title: nil) { item, base in
                    guard base.isScan else { return nil }
                    var next = base
                    for (path, value) in points[item] ?? [] { next.params[path] = value }
                    written.insert(item)
                    return next
                })
            }
            if Task.isCancelled { break }
        }
        return (changes, written)
    }
}

extension LabDeveloper {
    /// `item` as Apply would leave it: `change` made to its edits, and what `edits` measures on each picture. Nothing is
    /// written, and the image isn't kept.
    func preview(_ edits: BatchEdits, _ change: (EditState) -> EditState?, of item: URL, longSide: Int) async -> CGImage? {
        guard let engine = helper() else { return nil }
        defer { stopSoon() }
        let own = model.labEdits(for: item).state
        var state = change(own) ?? own
        if state.isScan, edits.blackPoint || edits.whitePoint {
            // A generation of its own, so the helper doesn't mistake its source for the one it develops.
            let points = await model.scanPoints(edits, of: item, generation: Double(UInt32.random(in: 1_000_000...UInt32.max)), helper: engine)
            for (path, value) in points { state.params[path] = value }
        } else if !state.isScan, edits.whiteBalance, let balance = await model.autoBalances([item], helper: engine)[item.photoFile] {
            state.setBalance(balance)
        }
        guard !Task.isCancelled else { return nil }
        return await model.labDevelop(item, edits: state, longSide: longSide, engine: engine)
    }
}
