// Qlick Lab — GPL-3.0-only. Part of EditorModel (Develop/EditorModel.swift holds its stored state).
import Accelerate
import AppKit
import CoreVideo
import CryptoKit
import ImageIO
import IOSurface
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

extension EditorModel {
    // MARK: Qlick Lab (macos/Sources/QlickLab/Lab)
    //
    // Everything Qlick Lab adds to the editor's model is in this section: the
    // lab's own state, and developing any photograph of the folder at a given
    // size in a helper of the lab's own (the loupe, Comparaison), with the
    // same engine and the same settings as its thumbnail and its export.


    var labEnginePaths: EnginePaths? { engine?.paths }

    /// The edits `item` develops with, as opening it would show it, and
    /// whether its brightness match is already solved in them.
    func labEdits(for item: URL) -> (state: EditState, matchSolved: Bool) {
        if item == sourceItem { return (renderState, !brightnessMatchPending) }
        let photo = item.photoFile
        if let lookup = sidecarLookup, let sidecar = try? lookup.store.read(photo: photo),
           let variant = item.variantID.map({ id in sidecar.variants.first { $0.id == id } }) ?? sidecar.variants.first,
           let stored = variant.edits, let table = try? SidecarDefaults.load(version: sidecar.defaultsVersion, data: lookup.data),
           let saved = try? PhotoSidecar.decodeEdits(stored, table: table) {
            return (restoredState(saved.state, legacy: false, matchSolved: saved.matchSolved), saved.matchSolved)
        }
        return (plainState, false)
    }

    /// Develops `item` at `longSide` pixels in `engine`: with its own edits,
    /// or with `film` chosen as a click on it would, or under `preset` (a
    /// recipe's text). Cropped, turned and straightened as its thumbnail is;
    /// without its border, which Comparaison doesn't judge. Nil if it fails.
    /// `space`, the output colour space, the preview's unless given (Print's gamut check asks ProPhoto RGB).
    /// `edits` in place of its own: what they'd make of it.
    func labDevelop(_ item: URL, edits: EditState? = nil, film: String? = nil, paper: String? = nil, preset: String? = nil, longSide: Int, engine: EngineClient,
                    whole: Bool = false, space chosenSpace: String? = nil, sized: ((CGSize) -> Void)? = nil) async -> CGImage? {
        guard !closing, hasCatalog else { return nil }
        let photo = item.photoFile
        var (state, matchSolved) = edits.map { ($0, false) } ?? labEdits(for: item)
        if let film { state = PreviewRules.choosing(film, paper: false, keepPaper: previews.keepPaper, in: state, stocks: stocks) }
        if let paper { state = PreviewRules.choosing(paper, paper: true, keepPaper: true, in: state, stocks: stocks) }
        let raw = Self.rawExtensions.contains(photo.pathExtension.lowercased())
        // A recipe on a photograph whose exposure is still to be matched to the camera's is made its
        // edits first, as applying it does, so the match is solved for the recipe: what is seen here (the import's
        // loupe) is what the photograph develops to once the recipe is written into its edits. The engine can't
        // decode alone under a preset.
        // A recipe applied with its Develop part is made the edits too: the engine applies only spektrafilm's settings.
        var preset = preset
        let develop = preset.flatMap(recipeDevelop)
        if let text = preset, (state.brightnessMatch != nil && !matchSolved) || develop != nil,
           let (_, applied) = try? await engine.request(["command": EngineCommand.presetImport.json, "text": .string(text), "params": state.params]),
           films.contains(where: { $0.id == applied["film"].string }), papers.contains(where: { $0.id == applied["paper"].string }) {
            let photo = state
            state.film = applied["film"].string; state.paper = applied["paper"].string; state.params = applied["params"]
            if let develop {
                state = develop.applied(to: state, photo: photo)
                if develop.groups.contains(.brightness) { matchSolved = false }
            }
            preset = nil
        }
        let generation: Int
        if let known = labGenerations[photo.path] { generation = known } else {
            labGeneration += 1; generation = labGeneration; labGenerations[photo.path] = generation
        }
        let space = chosenSpace ?? previewSpace, id = UUID().uuidString
        let buffer = engine.directory.appendingPathComponent("lab-\(id).rgba")
        defer { try? FileManager.default.removeItem(at: buffer) }
        func command(_ state: EditState) -> [String: JSONValue] {
            var params = state.params
            params["io.output_color_space"] = .string(space)
            var command: [String: JSONValue] = [
                "command": EngineCommand.thumbnail.json, "input": .string(photo.path), "source_generation": .number(Double(generation)),
                "film": .string(state.film), "paper": .string(state.paper), "params": params,
                "long_side": .number(Double(min(max(longSide, 16), 4096))), "preview_path": .string(buffer.path),
                // A small picture reads only as much of a RAW as it needs; one to judge at 100 % reads it whole.
                // Up to a proxy's size, the proxy or a reduced read; larger reads the RAW whole.
                "reduced_decode": .bool(longSide <= 2560),
            ]
            if !whole, let crop = Self.cropJSON(state.crop) { command["crop"] = crop }
            if let preset { command["preset"] = .string(preset) }
            return command
        }
        do {
            let matchable = raw || state.params["io.input_interpretation.mode"].string == "auto"
            if state.brightnessMatch != nil, !matchSolved, matchable {
                var decode = command(state)
                decode["decode_only"] = .bool(true)
                if raw { decode["preview_colour_space"] = .bool(true) }
                let (_, decoded) = try await engine.request(decode)
                let size = ThumbnailReply(decoded).sourceSize
                let reference = engine.directory.appendingPathComponent("lab-brightness-\(id).png")
                defer { try? FileManager.default.removeItem(at: reference) }
                if let solved = try? await Self.solveBrightnessMatch(engine: engine, source: photo, generation: generation, size: size, raw: raw,
                                                                    request: matchSolveState(state), reference: reference,
                                                                    declared: raw ? ThumbnailReply(decoded).previewColourSpace : nil),
                   let matched = Self.matching(state, ev: solved.exposure, limited: solved.limited, inputs: matchInputs(state)) {
                    state = matched
                }
            }
            let (_, result) = try await engine.request(command(state))
            let reply = ThumbnailReply(result)
            let (width, height) = (Int(reply.width), Int(reply.height))
            let display = reply.displayColorSpace
            let size = reply.sourceSize
            let developed = try await Task.detached(priority: .userInitiated) {
                try Self.thumbnailImage(Data(contentsOf: buffer), width: width, height: height, displaySpace: display)
            }.value
            guard !closing else { return nil }
            sized?(size)
            // The whole frame, uncropped and unturned, as the open photograph's develop is kept.
            if whole { return developed }
            return ThumbnailComposer.compose(developed, size: size, crop: state.crop, cut: true, rotation: Int(state.params["io.rotate_cw"].double),
                                             border: nil, texture: nil, strip: nil, longSide: CGFloat(max(width, height)),
                                             space: developed.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!) ?? developed
        } catch {
            FileHandle.standardError.write(Data("lab develop \(photo.lastPathComponent): \(error.localizedDescription)\n".utf8))
            return nil
        }
    }

