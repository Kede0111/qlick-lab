// Qlick Lab — GPL-3.0-only.
import AppKit
import ImageIO
import Observation

/// A place photographs are imported from.
struct ImportSource: Identifiable, Hashable, Sendable {
    /// `phone` is an iPhone's QLab folder, copied to a transit folder (`PhoneImport`).
    enum Kind: String, Sendable { case card, disk, folder, phone }
    /// Where its photographs are listed from: a card's `DCIM`, a folder itself.
    var root: URL
    /// Its volume's mount point, when it's a card or a disk.
    var volume: URL?
    var name: String
    var kind: Kind
    var uuid: String?
    var id: URL { root }
    var symbol: String {
        switch kind {
        case .card: LabGlyph.card.symbol
        case .disk: "externaldrive"
        case .folder: "folder"
        case .phone: "iphone"
        }
    }
}

/// The volumes photographs may come from: memory cards (they hold a `DCIM` folder) and other disks that can be
/// taken out. Nothing is read from them here but their names.
enum ImportVolumes {
    static func mounted() -> [ImportSource] {
        let keys: [URLResourceKey] = [.volumeNameKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsInternalKey, .volumeUUIDStringKey,
                                      .volumeIsRootFileSystemKey, .volumeIsBrowsableKey, .volumeIsLocalKey]
        // The list without asking the disks; a disk that doesn't answer (a NAS gone away) is left out.
        let volumes = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        return volumes.compactMap { volume in
            guard VolumeReach.answers(volume.path), let values = try? volume.resourceValues(forKeys: Set(keys)),
                  values.volumeIsRootFileSystem != true, values.volumeIsBrowsable != false else { return nil }
            let external = values.volumeIsInternal != true || values.volumeIsRemovable == true || values.volumeIsEjectable == true
            guard external else { return nil }
            let name = values.volumeName ?? volume.lastPathComponent
            // A share on the network (a NAS) is never a camera's card, and listing it is what hangs when
            // its server has gone; a local disk is listed with a time limit all the same.
            if values.volumeIsLocal != false, let dcim = VolumeReach.look(volume.path, { cardFolder(of: volume) }) ?? nil {
                return ImportSource(root: dcim, volume: volume, name: name, kind: .card, uuid: values.volumeUUIDString)
            }
            return ImportSource(root: volume, volume: volume, name: name, kind: .disk, uuid: values.volumeUUIDString)
        }
    }

    /// A camera's folder at the top of a volume, however it's spelled.
    static func cardFolder(of volume: URL) -> URL? {
        let children = (try? FileManager.default.contentsOfDirectory(at: volume, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        return children.first { $0.lastPathComponent.uppercased() == "DCIM" && (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }
    }

    static func folder(_ url: URL) -> ImportSource {
        ImportSource(root: url, volume: nil, name: url.lastPathComponent, kind: .folder, uuid: nil)
    }
}

/// Reads a source without developing anything: its files, then what each says of itself.
enum ImportScan {
    /// Every photograph under `root`, sub-folders included. Hidden files and packages are skipped.
    static func files(in root: URL, cancelled: () -> Bool = { false }) -> [ImportFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey, .contentModificationDateKey]
        guard let walker = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return [] }
        var files: [ImportFile] = []
        for case let url as URL in walker {
            if cancelled() { return [] }
            guard PhotoFolder.extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true else { continue }
            files.append(ImportFile(url: url, size: values.fileSize ?? 0, modified: values.contentModificationDate))
        }
        return files
    }

    struct Facts: Sendable {
        var captured: CaptureTime?
        var camera: String?
        var lens: String?
        var exposed = false
        /// Its header could be read as a picture's: a file that can't (cut short, damaged, empty) is flagged.
        var readable = true
    }

    /// When and with what a photograph was taken, from its header.
    static func facts(of url: URL) -> Facts {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] != nil || properties[kCGImagePropertyExifDictionary] != nil else { return Facts(readable: false) }
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let text = (exif[kCGImagePropertyExifDateTimeOriginal] ?? exif[kCGImagePropertyExifDateTimeDigitized] ?? tiff[kCGImagePropertyTIFFDateTime]) as? String
        func clean(_ value: Any?) -> String? {
            guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
            return text
        }
        // A scanner that only says its maker's name is still one.
        let make = clean(tiff[kCGImagePropertyTIFFMake]), model = clean(tiff[kCGImagePropertyTIFFModel])
        let camera = make.map { ImportSession.isScanner($0) } == true ? [make, model].compactMap { $0 }.joined(separator: " ") : model
        return Facts(captured: text.flatMap(CaptureTime.init(exif:)), camera: camera, lens: clean(exif[kCGImagePropertyExifLensModel]),
                     exposed: [kCGImagePropertyExifExposureTime, kCGImagePropertyExifFNumber, kCGImagePropertyExifISOSpeedRatings].contains { exif[$0] != nil })
    }

