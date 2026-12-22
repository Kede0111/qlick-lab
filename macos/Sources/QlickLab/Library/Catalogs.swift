// Qlick Lab — GPL-3.0-only.
import AppKit
import UniformTypeIdentifiers

/// Catalogs: sets of projects kept apart. A catalog is a package (`Name.qlicklab`) holding its projects' small JSON
/// files, the import's Saved Settings and its memory of what it imported; the photographs stay where they are, so a catalog is
/// cheap to make, copy or archive. The lab opens one at a time; the first is the default, in Application Support.
@MainActor @Observable final class CatalogList {
    static let fileExtension = "qlicklab"
    static let type = UTType(exportedAs: "be.jackfrom.qlicklab.catalog", conformingTo: .package)
    static var defaultDirectory: URL { AppDataLocations.supportDirectory.appendingPathComponent("Projects", isDirectory: true) }
    private static let currentKey = "qlick.catalog", recentKey = "qlick.recentCatalogs"

    /// Catalogs opened before, most recent first, the current one included.
    private(set) var recent: [URL]
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // A catalogue on a disk that doesn't answer stays in the list: it's away, not gone.
        recent = (defaults.stringArray(forKey: Self.recentKey) ?? []).map { URL(fileURLWithPath: $0, isDirectory: true) }
            .filter { VolumeReach.exists($0.path) || VolumeReach.isSilent($0.path) }
    }

    /// The catalogue to open at launch: the last one, while it's there and its disk answers. Otherwise the Default
    /// Catalog opens, and `missed` says which one couldn't (the lab says so; the next launch tries it again).
    var initial: URL {
        if let path = defaults.string(forKey: Self.currentKey) {
            // Opened whole on the main thread: its disk must answer, slowly at worst, within a few seconds.
            let responds = VolumeReach.respondsWithin(path, patience: 5)
            if responds, VolumeReach.exists(path, patience: 5) { return URL(fileURLWithPath: path, isDirectory: true) }
            if URL(fileURLWithPath: path, isDirectory: true).labStandardized != Self.defaultDirectory.labStandardized {
                Self.missed = (URL(fileURLWithPath: path, isDirectory: true), silent: VolumeReach.isSilent(path) || (!responds && !VolumeReach.offline(path)))
            }
        }
        return Self.defaultDirectory
    }

    /// The catalogue `initial` couldn't open: not there (its disk not connected) or its disk not answering.
    static var missed: (url: URL, silent: Bool)?

    func remember(_ url: URL) {
        let url = url.labStandardized
        defaults.set(url.path, forKey: Self.currentKey)
        guard url != Self.defaultDirectory.labStandardized else { return }
        recent = [url] + recent.filter { $0.labStandardized != url }
        recent = Array(recent.prefix(10))
        defaults.set(recent.map(\.path), forKey: Self.recentKey)
    }

    static func name(of url: URL) -> String {
        url.labStandardized == defaultDirectory.labStandardized ? "Default Catalog" : url.deletingPathExtension().lastPathComponent
    }
}

extension LabState {
    var catalogName: String { projects.isOpen ? CatalogList.name(of: projects.directory) : "No Catalog" }