    /// A recipe's text, for developing a photograph under it.
    func labPresetText(_ preset: PresetFile) -> String? { presetTexts[preset] }

    /// What applying `preset` does to a photograph's edits: its film, its paper and its settings, the photograph's own
    /// kept where a recipe never carries them (the catalog's `preset_kept`, its exposure too: a recipe never turns the
    /// meter on), and its Develop part, with the box ticked.
    func recipeChange(_ preset: PresetFile, with engine: EngineClient) async throws -> (EditState) -> EditState {
        let text = try Self.presetText(try await presetLibrary.read(preset))
        let (_, result) = try await engine.request(["command": EngineCommand.presetImport.json, "text": .string(text), "params": plainState.params])
        let (film, paper) = (result["film"].string, result["paper"].string)
        guard films.contains(where: { $0.id == film }), papers.contains(where: { $0.id == paper }) else {
            throw EngineError(message: "This version of Qlick Lab doesn’t have the recipe’s film or paper.")
        }
        let kept = catalog["preset_kept"].array.map(\.string), params = result["params"], develop = recipeDevelop(text)
        return { base in
            var next = base
            next.film = film; next.paper = paper; next.params = params
            for path in kept { next.params[path] = base.params[path] }
            return develop?.applied(to: next, photo: base) ?? next
        }
    }

    /// Applies a recipe to several photographs as one undo step, as Paste
    /// Edits changes several: the open one in place, the others in their
    /// sidecars. Each keeps what a recipe never carries (the catalog's
    /// `preset_kept`: its white balance, crop, lens correction…).
    /// With `adapting`, each photograph also gets its own Auto white balance (RAW files) and Auto Exposure
    /// (`LabExposure.auto`): the recipe's look on photographs taken in any light.
    func labApply(_ preset: PresetFile, to items: [URL], adapting: Bool = false) {
        guard canChangePresets, canChangeOthers, !items.isEmpty, let engine else { return }
        inTurn(items, once: !adapting) { [weak self] in
            guard let self else { return }
            defer { self.backgroundWork = nil }
            do {
                let recipe = try await self.recipeChange(preset, with: engine)
                guard !Task.isCancelled else { return }
                // Those on screen first: the change shows where you look.
                let onScreen = self.thumbnailsOnScreen
                let ordered = items.filter { onScreen.contains($0) } + items.filter { !onScreen.contains($0) }
                let action = adapting ? "Apply Recipe “\(preset.name)” with Auto Balance" : "Apply Recipe “\(preset.name)”"
                // The recipe, on every photograph at once. Only those it reached name it: the film card never shows a
                // recipe on a photograph left as it was (one that couldn't be written, or a stop half way).
                var applied: [URL] = [], scans = 0
                var changes = await self.changeEditsInBatches(ordered, title: "Applying “\(preset.name)”") { item, base in
                    if base.isScan { scans += 1; return nil }
                    applied.append(item)
                    var next = recipe(base)
                    if adapting { LabExposure.auto.apply(to: &next) }
                    return next
                }
                for item in applied { changes.note(item.photoFile, self.notePresetApplied(preset.url, to: item)) }
                let undo = self.registerSidecarUndo(changes, action: action, growing: adapting)
                self.libraryNote = LibraryNote(text: "Applied “\(preset.name)”" + (adapting ? ", balancing photograph by photograph" : ""), detail: Self.scansLeft(scans),
                                               count: applied.count, serial: (self.libraryNote?.serial ?? 0) + 1)
                // Then each RAW's own white balance, a few at a time, those on screen first. Each change shows as
                // it's made; undo takes back the recipe and the balances together.
                if adapting { await self.balanceInBatches(ordered, joining: undo) }
                // Their large previews after, each replacing the one before.
                guard !Task.isCancelled else { return }
                self.backgroundWork = nil
                // Only while previews are built ahead (Settings › Upkeep).
                let stale = self.lab.previewBuilder.automatic ? items.filter(self.lab.previewBuilder.needs) : []
                if !stale.isEmpty { self.lab.previewBuilder.build(stale) }
            } catch {
                self.report(error)
            }
        }
    }