    /// A photograph as its camera rendered it, `maxPixels` on its long side at most: the preview inside the file,
    /// so nothing is developed. The whole file is read only when it holds none.
    static func preview(of url: URL, maxPixels: Int) -> CGImage? {
        autoreleasepool {
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            var options: [CFString: Any] = [kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                                            kCGImageSourceShouldCacheImmediately: true]
            if !EditorModel.rawExtensions.contains(url.pathExtension.lowercased()) { options[kCGImageSourceCreateThumbnailFromImageAlways] = true }
            else { options[kCGImageSourceCreateThumbnailFromImageIfAbsent] = true }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }
}

/// A photograph QLab developed, as its `.qsidecar` (beside it) says: the active version (the first
/// variant) holds edits, and names the recipe it was made with, if any.
struct ImportDevelopment: Hashable, Sendable {
    /// The recipe's name (`recipe`), nil when the development isn't a recipe's.
    var recipe: String?
    /// The version's name in QLab (`name`).
    var name: String?

    /// Nil when the photograph has no `.qsidecar` (or `.qlick`), or its active version holds no edits. A few
    /// kilobytes read: call it off the main thread.
    static func read(photo: URL) -> ImportDevelopment? {
        guard let raw = try? SidecarStore.readQlick(photo: photo), let variant = raw["variants"].array.first,
              case .object(let edits) = variant["edits"], !edits.isEmpty else { return nil }
        func text(_ value: JSONValue) -> String? {
            let text = value.string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return ImportDevelopment(recipe: text(variant["recipe"]), name: text(variant["name"]))
    }
}

/// Which frames the import's grid shows.
enum ImportFilter: String, CaseIterable, Sendable {
    case all, new, checked, picks, unmarked, rejects, bursts, twins, unreadable
    var title: String {
        switch self {
        case .all: "All"
        case .new: "New"
        case .checked: "To Import"
        case .picks: "Picks"
        case .unmarked: "Unmarked"
        case .rejects: "Rejects"
        case .bursts: "Bursts"
        case .twins: "Duplicates"
        case .unreadable: "Unreadable"
        }
    }
    var help: String {
        switch self {
        case .all: "Every photograph of the source"
        case .new: "Those this catalog hasn’t imported yet"
        case .checked: "Those the import will take"
        case .picks: "Those ringed"
        case .unmarked: "Those neither ringed nor crossed out"
        case .rejects: "Those crossed out"
        case .bursts: "Those taken within two seconds of another"
        case .twins: "Those found twice in the source"
        case .unreadable: "Files that can’t be read as photographs"
        }
    }
}

enum ImportView: String, Sendable { case grid, loupe, compare }

/// How an import shows itself while it runs.
enum ImportProgressStyle: String, CaseIterable, Sendable {
    case automatic, filmLab, compact
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .filmLab: "Film Lab"
        case .compact: "Compact"
        }
    }
    static let key = "qlick.importProgressStyle"
    /// Above this many photographs Automatic shows the compact list.
    static let compactAbove = 500
}

/// The import room's state: the source being looked at, what's chosen of it, where it will go, and the import
/// running. It reads the source and never writes to it: marks made here live here until each photograph's copy is
/// checked.
@MainActor @Observable final class ImportSession {
    @ObservationIgnored unowned let model: EditorModel

    // MARK: Sources

    private(set) var volumes: [ImportSource] = []
    private(set) var source: ImportSource?
    /// The iPhones plugged in, offered as "iPhone · QLab".
    let phones = PhoneImport()
    /// Cards put in since the room was last looked at: the sidebar says so.
    var cards: [ImportSource] { volumes.filter { $0.kind == .card } }

    // MARK: The source's photographs

    private(set) var frames: [ImportFrame] = []
    private(set) var scanning = false
    /// How many frames have said when they were taken.
    private(set) var factsRead = 0
    var datesReady: Bool { !scanning && !recognizing && factsRead >= frames.count }
    /// Frames this catalog imported before (the ledger).
    private(set) var known: Set<URL> = []
    /// Frames of a burst, with their burst's number.
    private(set) var bursts: [URL: Int] = [:]
    /// Photographs found more than once in the source (same name, size and capture time, in two folders
    /// of a card or a disk): each with the first of its kind. The first is imported, the others are left out while
    /// "Leave out what's already imported" is on.
    private(set) var twins: [URL: URL] = [:]
    /// Files whose header can't be read as a photograph's.
    private(set) var unreadable: Set<URL> = []
    /// What the grid shows, in order.
    private(set) var shown: [ImportFrame] = []
    /// Frames QLab developed (their `.qsidecar` holds a development), each with what it names.
    private(set) var developments: [URL: ImportDevelopment] = [:]
    /// Those developed here already, with the settings of their sidecar's active version, at the grid's
    /// size (`developedSide`): the grid, the Film Lab and the loupe show these instead of the camera's preview.
    private(set) var developed: [URL: CGImage] = [:]
    @ObservationIgnored private var developedOrder: [URL] = []
    @ObservationIgnored private var developQueue: [URL] = []
    @ObservationIgnored private var developPump: Task<Void, Never>?
    /// The grid's developments: enough for its largest cells.
    static let developedSide = 640
    /// How many are kept (about 1 MB each); one scrolled back to is developed again.
    static let developedKept = 400

