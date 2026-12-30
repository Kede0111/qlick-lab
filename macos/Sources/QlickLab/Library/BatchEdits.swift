// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The white balances Apply gives RAWs: White Balance's own list in Develop.
enum BatchBalance: String, CaseIterable, Sendable {
    case asShot = "as_shot", auto, daylight, tungsten, filmLight = "film_light"

    var title: String {
        switch self {
        case .asShot: "As Shot"
        case .auto: "Auto"
        case .daylight: "Daylight"
        case .tungsten: "Tungsten"
        case .filmLight: "Film Light"
        }
    }

    /// The balance on `state`; Auto is read on each picture, and written after. Film Light is that of the photograph's own film.
    func apply(to state: inout EditState, stocks: [Stock]) {
        guard self != .auto else { return }
        state.params[WhiteBalanceSection.mode] = .string(rawValue)
        guard self == .filmLight else { return }
        state.params[WhiteBalanceSection.temperature] = .number(stocks.first { !$0.paper && $0.id == state.film }?.lightKelvin ?? 5500)
        state.params[WhiteBalanceSection.tint] = .number(1)
    }
}

/// What Apply does to the photographs chosen, all at once: edits pasted first; then, to those a film develops, a recipe, a
/// film, a paper, saved grain and halation, each one's own exposure and white balance; to a lab's scans, a saved setting and
/// each one's own black and white points and film's edges; and each one levelled by its own lines.
struct BatchEdits: Equatable {
    /// Edits already made on another photograph: those copied, or those of the one developed before.
    enum Pasted: Equatable { case copied, previous }
    var pasted: Pasted?
    var recipe: PresetFile?
    var exposure: LabExposure?
    var balance: BatchBalance?
    var stock: String?
    var paper: String?
    var grain: SectionPreset?
    var halation: SectionPreset?
    var blackPoint = false
    var whitePoint = false
    /// Each one cropped to its own film's edges.
    var filmEdges = false
    /// Each one levelled by its own lines.
    var straighten = false
    /// A saved setting for the scans, by their kind.
    var scanPresets: [PresetSection: SectionPreset] = [:]

    var film: Bool { recipe != nil || stock != nil || paper != nil || balance != nil || exposure != nil || grain != nil || halation != nil }
    var scan: Bool { points || filmEdges || !scanPresets.isEmpty }
    /// What's read on each scan.
    var points: Bool { blackPoint || whitePoint }
    var isEmpty: Bool { pasted == nil && !film && !scan && !straighten }

    /// Whether something is to be read on a picture, a lab's scan or not.
    func reads(scan: Bool) -> Bool { straighten || (scan && (points || filmEdges)) }

    /// Whether some of it, the same whatever the picture, is for a photograph of `kind`, a RAW or not.
    func changes(_ kind: ScanKind, raw: Bool) -> Bool {
        pasted != nil || !settings(for: kind).isEmpty
            || (kind == .off && (recipe != nil || stock != nil || paper != nil || exposure != nil || (raw && balance != nil && balance != .auto)))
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
        // Which are a lab's scans decides what it offers.
        guard items.allSatisfy({ $0 == sourceItem || library.knows($0) }) else {
            showWork("Reading the photographs", items.count)
            Task { [weak self] in
                await self?.learn(items)
                if self?.applyTask == nil { self?.backgroundWork = nil }
                self?.showApplying(to: items, edits: edits)
            }
            return
        }
        showApplying(to: items, edits: edits)
    }