    /// A film stock on several photographs (a Roll's look), as one undo step, those on screen first. Each
    /// keeps its paper and every other setting; only the film changes.
    func labApplyFilm(_ film: String, to items: [URL]) {
        guard canChangeOthers, !items.isEmpty, films.contains(where: { $0.id == film }) else { return }
        let name = films.first { $0.id == film }?.name ?? film
        inTurn(items, once: true) { [weak self] in
            guard let self else { return }
            defer { self.backgroundWork = nil }
            // As choosing it from the menu: a slide is scanned, and a film brings its own paper.
            let keepPaper = self.previews.keepPaper, stocks = self.stocks
            // Those it reached: one that couldn't be written, or left by a stop, isn't counted.
            var loaded = 0, scans = 0
            let changes = await self.changeEditsInBatches(items, title: "Loading “\(name)”") { _, base in
                if base.isScan { scans += 1; return nil }
                loaded += 1
                return PreviewRules.choosing(film, paper: false, keepPaper: keepPaper, in: base, stocks: stocks)
            }
            self.registerSidecarUndo(changes, action: "Load “\(name)”")
            self.libraryNote = LibraryNote(text: "Loaded “\(name)”", detail: Self.scansLeft(scans), count: loaded, serial: (self.libraryNote?.serial ?? 0) + 1)
        }
    }

    /// A Roll's look (`Roll.look`) on photographs: its film, or its recipe.
    func labApplyLook(_ look: String, to items: [URL]) {
        if look.hasPrefix("film:") { labApplyFilm(String(look.dropFirst(5)), to: items) }
        else if look.hasPrefix("recipe:"), let preset = presets.first(where: { $0.name == String(look.dropFirst(7)) }) { labApply(preset, to: items) }
    }

    /// A Grain, Halation or Lab Scan preset (`SectionPreset`) on the photographs given: only that section's settings
    /// change. The open photograph alone is an ordinary edit; several change together, as a recipe does, in one undo
    /// step, those on screen first.
    func labApplySection(_ preset: SectionPreset, _ section: PresetSection, to items: [URL]) {
        let settings = preset.settings(section)
        guard canChangeEdits, !items.isEmpty, !settings.isEmpty else { return }
        if items == [sourceItem] {
            guard state.scan == section.scan else { return }
            setParams(settings)
            return
        }
        inTurn(items, once: true) { [weak self] in
            guard let self else { return }
            defer { self.backgroundWork = nil }
            let onScreen = self.thumbnailsOnScreen
            let ordered = items.filter { onScreen.contains($0) } + items.filter { !onScreen.contains($0) }
            var applied = 0, left = 0
            let changes = await self.changeEditsInBatches(ordered, title: "Applying “\(preset.name)”") { _, base in
                if base.scan != section.scan { left += 1; return nil }
                applied += 1
                var next = base
                for (path, value) in settings { next.params[path] = value }
                return next
            }
            self.registerSidecarUndo(changes, action: "Apply \(section.title) “\(preset.name)”")
            self.libraryNote = LibraryNote(text: "Applied “\(preset.name)”", detail: section.scan == .off ? Self.scansLeft(left) : Self.photographsLeft(left), count: applied,
                                           serial: (self.libraryNote?.serial ?? 0) + 1)
            guard !Task.isCancelled else { return }
            self.backgroundWork = nil
            let stale = self.lab.previewBuilder.automatic ? items.filter(self.lab.previewBuilder.needs) : []
            if !stale.isEmpty { self.lab.previewBuilder.build(stale) }
        }
    }

    /// What a scan's preset says of the photographs that aren't scans of its kind.
    static func photographsLeft(_ count: Int) -> String? {
        count == 0 ? nil : count == 1 ? "1 photograph left as it is" : "\(count) photographs left as they are"
    }

    /// What a batch says of the lab's scans it met and left: a film and its recipes have nothing to do on them.
    static func scansLeft(_ count: Int) -> String? {
        count == 0 ? nil : count == 1 ? "1 lab scan left as it is" : "\(count) lab scans left as they are"
    }