    // MARK: Triage

    /// Frames unchecked by hand.
    private(set) var excluded: Set<URL> = []
    private(set) var marks: [URL: ImportMarks] = [:]
    private(set) var selected: Set<URL> = []
    private(set) var current: URL?
    @ObservationIgnored private var anchor: URL?
    var filter = ImportFilter.all { didSet { if filter != oldValue { refreshShown() } } }
    /// The one kind of file the grid shows (nil: every kind), on top of `filter`.
    var fileType: ImportFileType? { didSet { if fileType != oldValue { refreshShown() } } }
    /// The kinds of file in the source, with how many frames hold each (`ImportFileType.counts`).
    private(set) var fileTypes: [(type: ImportFileType, count: Int)] = []
    var view = ImportView.grid
    /// A section of the panel to bring into view (`import panel <section>`, automation): "recipe".
    var panelSection: String?
    var cellSize: Double = UserDefaults.standard.object(forKey: "qlick.importCell") as? Double ?? 190 {
        didSet { UserDefaults.standard.set(cellSize, forKey: "qlick.importCell") }
    }
    /// The loupe shows the camera's preview beside the recipe's development.
    var splitBefore = true

    // MARK: Where it goes

    /// The frames Treat As was answered for by hand: they aren't guessed any more.
    @ObservationIgnored private var treated: Set<URL> = []
    /// The lab's scans are still being told from the photographs.
    private var recognizing = false
    var options = ImportSession.loadOptions() {
        didSet {
            guard options != oldValue else { return }
            Self.saveOptions(options)
            if options.skipDuplicates != oldValue.skipDuplicates || options.skipRejected != oldValue.skipRejected { refreshShown() }
            replan()
        }
    }
    private(set) var plan = ImportPlan() { didSet { present = plan.present } }
    /// Checked, and still not taken: the very same file is already where it would be copied. With its folder.
    private(set) var present: [URL: String] = [:]
    private(set) var planning = false
    private(set) var freeSpace: Int?
    /// The Saved Settings of the open catalogue (`SavedImportSettings`), read by `loadProfiles()`.
    private(set) var profiles: [String: ImportOptions] = [:]
    @ObservationIgnored private var profilesCatalog: URL?
    var progressStyle = UserDefaults.standard.string(forKey: ImportProgressStyle.key).flatMap(ImportProgressStyle.init) ?? .automatic {
        didSet { UserDefaults.standard.set(progressStyle.rawValue, forKey: ImportProgressStyle.key) }
    }

    // MARK: The import running

    var run: ImportRun?
    /// An import a quit, a crash or a pulled card left unfinished.
    private(set) var unfinished: ImportJournal?
    @ObservationIgnored var runner: ImportRunner?
    /// Between Import and the first file: the plan is made once more, on the disk as it is.
    var starting = false
    /// Add in Place as it runs: Stop cancels it.
    @ObservationIgnored var adding: Task<Void, Never>?
    @ObservationIgnored var activity: NSObjectProtocol?

    @ObservationIgnored private var scan: Task<Void, Never>?
    @ObservationIgnored private var planTask: Task<Void, Never>?
    @ObservationIgnored private var ledgerCache: ImportLedger?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []
    @ObservationIgnored private var index: [URL: Int] = [:]
    /// The source opened last: the Archive and the card are kept while it's the same one.
    @ObservationIgnored private var lastSource: URL?