    private func showApplying(to items: [URL], edits: BatchEdits) {
        guard canChangeEdits, lab.applying == nil else { return }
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

    static func isRaw(_ item: URL) -> Bool { rawExtensions.contains(item.photoFile.pathExtension.lowercased()) }

    /// Everything of `edits` that's the same whatever the picture, as one change to a photograph's edits. What's measured
    /// on each one (its white balance, its lean, a scan's points and edges) comes after. Nil for a photograph none of it is for.
    func batchChange(_ edits: BatchEdits) async throws -> (_ base: EditState, _ raw: Bool) -> EditState? {
        var recipe: ((EditState) -> EditState)?
        if let preset = edits.recipe, let engine { recipe = try await recipeChange(preset, with: engine) }
        let pasted = edits.pasted.flatMap { self.edits(pasted: $0) }
        let stocks = stocks
        return { base, raw in
            guard edits.changes(base.scan, raw: raw) else { return nil }
            var next = base
            if let pasted { next = EditGroup.merge(pasted.groups, from: pasted.state, into: next) }
            if !base.isScan {
                if let recipe { next = recipe(next) }
                // Each is chosen by itself here: a film leaves the paper as it is.
                if let film = edits.stock { next = PreviewRules.choosing(film, paper: false, keepPaper: true, in: next, stocks: stocks) }
                if let paper = edits.paper {
                    next = PreviewRules.choosing(paper, paper: true, keepPaper: true, in: next, stocks: stocks)
                    // A paper chosen is a paper used, a slide aside: it's scanned as it is.
                    if stocks.first(where: { !$0.paper && $0.id == next.film })?.positive != true { next.params["io.scan_film"] = .bool(false) }
                }
                edits.exposure?.apply(to: &next)
                if raw { edits.balance?.apply(to: &next, stocks: stocks) }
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
        let raws = edits.balance == .auto ? items.filter(Self.isRaw) : []
        showWork("Applying", items.count)
        inTurn { [weak self] in
            guard let self else { return }
            defer { self.backgroundWork = nil }
            self.autoBalancePending.formUnion(raws.map(\.photoFile))
            defer { self.autoBalancePending.subtract(raws.map(\.photoFile)) }
            let onScreen = self.thumbnailsOnScreen
            let ordered = items.filter { onScreen.contains($0) } + items.filter { !onScreen.contains($0) }
            var changes: SidecarChanges = [:], changed: Set<URL> = [], developed: [URL] = [], read: [URL] = [], unread = 0
            do {
                let change = try await self.batchChange(edits)
                guard !Task.isCancelled else { return }
                changes = await self.changeEditsInBatches(ordered, title: "Applying") { item, base in
                    if !base.isScan { developed.append(item) }
                    if edits.reads(scan: base.isScan) { read.append(item) }
                    guard let next = change(base, Self.isRaw(item)) else { return nil }
                    if next != base { changed.insert(item) }
                    // Nothing but what's read on its picture, next: its sidecar isn't written twice.
                    else if !edits.film, edits.pasted == nil { return nil }
                    return next
                }
                if let preset = edits.recipe { for item in developed { changes.note(item.photoFile, self.notePresetApplied(preset.url, to: item)) } }
                if !raws.isEmpty, !Task.isCancelled {
                    let balanced = await self.balanceInBatches(ordered, onlyPending: true)
                    changes.follow(balanced)
                    changed.formUnion(items.filter { balanced.keys.contains($0.photoFile) })
                }
                if !read.isEmpty, !Task.isCancelled {
                    let pictures = await self.readPictures(edits, read)
                    changes.follow(pictures.changes)
                    changed.formUnion(pictures.written)
                    unread = pictures.unread
                }
            } catch {
                self.report(error)
            }
            self.registerSidecarUndo(changes, action: "Apply")
            self.libraryNote = LibraryNote(text: "Applied", detail: unread == 0 ? nil : "\(unread) couldn’t be read", count: changed.count, serial: (self.libraryNote?.serial ?? 0) + 1)
            guard !Task.isCancelled else { return }
            self.backgroundWork = nil
            let stale = self.lab.previewBuilder.automatic ? items.filter(self.lab.previewBuilder.needs) : []
            if !stale.isEmpty { self.lab.previewBuilder.build(stale) }
        }
    }

    /// The black and white points `edits` asks for, read by `helper` on `scan`.
    func scanPoints(_ edits: BatchEdits, of scan: URL, generation: Double, helper: EngineClient) async throws -> [(String, JSONValue)] {
        let command: [String: JSONValue] = ["command": EngineCommand.scanPoints.json, "input": .string(scan.photoFile.path),
                                            "source_generation": .number(generation), "params": labEdits(for: scan).state.params]
        // The same picture with the same edits: known already.
        let file = scan.photoFile, encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let params = (try? encoder.encode(command["params"])).map { String(decoding: $0, as: UTF8.self) }
        let key = await Task.detached(priority: .userInitiated) { ScanReadings.key(file) }.value.flatMap { file in params.map { "points|" + file + $0 } }
        if let key, let known: [JSONValue] = ScanReadings.shared.reading(key) { return edits.points(black: known[0], white: known[1]) }
        let (_, result) = try await helper.request(command)
        if let key { ScanReadings.shared.note([result["black"], result["white"]], for: key) }
        return edits.points(black: result["black"], white: result["white"])
    }

    /// What `edits` asks to read on `item`, by `helper`, as a change to its edits; nil when there's nothing, an error
    /// when it can't be read. The points and the film's edges are for a lab's scan alone.
    func reading(_ edits: BatchEdits, of item: URL, scan: Bool, generation: Double, helper: EngineClient) async throws -> ((EditState) -> EditState)? {
        let points = edits.points && scan ? try await scanPoints(edits, of: item, generation: generation, helper: helper) : []
        // The film's own edges are no horizon: a scan is levelled by what lies inside them.
        let frame = scan && (edits.filmEdges || edits.straighten) ? try await FilmEdges.find(in: item.photoFile, engine: helper) : nil
        let level = edits.straighten ? await level(of: item, scan: scan, within: frame?.rect, helper: helper) : nil
        let cut = edits.filmEdges ? frame : nil
        guard !points.isEmpty || cut != nil || level != nil else { return nil }
        let margin = FilmEdges.margin / 100
        return { base in
            var next = base
            for (path, value) in points { next.params[path] = value }
            // One cropped by hand that shows no border stays.
            if let cut { next.crop = next.crop.film != nil ? next.crop.refilmed(cut) : next.crop.isInside(cut) ? next.crop : next.crop.filmed(cut, margin: margin) }
            if let level { next.crop = next.crop.straightened(to: level.angle, size: level.size) }
            return next
        }
    }

    /// How far to turn `item` to level it, and the size it's turned on; nil when there's nothing to go by. As in Develop, it's
    /// read on the photograph developed; a scan on its file, inside its film's edges.
    private func level(of item: URL, scan: Bool, within: CGRect?, helper: EngineClient) async -> (angle: Double, size: CGSize)? {
        if scan {
            let file = item.photoFile
            let key = await Task.detached(priority: .userInitiated) { ScanReadings.key(file) }.value.map { "level|\($0)|\(within ?? .zero)" }
            if let key, let known: [Double] = ScanReadings.shared.reading(key) { return known.isEmpty ? nil : (known[0], CGSize(width: known[1], height: known[2])) }
            guard let image = await Task.detached(priority: .userInitiated, operation: { FilmEdges.picture(of: file) }).value else { return nil }
            let level = await AutoStraighten.level(image, within: within?.insetBy(dx: 0.015, dy: 0.015), engine: helper)
            if let key, helper.runningLaunch != nil { ScanReadings.shared.note(level.map { [$0, Double(image.width), Double(image.height)] } ?? [], for: key) }
            return level.map { ($0, CGSize(width: image.width, height: image.height)) }
        }
        var size = CGSize.zero
        guard let image = await labDevelop(item, longSide: Int(FilmEdges.longSide), engine: helper, whole: true, sized: { size = $0 }), size.width > 0,
              let angle = await AutoStraighten.level(image, engine: helper) else { return nil }
        return (angle, size)
    }

    /// What's read on each picture, by a helper of its own, and written a few at a time, the one being cropped last.
    /// What was changed in the sidecars, the pictures given theirs, and how many couldn't be read, tried twice.
    private func readPictures(_ edits: BatchEdits, _ items: [URL]) async -> (changes: SidecarChanges, written: Set<URL>, unread: Int) {
        guard !items.isEmpty else { return ([:], [], 0) }
        guard let paths = labEnginePaths else { return ([:], [], items.count) }
        var helper: EngineClient?
        func stop() { if let gone = helper { helper = nil; Task.detached(priority: .utility) { gone.stop() } } }
        defer { stop(); Task.detached(priority: .utility) { ScanReadings.shared.save() } }
        var changes: SidecarChanges = [:], written: Set<URL> = [], unread = 0, done = 0
        var left = items[...]
        while !left.isEmpty, !Task.isCancelled {
            if cropping, left.count > 4, let open = sourceItem, let index = left.prefix(4).firstIndex(of: open) { left.append(left.remove(at: index)) }
            let batch = Array(left.prefix(4))
            left = left.dropFirst(4)
            defer { done += batch.count }
            var found: [URL: (EditState) -> EditState] = [:]
            for (index, item) in batch.enumerated() where !Task.isCancelled && !resetSince(item) {
                backgroundWork = ("Reading the photographs", done + index, items.count)
                for last in [false, true] {
                    do {
                        if helper == nil { helper = try EngineClient(paths: paths, quality: .utility); helper?.label = "points" }
                        guard let helper else { break }
                        found[item] = try await reading(edits, of: item, scan: labEdits(for: item).state.isScan, generation: Double(done + index + 1), helper: helper)
                        break
                    } catch {
                        // Once more, by a fresh helper: this one may be gone.
                        stop()
                        if last { unread += 1; FileHandle.standardError.write(Data("apply \(item.lastPathComponent): \(error.localizedDescription)\n".utf8)) }
                    }
                }
            }
            guard !found.isEmpty else { continue }
            let readings = found
            changes.follow(await changeEditsInBatches(batch.filter { readings[$0] != nil }, title: nil) { item, base in
                guard let next = readings[item]?(base) else { return nil }
                written.insert(item)
                return next
            })
        }
        return (changes, written, unread)
    }
}

extension LabDeveloper {
    /// `item` as Apply would leave it: `change` made to its edits, and what `edits` measures on each picture. Nothing is
    /// written, and the image isn't kept.
    func preview(_ edits: BatchEdits, _ change: (EditState, Bool) -> EditState?, of item: URL, longSide: Int) async -> CGImage? {
        guard let engine = helper() else { return nil }
        defer { stopSoon() }
        let own = model.labEdits(for: item).state
        var state = change(own, EditorModel.isRaw(item)) ?? own
        if edits.reads(scan: state.isScan) {
            // A generation of its own, so the helper doesn't mistake its source for the one it develops.
            if let reading = try? await model.reading(edits, of: item, scan: state.isScan, generation: Double(UInt32.random(in: 1_000_000...UInt32.max)), helper: engine) { state = reading(state) }
        }
        if !state.isScan, edits.balance == .auto, let balance = await model.autoBalances([item], helper: engine)[item.photoFile] {
            state.setBalance(balance)
        }
        guard !Task.isCancelled else { return nil }
        return await model.labDevelop(item, edits: state, longSide: longSide, engine: engine)
    }
}