    /// Changes several photographs once everything asked for before is done. One asked for never ends another half way,
    /// nor changes the same photographs at the same time; Stop alone does, for all of them.
    /// `items`: those it changes, each `once` or until it's over (`applyToOpened`).
    func inTurn(_ items: [URL] = [], once: Bool = false, _ work: @escaping @MainActor () async -> Void) {
        let previous = applyTask
        applyCount += 1
        let turn = applyCount
        if !items.isEmpty { turnItems[turn] = (Set(items), once) }
        applyTask = Task {
            await withTaskCancellationHandler { await previous?.value } onCancel: { previous?.cancel() }
            if !Task.isCancelled { applyTurn = turn; await work(); applyTurn = nil }
            turnItems[turn] = nil
            applyRuns.removeAll { $0.turn == turn }
            guard turn == applyCount else { return }
            applyTask = nil
            resets = [:]
            handEdits = [:]
            endApplyHold()
            backgroundWork = nil
        }
    }

    /// `item` was reset after the change under way was asked for: it's not for it any more.
    func resetSince(_ item: URL, turn: Int? = nil) -> Bool { (turn ?? applyTurn).map { (resets[item] ?? 0) >= $0 } ?? false }

    /// Says at once that `count` photographs are to be changed, before the first one is: on a share it takes a while.
    func showWork(_ title: String, _ count: Int) {
        if backgroundWork == nil, count > 1 { backgroundWork = (title, 0, count) }
    }

    /// Learns the marks and edits of those of `items` the library hasn't read yet (a large Box just opened, a share):
    /// until then a lab's scan can't be told from another photograph.
    func learn(_ items: [URL]) async {
        let unread = Array(Set(items.filter { $0 != sourceItem && !library.knows($0) }.map(\.photoFile)))
        guard !unread.isEmpty, let store = library.store else { return }
        library.learn(await PhotoLibrary.read(unread, store: store))
    }

    /// Stops the recipe being applied (and its balancing): what's done stays, and can be undone.
    func stopApplying() {
        applyTask?.cancel()
        for run in applyRuns { for task in run.ahead.values { task.cancel() } }
        endApplyHold()
        lab.proxyMaker.stopBalancing()
    }

    /// Each RAW's own Auto white balance, a few at a time, written as it's found. Stops between batches.
    /// Returns what was changed in the sidecars, for an undo of its own, or joins it to `undo` as it goes.
    /// With `onlyPending` (Auto White Balance), only the photographs still waiting for theirs (`autoBalancePending`):
    /// one opened meanwhile has had its own, once.
    @discardableResult func balanceInBatches(_ items: [URL], onlyPending: Bool = false, joining undo: SidecarUndo? = nil) async -> SidecarChanges {
        let raws = items.filter { Self.rawExtensions.contains($0.photoFile.pathExtension.lowercased()) }
        var done = 0, changes: SidecarChanges = [:]
        for start in stride(from: 0, to: raws.count, by: 8) {
            guard !Task.isCancelled, undo?.undone != true else { break }
            let offset = done, total = raws.count
            var batch = Array(raws[start..<min(start + 8, raws.count)])
            done += batch.count
            if onlyPending { batch = batch.filter { autoBalancePending.contains($0.photoFile) } }
            guard !batch.isEmpty else { continue }
            let balances = await autoBalances(batch) { [weak self] index in self?.backgroundWork = ("Balancing", offset + index, total) }
            guard !Task.isCancelled, undo?.undone != true else { break }
            let written = await writeBalances(balances, to: batch, onlyPending: onlyPending)
            changes.follow(written)
            undo?.changes.follow(written)
        }
        return changes
    }

    @discardableResult func writeBalances(_ balances: [URL: (temperature: Double, tint: Double)], to items: [URL],
                                          onlyPending: Bool = false, turn: Int? = nil) async -> SidecarChanges {
        var items = items.filter { balances[$0.photoFile] != nil }
        // Written once: not over one balanced in Develop while this one was found.
        if onlyPending {
            items = items.filter { autoBalancePending.contains($0.photoFile) }
            autoBalancePending.subtract(items.map(\.photoFile))
        }
        guard !items.isEmpty else { return [:] }
        return await changeEditsInBatches(items, title: nil, turn: turn) { item, base in
            guard let found = balances[item.photoFile] else { return nil }
            var next = base
            next.setBalance(found)
            return next
        }
    }

    /// The open photograph, still waiting for its Auto White Balance in a batch, gets its own as soon as
    /// it's developed, as an edit of its own; the batch then leaves it.
    func applyPendingAutoBalance() {
        guard let open = sourceItem, isRaw else { return }
        let photo = open.photoFile
        guard autoBalancePending.contains(photo), autoBalanceOpening.insert(photo).inserted else { return }
        Task { [weak self] in
            guard let self else { return }
            let found = await self.autoBalances([open])[photo]
            self.autoBalanceOpening.remove(photo)
            guard let found, self.autoBalancePending.remove(photo) != nil else { return }
            if self.sourceItem?.photoFile == photo {
                var next = self.state
                next.setBalance(found)
                self.notByHand { self.apply(next, action: "Auto White Balance") }
            } else {
                // Left before it was found: written to its edits as the batch would.
                self.autoBalancePending.insert(photo)
                await self.writeBalances([photo: found], to: [open], onlyPending: true)
            }
        }
    }