    init(model: EditorModel) {
        self.model = model
        guard NSClassFromString("XCTestCase") == nil else { return }
        refreshVolumes()
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didMountNotification, NSWorkspace.didUnmountNotification, NSWorkspace.didRenameVolumeNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refreshVolumes() }
            })
        }
        if let journal = ImportJournal.read(), journal.remaining > 0 { unfinished = journal } else { ImportJournal.remove() }
    }

    /// The catalog's memory of what it imported.
    var ledger: ImportLedger {
        let url = ImportLedger.file(inCatalog: model.lab.store.directory)
        if let ledgerCache, ledgerCache.url == url { return ledgerCache }
        let ledger = ImportLedger(url: url)
        ledgerCache = ledger
        return ledger
    }

    // MARK: Sources

    func refreshVolumes() {
        volumes = ImportVolumes.mounted()
        // The source's card was taken out: its photographs can't be read any more.
        if let source, source.volume != nil, !volumes.contains(where: { $0.root == source.root }), run == nil { close() }
    }

    func open(_ source: ImportSource) {
        guard run == nil else { return }
        scan?.cancel()
        self.source = source
        frames = []; index = [:]; shown = []; known = []; bursts = [:]; twins = [:]; unreadable = []
        excluded = []; marks = [:]; selected = []; current = nil; anchor = nil; fileType = nil; fileTypes = []
        stopDeveloping(); developed = [:]; developedOrder = []
        // A development from QLab is what's looked at; the camera's preview is beside it on request.
        if source.kind == .phone { splitBefore = false }
        // What belongs to one import subject is chosen again for each source: the Archive (required), the Box or Roll,
        // the film card. `LabState.importFolders` names the Archive after opening.
        if source.root != lastSource {
            options.archive = ""; options.archiveID = nil; options.boxID = nil; options.rollID = nil
            options.film = nil; options.camera = nil; options.notes = nil
        }
        lastSource = source.root
        factsRead = 0; scanning = true; recognizing = true; treated = []; view = .grid; filter = .all
        plan = ImportPlan()
        // A card's photographs can't stay where they are: it starts on Copy.
        if source.kind == .card || source.kind == .phone, options.mode == .add { options.mode = .copy }
        let root = source.root
        scan = Task { [weak self] in
            let files = await Task.detached(priority: .userInitiated) { ImportScan.files(in: root, cancelled: { Task.isCancelled }) }.value
            guard let self, !Task.isCancelled else { return }
            self.frames = ImportFrame.frames(from: files)
            self.index = Dictionary(uniqueKeysWithValues: self.frames.enumerated().map { ($1.id, $0) })
            self.scanning = false
            self.refreshShown()
            self.current = self.shown.first?.id
            if source.kind == .phone { self.developAll(self.frames.map(\.id)) }
            // Then what each says of itself, a batch at a time, so the grid is there at once.
            let urls = self.frames.map(\.id)
            for start in stride(from: 0, to: urls.count, by: 48) {
                let batch = Array(urls[start..<min(start + 48, urls.count)])
                let read = await Task.detached(priority: .utility) { () -> [ImportScan.Facts] in
                    var facts = [ImportScan.Facts](repeating: ImportScan.Facts(), count: batch.count)
                    facts.withUnsafeMutableBufferPointer { buffer in
                        guard let out = buffer.baseAddress else { return }
                        nonisolated(unsafe) let slots = out
                        DispatchQueue.concurrentPerform(iterations: batch.count) { slots[$0] = ImportScan.facts(of: batch[$0]) }
                    }
                    return facts
                }.value
                guard !Task.isCancelled else { return }
                for (url, facts) in zip(batch, read) {
                    guard let at = self.index[url] else { continue }
                    self.frames[at].captured = facts.captured; self.frames[at].camera = facts.camera; self.frames[at].lens = facts.lens
                    self.frames[at].exposed = facts.exposed
                    if !facts.readable || self.frames[at].file.size == 0 { self.unreadable.insert(url) }
                }
                self.factsRead = min(start + batch.count, urls.count)
            }
            self.factsRead = urls.count
            await self.recognizeScans()
            guard !Task.isCancelled else { return }
            self.recognizing = false
            self.refreshKnown()
            self.refreshShown()
            self.replan()
        }
    }

    // MARK: A lab's scans

    /// The checked frames that can be a lab's scans: finished pictures, not RAWs.
    var finishedFrames: [ImportFrame] { includedFrames.filter { ScanKind.suits($0.id) } }
    /// The checked frames a film and a recipe develop: all but the lab's scans.
    var developedFrames: [ImportFrame] { includedFrames.filter { marks[$0.id]?.scan == nil } }
    /// Every photograph checked is a scan: no film and no recipe to choose.
    var onlyScans: Bool { !includedFrames.isEmpty && developedFrames.isEmpty }

    /// What the finished pictures of `ids` are: photographs to develop, or a lab's scans. RAWs among them stay as they
    /// are. The recipe given to what's now a scan goes: none develops it.
    func treat(_ ids: [URL], as kind: ScanKind) {
        let ids = ids.filter(ScanKind.suits)
        treated.formUnion(ids)
        change(ids) { mark in
            mark.scan = kind == .off ? nil : kind
            if kind != .off { mark.recipe = nil }
        }
    }
    /// What `ids` are when they all say the same.
    func treatment(of ids: [URL]) -> ScanKind? {
        let kinds = Set(ids.map { marks[$0]?.scan ?? .off })
        return kinds.count == 1 ? kinds.first : nil
    }

    /// The makers of the scanners labs and photographers use, as their files name them.
    nonisolated static func isScanner(_ camera: String) -> Bool {
        let name = camera.lowercased()
        return ["noritsu", "ez controller", "hs-1800", "qss", "sp-3000", "sp3000", "sp-500", "frontier", "coolscan", "flextight", "pakon", "plustek", "opticfilm", "epson", "perfection",
                "imacon", "scanmate", "reflecta", "drum scan"].contains(where: name.contains)
    }

    /// Tells the lab's scans from the photographs, file by file, in a folder that holds both as in any other. A film is
    /// in colour or in black and white as a whole, so that is judged by the folder, on a few of its scans.
    private func recognizeScans() async {
        let films = Dictionary(grouping: frames.filter(\.looksScanned).map(\.id)) { $0.deletingLastPathComponent() }
        guard !films.isEmpty else { return }
        let samples = films.mapValues { film in stride(from: 0, to: film.count, by: max(film.count / 5, 1)).prefix(5).map { film[$0] } }
        let gray = await Task.detached(priority: .userInitiated) { () -> Set<URL> in
            let asked = samples.flatMap { folder, urls in urls.map { (folder, $0) } }
            let spreads = await ParallelLooks.map(asked.map(\.1)) { ImportScan.preview(of: $0, maxPixels: 160).flatMap(ScanKind.colorSpread) } ?? []
            var found: [URL: [Double]] = [:]
            for (ask, spread) in zip(asked, spreads) { if let spread { found[ask.0, default: []].append(spread) } }
            return Set(found.filter { $0.value.sorted()[$0.value.count / 2] < ScanKind.graySpread }.keys)
        }.value
        guard !Task.isCancelled else { return }
        for (folder, film) in films {
            for id in film where !treated.contains(id) {
                var mark = marks[id] ?? ImportMarks()
                mark.scan = gray.contains(folder) ? .blackAndWhite : .color
                mark.recipe = nil
                marks[id] = mark
            }
        }
    }

    /// Whether an import is under way (its plan being made, files being copied, or Add in Place running). One that's
    /// over, its account still on screen, isn't.
    var isBusy: Bool { run.map { !$0.finished } ?? false || starting || adding != nil }

    /// Another catalogue opens: the source closes and what was chosen in this one (its Archive, Box or Roll) goes.
    func forgetCatalog() {
        close()
        // The account of an import into it goes too.
        dismissRun()
        lastSource = nil
        options.archive = ""; options.archiveID = nil; options.boxID = nil; options.rollID = nil
        ledgerCache = nil
    }

    func close() {
        scan?.cancel(); scan = nil; recognizing = false
        // What was developed stays for the import's progress, which shows it; the next source drops it.
        stopDeveloping()
        source = nil; frames = []; index = [:]; shown = []; selected = []; current = nil; scanning = false; plan = ImportPlan()
    }

    /// A folder (or a disk) chosen in the panel.
    func chooseFolder(startingAt folder: URL? = nil) {
        let panel = NSOpenPanel()
        panel.title = "Import From"
        panel.message = "Choose a folder of photographs. Its sub-folders are read too."
        panel.prompt = "Choose"
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = false
        if let folder { panel.directoryURL = folder }
        LabPanel.begin(panel) { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { self?.open(ImportVolumes.folder(url)) }
        }
    }

    // MARK: What's shown

    func frame(_ id: URL) -> ImportFrame? { index[id].map { frames[$0] } }

    // MARK: Qlick Lab: QLab's developments

    /// Reads which frames QLab developed, then develops them one at a time in the lab's developer, off the main
    /// thread: those on screen first (`wantDevelopment`), then the others in the grid's order.
    private func developAll(_ urls: [URL]) {
        stopDeveloping()
        developPump = Task { [weak self] in
            let found = await Task.detached(priority: .utility) { urls.compactMap { url in ImportDevelopment.read(photo: url).map { (url, $0) } } }.value
            guard let self, !Task.isCancelled else { return }
            self.developments = Dictionary(found, uniquingKeysWith: { first, _ in first })
            self.developQueue.append(contentsOf: found.map(\.0).filter { !self.developQueue.contains($0) })
            self.developPump = nil
            self.pumpDevelopments()
        }
    }

    /// A cell on screen asks for its frame's development: it's developed next.
    func wantDevelopment(_ id: URL) {
        guard developments[id] != nil, developed[id] == nil else { return }
        developQueue.removeAll { $0 == id }
        developQueue.insert(id, at: 0)
        pumpDevelopments()
    }

    private func pumpDevelopments() {
        guard developPump == nil, !developQueue.isEmpty else { return }
        developPump = Task { [weak self] in
            while let self, !Task.isCancelled, !self.developQueue.isEmpty {
                let next = self.developQueue.removeFirst()
                guard self.developed[next] == nil, self.developments[next] != nil else { continue }
                let image = await self.model.lab.compareModel.developer.image(.init(item: next, longSide: Self.developedSide))
                guard !Task.isCancelled else { return }
                if let image { self.keepDeveloped(image, for: next) }
            }
            self?.developPump = nil
        }
    }

    private func keepDeveloped(_ image: CGImage, for id: URL) {
        developed[id] = image
        developedOrder.removeAll { $0 == id }
        developedOrder.append(id)
        while developedOrder.count > Self.developedKept { developed[developedOrder.removeFirst()] = nil }
    }

    private func stopDeveloping() {
        developPump?.cancel(); developPump = nil
        developQueue = []
        developments = [:]
    }
    func marks(for id: URL) -> ImportMarks { marks[id] ?? ImportMarks() }

    /// Whether the import takes this frame.
    func included(_ id: URL) -> Bool {
        if excluded.contains(id) { return false }
        if options.skipRejected, marks[id]?.flag == "reject" { return false }
        if options.skipDuplicates, known.contains(id) || twins[id] != nil { return false }
        return true
    }
    var includedFrames: [ImportFrame] { frames.filter { included($0.id) } }
    /// How many of the source's frames the import takes, and why the others stay behind. What's checked is counted even
    /// before a destination is chosen.
    var tally: ImportTally {
        var tally = ImportTally(total: frames.count)
        for frame in frames {
            let id = frame.id
            if excluded.contains(id) { tally.unchecked += 1 }
            else if options.skipRejected, marks[id]?.flag == "reject" { tally.crossedOut += 1 }
            else if options.skipDuplicates, known.contains(id) { tally.imported += 1 }
            else if options.skipDuplicates, twins[id] != nil { tally.twice += 1 }
            else if present[id] != nil { tally.present += 1 }
            else { tally.taken += 1 }
        }
        return tally
    }

    private func refreshKnown() {
        let ledger = ledger
        known = Set(frames.filter { ledger.imported($0.file, captured: $0.captured) != nil }.map(\.id))
        let ordered = frames.sorted { ($0.time?.seconds ?? 0, $0.file.url.path) < ($1.time?.seconds ?? 0, $1.file.url.path) }
        var found: [URL: Int] = [:]
        for (number, group) in ImportBursts.groups(ordered.map(\.captured)).enumerated() {
            for at in group { found[ordered[at].id] = number }
        }
        bursts = found
        twins = Self.twins(of: frames)
    }

    /// The photographs found again in the same source: same name (any case), same size, same capture time. Each is
    /// paired with the first met in the source's order, which is the one imported.
    nonisolated static func twins(of frames: [ImportFrame]) -> [URL: URL] {
        struct Key: Hashable { var name: String; var size: Int; var time: CaptureTime? }
        var first: [Key: URL] = [:], found: [URL: URL] = [:]
        for frame in frames.sorted(by: { $0.file.url.path.localizedStandardCompare($1.file.url.path) == .orderedAscending }) {
            // Without the camera's own time a name and a size alone could be two different frames (two cards' L1000001).
            guard let time = frame.captured else { continue }
            let key = Key(name: frame.file.name.lowercased(), size: frame.file.size, time: time)
            if let earlier = first[key] { found[frame.id] = earlier } else { first[key] = frame.id }
        }
        return found
    }

    func refreshShown() {
        fileTypes = ImportFileType.counts(of: frames)
        if let fileType, !fileTypes.contains(where: { $0.type == fileType }) { self.fileType = nil; return }
        let kept = frames.filter { frame in
            if let fileType, !frame.holds(fileType) { return false }
            let mark = marks[frame.id]
            switch filter {
            case .all: return true
            case .new: return !known.contains(frame.id)
            case .checked: return included(frame.id)
            case .picks: return mark?.flag == "pick"
            case .unmarked: return mark?.flag == nil
            case .rejects: return mark?.flag == "reject"
            case .bursts: return bursts[frame.id] != nil
            case .twins: return twins[frame.id] != nil || twins.values.contains(frame.id)
            case .unreadable: return unreadable.contains(frame.id)
            }
        }
        // As they were taken, once that's known; a file's own date stands in till then.
        shown = kept.sorted { a, b in
            let (x, y) = (a.time?.seconds ?? 0, b.time?.seconds ?? 0)
            return x != y ? x < y : a.file.url.path.localizedStandardCompare(b.file.url.path) == .orderedAscending
        }
        if let current, !shown.contains(where: { $0.id == current }) { self.current = shown.first?.id; selected = [] }
    }

    // MARK: Selection

    /// The frames the keys act on: the selection, or the current frame alone.
    var targets: [URL] {
        // In the comparison the keys mark the pane last clicked, not all of them.
        if view == .compare || selected.isEmpty { return current.map { [$0] } ?? [] }
        return shown.map(\.id).filter(selected.contains)
    }
    /// What a click on a frame's check (in the grid or the loupe) acts on: the whole selection when the frame is part
    /// of a selection of several, else that frame alone. Never a frame left out of the selection.
    func checkTargets(clicked id: URL) -> [URL] { Self.checkTargets(clicked: id, selected: selected, shown: shown.map(\.id)) }
    nonisolated static func checkTargets(clicked id: URL, selected: Set<URL>, shown: [URL]) -> [URL] {
        guard selected.count > 1, selected.contains(id) else { return [id] }
        return shown.filter(selected.contains)
    }
    /// A click on a frame's check: what it shows flips, for the frame and the selection it belongs to.
    func clickCheck(_ id: URL) { setIncluded(!included(id), checkTargets(clicked: id)) }
    /// What the bar's Check and Uncheck act on: the selection when there is one of several, else every frame shown.
    var checkAllTargets: [URL] { Self.checkAllTargets(selected: selected, shown: shown.map(\.id)) }
    nonisolated static func checkAllTargets(selected: Set<URL>, shown: [URL]) -> [URL] {
        selected.count > 1 ? shown.filter(selected.contains) : shown
    }
    /// Makes `id` the current frame and leaves the selection as it is.
    func focus(_ id: URL) { current = id }

    func click(_ id: URL, command: Bool = false, shift: Bool = false) {
        if shift, let anchor = anchor ?? current, let from = shown.firstIndex(where: { $0.id == anchor }), let to = shown.firstIndex(where: { $0.id == id }) {
            selected = Set(shown[min(from, to)...max(from, to)].map(\.id))
        } else if command {
            if selected.isEmpty, let current { selected = [current] }
            if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
            anchor = id
        } else {
            selected = []
            anchor = id
        }
        current = id
    }

    func selectAll() { selected = Set(shown.map(\.id)) }
    func selectNone() { selected = [] }

    /// Moves the current frame by `step` frames (`extend` grows the selection, as ⇧ with the arrows).
    func move(by step: Int, extend: Bool = false) {
        guard !shown.isEmpty else { return }
        let at = current.flatMap { id in shown.firstIndex { $0.id == id } } ?? 0
        let next = shown[min(max(at + step, 0), shown.count - 1)].id
        if extend { click(next, shift: true) } else { click(next) }
    }

    // MARK: Marks

    private func change(_ ids: [URL], _ edit: (inout ImportMarks) -> Void) {
        for id in ids {
            var mark = marks[id] ?? ImportMarks()
            edit(&mark)
            marks[id] = mark.isEmpty ? nil : mark
        }
        if filter != .all || options.skipRejected { refreshShown() }
        replan()
    }

    /// Rings or crosses out the targets, or lifts the mark if they all carry it.
    func toggle(flag: String) {
        let ids = targets
        let all = !ids.isEmpty && ids.allSatisfy { marks[$0]?.flag == flag }
        change(ids) { $0.flag = all ? nil : flag }
    }
    func unmark() { change(targets) { $0.flag = nil } }
    func rate(_ stars: Int) { change(targets) { $0.rating = min(max(stars, 0), 5) } }
    /// Gives the targets a colour label, or takes it off if they all carry it (nil: off).
    func toggle(label: ColorLabel?) {
        let ids = targets
        let all = label != nil && !ids.isEmpty && ids.allSatisfy { marks[$0]?.label == label?.rawValue }
        change(ids) { $0.label = all ? nil : label?.rawValue }
    }
    func rotate(by quarter: Int) { change(targets) { $0.rotation = (($0.rotation + quarter) % 4 + 4) % 4 } }
    /// Gives `recipe` (a recipe's name, nil for none) to `ids`, or to the targets.
    /// A lab's scan takes none.
    func assign(recipe: String?, to ids: [URL]? = nil) { change((ids ?? targets).filter { marks[$0]?.scan == nil }) { $0.recipe = recipe } }

    /// Checks or unchecks the targets: all checked if any wasn't.
    func toggleIncluded(_ ids: [URL]? = nil) {
        let ids = ids ?? targets
        let check = ids.contains { excluded.contains($0) }
        for id in ids { if check { excluded.remove(id) } else { excluded.insert(id) } }
        if filter == .checked { refreshShown() }
        replan()
    }
    func setIncluded(_ on: Bool, _ ids: [URL]) {
        for id in ids { if on { excluded.remove(id) } else { excluded.insert(id) } }
        if filter == .checked { refreshShown() }
        replan()
    }
    /// Checks every frame holding a file of `type` and unchecks the others, across the whole source. With
    /// RAW + JPEG pairs, RAW or JPEG also says which of the two is copied. Nil checks every frame, both of a pair.
    func importOnly(_ type: ImportFileType?) {
        for frame in frames {
            if type.map(frame.holds) ?? true { excluded.remove(frame.id) } else { excluded.insert(frame.id) }
        }
        if frames.contains(where: { $0.companion != nil }) {
            switch type {
            case .raw: options.pairs = .rawOnly
            case .jpeg: options.pairs = .jpegOnly
            case nil: options.pairs = .both
            default: break
            }
        }
        if filter == .checked { refreshShown() }
        replan()
    }
    /// Keeps the first frame of every burst checked and unchecks the others.
    func keepFirstOfBursts() {
        var seen: Set<Int> = []
        let ordered = frames.sorted { ($0.time?.seconds ?? 0) < ($1.time?.seconds ?? 0) }
        for frame in ordered { if let burst = bursts[frame.id], !seen.insert(burst).inserted { excluded.insert(frame.id) } }
        refreshShown(); replan()
    }

    /// The recipes given, with how many frames each.
    var recipesInUse: [String: Int] {
        var counts: [String: Int] = [:]
        for frame in frames where included(frame.id) { if let recipe = marks[frame.id]?.recipe { counts[recipe, default: 0] += 1 } }
        return counts
    }

    // MARK: The plan

    /// Lays the checked frames out again, off the main thread, a moment after the last change.
    func replan() {
        planTask?.cancel()
        guard source != nil, datesReady else { return }
        let frames = includedFrames, options = options, card = source?.name ?? "", ledger = ledger
        planning = true
        planTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let (plan, free) = await Task.detached(priority: .userInitiated) { () -> (ImportPlan, Int?) in
                var world = ImportPlan.World()
                // What's already known was left out above; the plan has only the destination to look at.
                world.imported = { file, captured in options.skipDuplicates ? ledger.imported(file, captured: captured) : nil }
                return (ImportPlan.make(frames, options: options, card: card, world: world), options.destination.flatMap(ImportCopier.freeSpace(at:)))
            }.value
            guard let self, !Task.isCancelled else { return }
            self.plan = plan
            self.freeSpace = free
            self.planning = false
        }
    }

    /// Where the photograph in view (or the first to go) is copied, and under what name:
    /// `L1004394.DNG → Imports/2026/2026-09-19/20260919_0001.DNG`. Nil before the plan is made.
    var exampleLine: String? {
        guard options.mode != .add, let destination = options.destination else { return nil }
        let planned = current.flatMap { id in plan.frames.first { $0.id == id && $0.status == .new } } ?? plan.toCopy.first
        guard let planned, let file = planned.files.first else { return nil }
        let parts = [destination.lastPathComponent] + planned.folder.split(separator: "/").map(String.init) + [file.destination.lastPathComponent]
        return "\(file.source.name) → \(parts.joined(separator: "/"))"
    }

    /// Bytes the import writes: the copies and their second copies.
    var bytesNeeded: Int { options.mode == .add ? 0 : plan.bytes }
    /// Why the import can't start, in the user's words; nil when it can.
    var blocker: String? {
        if run != nil { return "An import is running." }
        if starting { return "Getting ready…" }
        guard source != nil else { return "Choose a source." }
        if scanning { return "Reading the source…" }
        if frames.isEmpty { return "No photographs here." }
        if !datesReady { return "Reading the dates…" }
        if options.mode != .add, options.destination == nil { return "Choose where the photographs go." }
        if !hasArchive { return "Choose an Archive for these photographs, or a new one." }
        if options.mode == .move, source?.kind == .card { return "Move isn’t offered for memory cards: copy, then format the card in the camera." }
        if let problem = plan.problems.first { return problem }
        if planning { return "Working out where the photographs go…" }
        if plan.toCopy.isEmpty {
            if !present.isEmpty { return "Every photograph checked is already in the destination." }
            let imported = plan.duplicates > 0 || (!known.isEmpty && frames.allSatisfy { known.contains($0.id) || !included($0.id) } && options.skipDuplicates)
            return imported ? "Everything here is already imported." : "Nothing is checked."
        }
        if options.mode != .add, let freeSpace, freeSpace < bytesNeeded { return "Not enough room on the destination." }
        if let second = options.secondCopy, let free = ImportCopier.freeSpace(at: second), free < plan.bytes { return "Not enough room for the second copy." }
        return nil
    }

    // MARK: Options and profiles

    private static let optionsKey = "qlick.importOptions"
    private static func loadOptions() -> ImportOptions {
        guard NSClassFromString("XCTestCase") == nil, let data = UserDefaults.standard.data(forKey: optionsKey),
              let options = try? JSONDecoder().decode(ImportOptions.self, from: data) else { return ImportOptions() }
        return options
    }
    private static func saveOptions(_ options: ImportOptions) {
        if let data = try? JSONEncoder().encode(ImportMode.remembered(options)) { UserDefaults.standard.set(data, forKey: optionsKey) }
    }
    /// Reads the open catalogue's Saved Settings: at launch, and when another catalogue opens.
    func loadProfiles(inCatalog directory: URL) {
        profilesCatalog = directory
        profiles = SavedImportSettings.read(inCatalog: directory)
    }
    func saveProfile(named name: String) {
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        profiles[name] = options
        if let profilesCatalog { SavedImportSettings.write(profiles, inCatalog: profilesCatalog) }
    }
    func deleteProfile(_ name: String) {
        profiles[name] = nil
        if let profilesCatalog { SavedImportSettings.write(profiles, inCatalog: profilesCatalog) }
    }
    func apply(profile name: String) { if let profile = profiles[name] { options = profile } }

    func setUnfinished(_ journal: ImportJournal?) { unfinished = journal }
    /// After an import, what it copied is known: the grid greys it.
    func importedNow() { refreshKnown(); refreshShown(); replan() }
}