    /// Opens a catalog in place of the one open, which closes whole first: one catalogue at a time.
    func openCatalog(_ url: URL) {
        var directory = url.labStandardized
        if directory.pathExtension.lowercased() != CatalogList.fileExtension, directory != CatalogList.defaultDirectory.labStandardized,
           (try? directory.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory != true { return }
        if projects.isOpen, directory.path == projects.directory.labStandardized.path { return show(.library) }
        // A disk that doesn't answer within a few seconds isn't waited for: the catalogue open stays.
        guard VolumeReach.respondsWithin(directory.path, patience: 5) else {
            model.error = "The catalog “\(CatalogList.name(of: directory))” can’t be opened: its disk, “\(VolumeReach.volumeName(of: directory.path))”, isn’t answering."
            return
        }
        guard changesWritten(otherwise: { [weak self] in self?.openCatalog(url) }), leaveCatalog() else { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        directory = directory.labStandardized
        projects.open(directory: directory)
        projects.sidecars = model.sidecarLookup?.store
        projects.countAll()
        importer.loadProfiles(inCatalog: directory)
        followNewCatalog()
        catalogs.remember(directory)
        show(.library)
    }

    /// File › Catalog › Close: the catalogue closes whole and the lab stays open, holding nothing, until another is
    /// opened (`NoCatalogView`). The next launch opens the last catalogue open, as before.
    func closeCatalog() {
        guard projects.isOpen, changesWritten(otherwise: { [weak self] in self?.closeCatalog() }), leaveCatalog() else { return }
        projects.close()
        followNewCatalog()
        show(.library)
    }

    /// Whether the open catalogue can be left with everything in it written. Changes that still can't be are asked
    /// about, and `leave` is called again if they're let go.
    private func changesWritten(otherwise leave: @escaping @MainActor () -> Void) -> Bool {
        if !projects.isOpen || projects.writeUnwritten() { return true }
        let model = model, projects = projects
        Task {
            guard await model.ask(unwrittenQuestion(button: "Close Without Saving")).button == 1 else { return }
            projects.forgetUnwritten()
            leave()
        }
        return false
    }

    /// Asked before the lab closes a catalogue, or quits, with changes it couldn't write. Return cancels; `button`,
    /// the second, lets the changes go.
    func unwrittenQuestion(button: String) -> AppAlert {
        let path = projects.directory.path
        let disk = VolumeReach.volume(of: path) == nil ? "" : " on “\(VolumeReach.volumeName(of: path))”"
        return AppAlert(title: "The last changes to “\(catalogName)” aren’t saved.",
                        detail: "Its files\(disk) can’t be written. File › Catalog › Save As keeps everything in a copy elsewhere.",
                        buttons: [.init(title: "Cancel", role: .cancel), .init(title: button, role: .destructive)])
    }

    /// Closes everything the open catalogue showed or was doing, before another takes its place: the photograph
    /// and its folder or list, the loupe, the comparison, Back and Forward, the undo steps, the background work on
    /// its photographs, what Import had chosen in it, its lists. False (and nothing changes) while that can't be done:
    /// a crop under way, an import running.
    @discardableResult func leaveCatalog() -> Bool {
        if model.cropping { NSSound.beep(); return false }
        if importer.isBusy {
            model.error = "An import is under way in “\(catalogName)”. Let it finish, or stop it, before changing catalog."
            return false
        }
        model.closeFolder()
        // A photograph opened alone (not from a folder) closes too.
        model.forgetPhotograph()
        loupe = nil
        compare = CompareSetup()
        gamutCheck = nil
        copiedPhotos = []
        foundQuery = ""; libraryQuery = ""
        naming = nil; smartRollDraft = nil
        sidebarFold = SidebarFold()
        forgetPlaces()
        model.undoManager?.removeAllActions()
        previewBuilder.cancel(); proxyMaker.cancel()
        importer.forgetCatalog()
        PhotoFolder.forgetLists()
        return true
    }

    /// The index and what's worked out from it follow the catalogue now, not a moment later: nothing of the one
    /// before is listed meanwhile (All Photographs, Picks, By Date, the search).
    private func followNewCatalog() {
        catalogDirectory = projects.directory.labStandardized.path
        catalog.open(catalog: projects.directory, cache: projects.isOpen && NSClassFromString("XCTestCase") == nil)
        finding = FindingCache()
        projects.forgetFramesNoArchiveHolds()
        if projects.isOpen { catalog.refresh(after: .milliseconds(300)) }
    }

    func newCatalogPanel() {
        let panel = NSSavePanel()
        panel.title = "New Catalog"
        panel.message = "A catalog holds its own Archives and Boxes. The photographs stay where they are."
        panel.prompt = "Create"
        panel.nameFieldStringValue = "Untitled Catalog"
        panel.allowedContentTypes = [CatalogList.type]
        LabPanel.begin(panel) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.newCatalog(at: url) }
        }
    }