    /// Auto White Balance, Apply Auto Exposure and Exposure as Shot on the photographs given, as the
    /// contact sheet's, the grid's and Develop's menus ask: each RAW's own Auto white balance, and each photograph's
    /// exposure (`LabExposure`), as "Apply Recipe with Auto WB & Exposure" does without the recipe. Nothing else
    /// changes. The open photograph alone is an ordinary edit; several change as one undo step, those on screen
    /// first, after whatever is being applied already.
    func labAuto(whiteBalance: Bool, exposure: LabExposure?, to items: [URL]) {
        guard canChangeEdits, !items.isEmpty, whiteBalance || exposure != nil else { return }
        let action = whiteBalance && exposure == .auto ? "Auto White Balance & Exposure"
            : whiteBalance ? "Auto White Balance" : exposure?.action ?? "Apply Auto Exposure"
        let raws = items.filter { Self.rawExtensions.contains($0.photoFile.pathExtension.lowercased()) }
        if exposure == nil, raws.isEmpty {
            libraryNote = LibraryNote(text: "Auto white balance is for RAW files", detail: "A JPEG or a TIFF keeps the white balance it was made with.",
                                      count: items.count, serial: (libraryNote?.serial ?? 0) + 1)
            return
        }
        func adjusted(_ base: EditState, balance: (temperature: Double, tint: Double)?) -> EditState {
            var next = base
            exposure?.apply(to: &next)
            if let balance { next.setBalance(balance) }
            return next
        }
        // The open photograph alone: an edit of its own, in its history.
        if let open = sourceItem, items == [open] {
            Task { [weak self] in
                guard let self else { return }
                // Not `cond ? await … : nil`: that form frees the task's memory out of order (a crash in debug builds).
                var balance: (temperature: Double, tint: Double)?
                if whiteBalance, !raws.isEmpty { balance = await self.autoBalances([open])[open.photoFile] }
                guard self.sourceItem == open else { return }
                if whiteBalance, !raws.isEmpty, balance == nil { self.error = "Auto white balance found nothing to go by in this photograph." }
                let next = adjusted(self.state, balance: balance)
                if next != self.state { self.apply(next, action: action) }
                self.status = action
            }
            return
        }
        guard canChangeOthers else { return }
        // Each RAW waits for its own balance from now on: the batch's, or Develop's if it's opened first.
        if whiteBalance { autoBalancePending.formUnion(raws.map(\.photoFile)) }
        inTurn(items, once: !whiteBalance) { [weak self] in
            guard let self else { return }
            defer { self.backgroundWork = nil }
            let onScreen = self.thumbnailsOnScreen
            let ordered = items.filter { onScreen.contains($0) } + items.filter { !onScreen.contains($0) }
            var changes: SidecarChanges = [:], exposed: Set<URL> = []
            if let exposure {
                changes = await self.changeEditsInBatches(ordered, title: exposure.batchTitle) { item, base in
                    if base.isScan { return nil }
                    exposed.insert(item)
                    return adjusted(base, balance: nil)
                }
            }
            // Then each RAW's own white balance, a few at a time; undo takes back both together.
            if whiteBalance {
                changes.follow(await self.balanceInBatches(ordered, onlyPending: true))
                // Stopped, or none found: none is waiting any more.
                self.autoBalancePending.subtract(raws.map(\.photoFile))
            }
            self.registerSidecarUndo(changes, action: action)
            let skipped = whiteBalance ? items.count - raws.count : 0
            self.libraryNote = LibraryNote(text: action, detail: skipped > 0 ? "\(skipped) not RAW: white balance kept" : nil,
                                           count: items.filter { exposed.contains($0) || changes.keys.contains($0.photoFile) }.count,
                                           serial: (self.libraryNote?.serial ?? 0) + 1)
            guard !Task.isCancelled else { return }
            self.backgroundWork = nil
            let stale = self.lab.previewBuilder.automatic ? items.filter(self.lab.previewBuilder.needs) : []
            if !stale.isEmpty { self.lab.previewBuilder.build(stale) }
        }
    }

    /// An import's photographs, given their recipe at once, get their own Auto white balance afterwards,
    /// in the background: from each one's proxy as soon as it's made (no RAW read again), or, without proxies made
    /// ahead, a few at a time. Stop ends it.
    func labBalanceImported(_ photos: [URL]) {
        let raws = photos.filter { Self.rawExtensions.contains($0.photoFile.pathExtension.lowercased()) }
        guard !raws.isEmpty else { return }
        if PreviewStorage.buildsProxiesAhead {
            lab.proxyMaker.balanceAfter(raws)
            return
        }
        let onScreen = thumbnailsOnScreen
        let ordered = raws.filter { onScreen.contains($0) } + raws.filter { !onScreen.contains($0) }
        balanceInTurn(ordered[...])
    }

    /// A few of `photos` balanced, then the rest after whatever was asked for meanwhile: a long import never keeps
    /// what's applied by hand waiting.
    private func balanceInTurn(_ photos: ArraySlice<URL>) {
        guard !photos.isEmpty else { return }
        inTurn { [weak self] in
            guard let self else { return }
            defer { self.backgroundWork = nil }
            await self.balanceInBatches(Array(photos.prefix(24)))
            if !Task.isCancelled { self.balanceInTurn(photos.dropFirst(24)) }
        }
    }

