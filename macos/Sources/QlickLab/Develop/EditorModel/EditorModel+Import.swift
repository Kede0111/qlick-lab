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
    // MARK: Qlick Lab — import

    /// A recipe as the edits of a photograph that has none yet: what the import writes for each photograph it's
    /// given to. Through the engine's `preset_import`, as applying it in Recipes does.
    func labRecipeState(_ preset: PresetFile) async -> EditState? {
        guard hasCatalog, let engine else { return nil }
        do {
            let text = try Self.presetText(try await presetLibrary.read(preset))
            let base = plainState
            let (_, result) = try await engine.request(["command": EngineCommand.presetImport.json, "text": .string(text), "params": base.params])
            let (film, paper) = (result["film"].string, result["paper"].string)
            guard films.contains(where: { $0.id == film }), papers.contains(where: { $0.id == paper }) else { return nil }
            var next = base
            next.film = film; next.paper = paper; next.params = result["params"]
            // Its Develop part, with the box ticked; the import's balance and match are written after.
            if let develop = recipeDevelop(text) { next = develop.applied(to: next, photo: base) }
            return next
        } catch {
            return nil
        }
    }

    /// Writes what an import decided for a photograph it just copied and checked: its rating, its mark, how it's
    /// turned and its recipe, in its sidecar (or inside a DNG, where Settings keeps them). False when nothing could
    /// be written. Queued: `labFlushSidecars` writes them.
    /// `develop`, the import's own development (its film, Auto Exposure), when it applies to `photo`
    /// (`labImportDevelops`): on top of its recipe, or of a new photograph's state with the film chosen.
    @discardableResult func labWriteImported(_ photo: URL, marks: ImportMarks, recipe: EditState?,
                                             balance: (temperature: Double, tint: Double)? = nil, develop: ImportDevelop? = nil,
                                             writable: Bool? = nil) -> Bool {
        let flag = marks.flag.flatMap(PhotoSidecar.Flag.init(rawValue:))
        let develop = develop.flatMap { $0.writesEdits || recipe != nil ? $0 : nil }
        let wantsEdits = recipe != nil || develop != nil || marks.rotation % 4 != 0
        let label = marks.label.flatMap(ColorLabel.init(word:))
        guard wantsEdits || marks.rating > 0 || flag != nil || label != nil else { return true }
        // `writable`: the import asked the folder already, once (on a share each question is a trip).
        guard sidecarsEnabled, let sidecars, sidecars.writes, writable ?? PhotoLibrary.canWrite(beside: photo) else { return false }
        var patch = SidecarPatch(variant: SidecarRestore.newVariantID(), primary: true, defaultsVersion: SidecarDefaults.latest, app: Self.appVersion)
        if marks.rating > 0 { patch.rating = marks.rating }
        if let flag { patch.flag = .some(flag) }
        if let label { patch.label = .some(label) }
        var wrote = true
        if wantsEdits {
            if hasCatalog, let data = engine?.paths.data, let table = try? SidecarDefaults.load(version: SidecarDefaults.latest, data: data) {
                var state = recipe ?? labImportState(film: develop?.film)
                if let scan = develop?.scan { state = plainState.declared(scan, defaults: defaults) }
                if marks.rotation % 4 != 0 { state.params["io.rotate_cw"] = .number(Double(((marks.rotation % 4) + 4) % 4)) }
                if recipe != nil {
                    if let balance, Self.rawExtensions.contains(photo.pathExtension.lowercased()) {
                        state.setBalance(balance)
                    }
                }
                // A recipe applying its brightness keeps it: no auto exposure on top.
                if develop?.autoExposure == true, recipe == nil || !recipeApplyGroups.contains(.brightness) {
                    LabExposure.auto.apply(to: &state)
                }
                patch.edits = .some(PhotoSidecar.encodeEdits(state, matchSolved: false, table: table))
                patch.known = known(table)
            } else {
                wrote = false
            }
        }
        sidecars.enqueue(patch, for: photo)
        return wrote
    }

    /// A new photograph's state, developed on `film` when it's one this version has (with its paper,
    /// as choosing it in Settings › New photographs does); else on the film new photographs open with.
    func labImportState(film: String?) -> EditState {
        var state = plainState
        guard let film, film != state.film, films.contains(where: { $0.id == film }) else { return state }
        state = PreviewRules.choosing(film, paper: false, keepPaper: previews.keepPaper, in: state, stocks: stocks)
        state.params["io.scan_film"] = .bool(films.first(where: { $0.id == state.film })?.positive ?? false)
        return state
    }

    /// Whether the import develops `photo` itself: given a recipe, or with the import's own development
    /// chosen (`develop`) on a photograph that comes without one. A photograph that arrives developed (QLab's
    /// `.qsidecar`, edits already beside it) keeps its development: only a recipe given to it replaces it.
    /// `arrivedDeveloped`, when the import read it already (`labArrivedDeveloped`), spares reading the sidecar here.
    func labImportDevelops(_ photo: URL, recipe: EditState?, develop: ImportDevelop, arrivedDeveloped: Bool? = nil) -> Bool {
        if recipe != nil { return true }
        guard develop.any else { return false }
        if let arrivedDeveloped { return !arrivedDeveloped }
        return readSidecar(photo, variant: nil)?.edits == nil
    }

    /// Which of `photos` arrive with edits beside them, read off the main thread a few at a time: on a share each
    /// read is a trip over the network, and thousands of them one after another on the main thread hold the window.
    /// Empty when the import develops nothing itself (nothing to ask).
    func labArrivedDeveloped(_ photos: [URL], develops: Bool) async -> [URL: Bool] {
        guard develops, let lookup = sidecarLookup, !photos.isEmpty else { return [:] }
        let answers = await ParallelLooks.map(photos) { photo in
            SidecarRestore.read(photo: photo, variant: nil, store: lookup.store, data: lookup.data).edits != nil
        } ?? []
        return Dictionary(zip(photos, answers), uniquingKeysWith: { a, _ in a })
    }

    /// Writes the queued sidecar changes; the photographs it couldn't write, with why.
    @discardableResult func labFlushSidecars() async -> [URL: String] { await sidecars?.flush() ?? [:] }


    /// Keeps `savingLeft` up to date until everything is written.
    func labWatchSaving() {
        guard savingWatch == nil, let sidecars else { return }
        savingWatch = Task { [weak self] in
            while !Task.isCancelled {
                let left = sidecars.pendingCount
                guard let self else { return }
                self.savingLeft = left
                if left == 0 { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
            self?.savingWatch = nil
        }
    }

    func shutdown() {
        cancelBrightnessMatch()
        matchCache.flush()
        WrittenSizes.shared.flush()

        closing = true; pendingRender?.cancel(); activityTimer?.cancel()
        powerStateObservers.forEach(NotificationCenter.default.removeObserver); powerStateObservers = []
        thumbnailTask?.cancel(); thumbnailIdle?.cancel()
        thumbnailsDeveloping.values.forEach { $0.task.cancel() }; thumbnailEngines.values.forEach { $0.stop() }
        exportJob?.cancel(); batch?.job?.cancel(); batchEngine?.stop(); engine?.stop()
        // Qlick Lab's own helpers.
        lab.previewBuilder.shutdown(); lab.proxyMaker.shutdown(); lab.compareModel.developer.shutdown()
        // An import under way stops after its file; its journal takes it up next time.
        lab.importer.runner?.cancel()
    }
    func report(_ error: Error) { self.error = error.localizedDescription; status = "Could not complete the operation" }
}

/// What the import develops besides a recipe (Import › Recipe): the film for the photographs without one,
/// and Auto Exposure and Auto WB, applied as the menus' commands apply them.
struct ImportDevelop: Equatable, Sendable {
    /// The film stock, nil for the one new photographs open with (Settings › Photographs).
    var film: String?
    var autoExposure = false
    var autoWhiteBalance = false
    /// A lab's finished scan: declared one, and nothing else.
    var scan: ScanKind?

    init(film: String? = nil, autoExposure: Bool = false, autoWhiteBalance: Bool = false, scan: ScanKind? = nil) {
        self.scan = scan == .off ? nil : scan
        self.film = film; self.autoExposure = autoExposure; self.autoWhiteBalance = autoWhiteBalance
    }
    init(_ options: ImportOptions) {
        self.init(film: options.developFilm, autoExposure: options.autoExposure == true, autoWhiteBalance: options.balanceEach)
    }

    /// Anything to develop on a photograph without a recipe.
    var any: Bool { film != nil || autoExposure || autoWhiteBalance || scan != nil }
    /// Edits written at once (Auto WB comes after, in the background).
    var writesEdits: Bool { film != nil || autoExposure || scan != nil }

    /// What of it goes on `photo`, treated as `scan` says: a lab's scan is declared one, and nothing more; a RAW never is.
    func on(_ photo: URL, as scan: ScanKind?) -> ImportDevelop {
        guard let scan, scan != .off, ScanKind.suits(photo) else { return self }
        return ImportDevelop(scan: scan)
    }
}