    /// A new, empty catalogue at `url`. One already there (the panel asked) goes to the Trash whole; if it can't, it
    /// stays as it was and nothing is made.
    func newCatalog(at url: URL) {
        let fm = FileManager.default, name = CatalogList.name(of: url)
        if fm.fileExists(atPath: url.path) {
            // The open one closes first, so nothing is written into the new one in its place.
            if projects.isOpen, EditorModel.sameFile(url, projects.directory) {
                guard changesWritten(otherwise: { [weak self] in self?.newCatalog(at: url) }), leaveCatalog() else { return }
                projects.close()
                followNewCatalog()
            }
            do { _ = try model.trash.trash(url) } catch {
                model.error = "The catalog “\(name)” couldn’t be replaced. \(error.localizedDescription)"
                if !projects.isOpen { openCatalog(url) }
                return
            }
        }
        do { try fm.createDirectory(at: url, withIntermediateDirectories: true) } catch {
            model.error = "The catalog “\(name)” couldn’t be made. \(error.localizedDescription)"
            return
        }
        openCatalog(url)
    }

    func openCatalogPanel() {
        let panel = NSOpenPanel()
        panel.title = "Open Catalog"
        panel.prompt = "Open"
        panel.canChooseFiles = true; panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [CatalogList.type]
        LabPanel.begin(panel) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.openCatalog(url) }
        }
    }

    /// Saves the open catalog. Projects are written as they change, so this flushes them and, for the default
    /// catalog, which has no file of its own to name, asks where to keep a copy.
    func saveCatalog() {
        guard projects.isOpen else { return }
        if projects.directory.labStandardized == CatalogList.defaultDirectory.labStandardized { return saveCatalogAsPanel() }
        projects.saveAll()
        catalogs.remember(projects.directory)
    }

    /// Saves the open catalog's projects into a new one, which then stays open: the old one is left as it was.
    func saveCatalogAsPanel() {
        let panel = NSSavePanel()
        panel.title = "Save Catalog As"
        panel.message = "A copy of these Archives and Boxes in a catalog of its own, which then stays open."
        panel.prompt = "Save"
        panel.nameFieldStringValue = catalogName == "Default Catalog" ? "My Catalog" : catalogName + " copy"
        panel.allowedContentTypes = [CatalogList.type]
        LabPanel.begin(panel) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.saveCatalog(as: url) }
        }
    }

    /// The copy is made whole beside its place before anything there is touched; a catalogue it replaces (the panel
    /// asked) goes to the Trash, and comes back if the copy can't take its place.
    func saveCatalog(as url: URL) {
        guard projects.isOpen else { return }
        let open = projects.directory
        // Over itself: it's saved where it is.
        if EditorModel.sameFile(url, open) {
            projects.saveAll()
            return catalogs.remember(open)
        }
        let fm = FileManager.default
        do {
            let here = open.resolvingSymlinksInPath().labStandardized.path, there = url.resolvingSymlinksInPath().labStandardized.path
            guard !here.hasPrefix(there + "/"), !there.hasPrefix(here + "/") else {
                throw EngineError(message: "A catalog can’t be saved inside itself, nor over the folder that holds it.")
            }
            let beside = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: url, create: true)
            defer { try? fm.removeItem(at: beside) }
            let copy = beside.appendingPathComponent(url.lastPathComponent, isDirectory: true)
            try fm.createDirectory(at: copy, withIntermediateDirectories: true)
            // The projects, and the Saved Settings with them.
            for file in try fm.contentsOfDirectory(at: open, includingPropertiesForKeys: nil) where file.pathExtension == "json" {
                try fm.copyItem(at: file, to: copy.appendingPathComponent(file.lastPathComponent))
            }
            try projects.writeUnwritten(into: copy)
            if fm.fileExists(atPath: url.path) {
                let trashed = try model.trash.trash(url)
                do { try fm.moveItem(at: copy, to: url) } catch {
                    try? fm.moveItem(at: trashed, to: url)
                    throw error
                }
            } else {
                try fm.moveItem(at: copy, to: url)
            }
            // The copy has the changes the one open couldn't write.
            projects.forgetUnwritten()
            openCatalog(url)
        } catch {
            model.error = "The catalog couldn’t be saved. \(error.localizedDescription)"
        }
    }
}