    /// An import's photographs on a share still waiting for their own Auto white balance (`PendingBalance`) get it
    /// now, before they're exported: never exported with the recipe's alone. Read from the RAW, which the export
    /// reads anyway.
    func balanceBeforeExport(_ targets: [URL]) async {
        let waiting = PendingBalance.among(targets)
        guard !waiting.isEmpty else { return }
        let photos = Set(waiting)
        let items = targets.filter { photos.contains($0.photoFile) }
        status = waiting.count == 1 ? "Balancing before the export…" : "Balancing \(waiting.count) photographs before the export…"
        let balances = await autoBalances(waiting)
        await writeBalances(balances, to: items)
        PendingBalance.remove(waiting)
        lab.proxyMaker.balanced(waiting)
        status = ""
    }

    /// One photograph's Auto white balance, through a helper already running (its proxy answers at once),
    /// written to its edits.
    func labBalance(_ photo: URL, with helper: EngineClient) async {
        let balances = await autoBalances([photo], helper: helper)
        // Open in front of you: an edit of its own, which undo takes back, rather than a sidecar changed under it.
        if let open = sourceItem, open.photoFile == photo.photoFile, let found = balances[photo.photoFile] {
            var next = state
            next.setBalance(found)
            apply(next, action: "Auto White Balance")
            return
        }
        await writeBalances(balances, to: [photo])
    }

    /// `changeEdits` for many photographs without holding up the lab. Their sidecars are read off the
    /// main thread a batch at a time, changed here, queued and written, and the contact sheet learns each batch's
    /// looks at once. A photograph `change` answers nil for is left alone, its sidecar with it. Returns what was changed
    /// in the sidecars, for one undo; registers none itself. Stops between batches
    /// when cancelled. The open photograph changes as `changeEdits` changes it, and so does one opened while the
    /// batches run: its sidecar isn't changed under it, where the lab would show and keep the edits it opened with.
    /// While it's being cropped, it comes last, once that's done. One whose sidecar can't be read or written is told of
    /// (`sidecarFailed`), never passed over in silence.
    /// A lab's scan stays one whatever `transform` does, unless what's changed is just that (`declaring`): one that's
    /// that already is then left alone, and one that's none again, with nothing else of its own, has no edits.
    func changeEditsInBatches(_ items: [URL], title: String?, declaring: Bool = false, turn asked: Int? = nil,
                              each change: @escaping (URL, EditState) -> EditState?) async -> SidecarChanges {
        let transform = { [weak self] (item: URL, base: EditState) -> EditState? in
            if declaring { return change(item, base) }
            guard let self, !self.resetSince(item, turn: asked), let next = change(item, base)?.keepingScan(of: base) else { return nil }
            guard let turn = asked ?? self.applyTurn, let hand = self.handEdits[item] else { return next }
            return hand.kept(from: base, in: next, since: turn)
        }
        guard hasCatalog, !closing, sidecarsEnabled, let sidecars, sidecars.writes, let lookup = sidecarLookup else {
            if let open = sourceItem, items.contains(open), let next = transform(open, state) { apply(next, action: title ?? "Change Edits", declaring: declaring) }
            return [:]
        }
        flushSidecar()
        var changes: SidecarChanges = [:]
        var current: [URL: JSONValue?] = [:]
        // The open photograph's change, when its edits are the lab's to write: false otherwise, and its sidecar is
        // changed as the others' are.
        func changeOpen(_ open: URL) -> Bool {
            guard sourceItem == open, let context = photoSidecar, context.photo == open.photoFile, context.blocked == nil, !context.awaitingCatalog,
                  PhotoLibrary.canWrite(beside: open.photoFile) else { return false }
            let photo = open.photoFile
            guard let next = transform(open, state), !declaring || next.scan != state.scan else { return true }
            // Its last edits are in its sidecar first: they're none of this change.
            flushSidecar()
            let was = try? sidecars.readPending(photo: photo)
            notByHand { replaceState(next) }
            flushSidecar()
            let after = try? sidecars.readPending(photo: photo)
            changes.note(photo, before: was, after: after)
            current[photo] = .some(after)
            // Its own history is of edits that are gone.
            undoManager?.removeAllActions(withTarget: self)
            library.reload(photo)
            return true
        }
        // One of the others, from its sidecar as read: what the library shows of it from now on, or nil if it's left as it is.
        func changeOther(_ item: URL, _ read: JSONValue?) -> [LibraryItemRead]? {
            let photo = item.photoFile
            // A photograph's duplicates in the same batch build on each other.
            let raw = current[photo] ?? read
            do {
                let sidecar = try raw.map(PhotoSidecar.init(raw:))
                let variant = item.variantID.map { id in sidecar?.variants.first { $0.id == id } } ?? sidecar?.variants.first
                if item.variantID != nil, variant == nil { return nil }
                let version = sidecar?.defaultsVersion ?? SidecarDefaults.latest
                let table = try SidecarDefaults.load(version: version, data: lookup.data)
                let saved = try variant?.edits.map { try PhotoSidecar.decodeEdits($0, table: table) }
                let base = saved.map { restoredState($0.state, legacy: false, matchSolved: $0.matchSolved) } ?? plainState
                guard let next = transform(item, base), !declaring || next.scan != base.scan else { return nil }
                let bare = declaring && !next.isScan && Self.userEdits(next.unmatched) == Self.userEdits(plainState.unmatched)
                let edits = bare ? nil : PhotoSidecar.encodeEdits(next, matchSolved: matchSolved(next), table: table)
                // As it is already: nothing to write, which on a share would hold up what is.
                if let edits, edits == variant?.edits { return nil }
                let patch = SidecarPatch(variant: variant?.id ?? SidecarRestore.newVariantID(), primary: item.variantID == nil,
                                         edits: .some(edits), known: known(table), defaultsVersion: version, app: Self.appVersion)
                sidecars.enqueue(patch, for: photo)
                let written = try patch.applied(to: raw)
                changes.note(photo, before: raw, after: written)
                current[photo] = .some(written)
                return try written.map { try PhotoSidecar(raw: $0).items(of: photo) } ?? [LibraryItemRead(item: photo)]
            } catch {
                sidecarFailed(photo, error.localizedDescription)
                return nil
            }
        }
        let cropped = cropping ? sourceItem.flatMap { items.contains($0) ? $0 : nil } : nil
        let open = cropped == nil ? sourceItem.flatMap { items.contains($0) && changeOpen($0) ? $0 : nil } : nil
        let others = items.filter { $0 != open && $0 != cropped } + (cropped.map { [$0] } ?? [])
        // `applyToOpened` waits for its own.
        func done(_ items: [URL]) { if asked == nil, let turn = applyTurn, turnItems[turn]?.once == true { turnItems[turn]?.items.subtract(items) } }
        if let open { done([open]) }
        var left = others[...]
        while !left.isEmpty {
            if Task.isCancelled { break }
            if let title { backgroundWork = (title, others.count - left.count, others.count) }
            // Opened meanwhile: before the others.
            if !cropping, let opened = sourceItem, let index = left.firstIndex(of: opened) { left.insert(left.remove(at: index), at: left.startIndex) }
            let batch = Array(left.first == sourceItem && !cropping ? left.prefix(1) : left.prefix(64))
            left = left.dropFirst(batch.count)
            let read = await Task.detached(priority: .userInitiated) {
                var delays = SidecarStore.retryDelays[...]
                return batch.map { item -> (item: URL, stamp: Int, raw: Result<JSONValue?, Error>) in
                    // No sidecar yet is nil here, and fine.
                    let stamp = sidecars.stamp(of: item.photoFile)
                    return (item, stamp, Result { try PhotoLibrary.readToChange(item.photoFile, store: sidecars, delays: &delays) })
                }
            }.value
            var reads: [URL: [LibraryItemRead]] = [:]
            for (item, stamp, raw) in read {
                while cropping, item == sourceItem, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(150)) }
                // Opened in Develop since its sidecar was read.
                if item == sourceItem, changeOpen(item) { continue }
                do {
                    // Changed since it was read (opened and edited meanwhile): read again, or that would be lost.
                    let now = current[item.photoFile] == nil && sidecars.stamp(of: item.photoFile) != stamp
                        ? try sidecars.readPending(photo: item.photoFile) : try raw.get()
                    if let items = changeOther(item, now) { reads[item.photoFile] = items }
                } catch {
                    sidecarFailed(item.photoFile, error.localizedDescription)
                }
            }
            library.update(reads)
            writeSidecars()
            done(batch)
            await Task.yield()
        }
        return changes
    }

    /// Each RAW photograph's Auto white balance, as the engine finds it (its preview's proxy answers at
    /// once; otherwise it reads the photograph), in a helper of its own. Photographs it can't balance are left out.
    func autoBalances(_ items: [URL], helper given: EngineClient? = nil, progress: ((Int) -> Void)? = nil) async -> [URL: (temperature: Double, tint: Double)] {
        let photos = Array(Set(items.map(\.photoFile))).filter { Self.rawExtensions.contains($0.pathExtension.lowercased()) }
        guard !photos.isEmpty, let paths = labEnginePaths, let helper = given ?? (try? EngineClient(paths: paths, quality: .utility)) else { return [:] }
        if given == nil {
            helper.label = "balance"
        }
        defer { if given == nil { Task.detached(priority: .utility) { helper.stop() } } }
        // A helper shared with other work takes a generation of its own, so it doesn't mistake its source for this one.
        let generationBase = given == nil ? 0 : Double(UInt32.random(in: 1_000_000...UInt32.max))
        var found: [URL: (temperature: Double, tint: Double)] = [:]
        for (index, photo) in photos.enumerated() {
            // Stopped, or replaced by another recipe.
            if Task.isCancelled { break }
            progress?(index)
            if let known = lab.asShot.autos[photo] { found[photo] = known; continue }
            if given == nil { status = "Balancing \(index + 1) of \(photos.count)…" }
            let state = labEdits(for: photo).state
            let command: [String: JSONValue] = ["command": EngineCommand.prepareBalance.json, "input": .string(photo.path),
                                                "source_generation": .number(generationBase + Double(index + 1)), "params": state.params,
                                                "read_long_side": .number(1024)]
            // The helper reads in the background and answers at once; asked again, it says once it's done. Without a
            // proxy it first needs the photograph read As Shot (its metering frame), which a fresh helper hasn't: read
            // once, small, then asked again. Up to a minute for a large RAW on a slow disk.
            var readAsShot = false
            for _ in 0..<240 {
                guard let (_, result) = try? await helper.request(command) else {
                    guard !readAsShot else { break }
                    readAsShot = true
                    if Self.logsRenders { FileHandle.standardError.write(Data("auto balance \(photo.lastPathComponent): no proxy, reading it As Shot\n".utf8)) }
                    guard await decodeAsShot(photo, state: state, generation: generationBase + Double(index + 1), helper: helper) else { break }
                    continue
                }
                if result["ready"].bool {
                    let auto = result["auto"].array.map(\.double), asShot = result["as_shot"].array.map(\.double)
                    if auto.count == 2 { found[photo] = (auto[0], auto[1]) }
                    if Self.logsRenders { FileHandle.standardError.write(Data("auto balance \(photo.lastPathComponent): engine \(auto)\n".utf8)) }
                    if asShot.count == 2 { lab.asShot.set(photo, (asShot[0], asShot[1]), auto: auto.count == 2 ? (auto[0], auto[1]) : nil) }
                    break
                }
                try? await Task.sleep(for: .milliseconds(250))
            }
            // The camera's own Auto as the lab reads it, when the engine found none.
            if found[photo] == nil {
                let fallback = await Task.detached(priority: .utility) { () -> (temperature: Double, tint: Double)? in
                    guard let asShot = WhiteBalanceMath.asShot(of: photo) else { return nil }
                    return WhiteBalanceMath.auto(of: photo, asShot: asShot)
                }.value
                if let fallback { found[photo] = fallback }
                if Self.logsRenders { FileHandle.standardError.write(Data("auto balance \(photo.lastPathComponent): fallback \(String(describing: fallback))\n".utf8)) }
            }
        }
        return found
    }

    /// `photo` read As Shot in `helper`, small, as the source `prepare_balance` meters against. False if
    /// it couldn't be read.
    private func decodeAsShot(_ photo: URL, state: EditState, generation: Double, helper: EngineClient) async -> Bool {
        var params = state.params
        params["io.raw_white_balance.mode"] = .string("as_shot")
        let buffer = helper.directory.appendingPathComponent("balance-\(UUID().uuidString).rgba")
        defer { try? FileManager.default.removeItem(at: buffer) }
        let command: [String: JSONValue] = [
            "command": EngineCommand.thumbnail.json, "input": .string(photo.path), "source_generation": .number(generation),
            "film": .string(state.film), "paper": .string(state.paper), "params": params, "long_side": .number(1024),
            "preview_path": .string(buffer.path), "reduced_decode": .bool(true), "decode_only": .bool(true),
        ]
        do {
            _ = try await helper.request(command)
            return true
        } catch {
            FileHandle.standardError.write(Data("auto balance \(photo.lastPathComponent): \(error.localizedDescription)\n".utf8))
            return false
        }
    }

    /// A copy of a recipe under a new name: a version to change without losing the first.
    func labDuplicate(_ preset: PresetFile) {
        Task {
            do {
                let data = try await presetLibrary.read(preset)
                let taken = Set(presets.map { PresetName.key($0.name) })
                // A copy is a recipe of its own: a new id.
                _ = try await presetLibrary.add(QRecipe.withoutID(data), name: PresetName.unique(preset.name, taken: taken))
                await refreshPresets()
            } catch { report(error) }
        }
    }
}

/// What the exposure commands do to a photograph. A new photograph develops as shot
/// (`EditorModel.developAsShot`); the meter runs only from these commands.
enum LabExposure: Sendable, Equatable {
    /// Apply Auto Exposure: the `scene` meter, Exposure at 0, without the match.
    case auto
    /// Exposure as Shot: the camera's own exposure, the meter and the match off, Exposure at 0.
    case asShot
    /// Match camera brightness, as its tick in Develop: solved on each photograph, Exposure at 0 above it.
    case matched

    var action: String {
        switch self {
        case .auto: "Apply Auto Exposure"
        case .asShot: "Exposure as Shot"
        case .matched: "Match Camera Brightness"
        }
    }
    var batchTitle: String {
        switch self {
        case .auto: "Applying auto exposure"
        case .asShot: "Back to the exposure as shot"
        case .matched: "Matching the camera’s brightness"
        }
    }
    static let autoHelp = "Automatic exposure."
    static let asShotHelp = "Back to the camera’s exposure."
    static let matchedHelp = "About as bright as the camera’s preview, or the file."
    var title: String { switch self { case .auto: "Auto"; case .asShot: "As Shot"; case .matched: "Match Camera" } }
    var help: String { switch self { case .auto: Self.autoHelp; case .asShot: Self.asShotHelp; case .matched: Self.matchedHelp } }

    func apply(to state: inout EditState) {
        state.brightnessMatch = self == .matched ? BrightnessMatch() : nil
        state.params["prep.exposure_ev"] = .number(0)
        EditorModel.developAsShot(&state)
        if self == .auto {
            state.params[EditorModel.autoExposurePath] = .bool(true)
            state.params[EditorModel.meteringPath] = .string(EditorModel.autoMetering)
            state.params[EditorModel.headroomPath] = .bool(true)
        }
    }
}
