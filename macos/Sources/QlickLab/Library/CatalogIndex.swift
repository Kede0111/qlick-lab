// Qlick Lab — GPL-3.0-only.
import CryptoKit
import Foundation
import Observation

/// One photograph of the catalogue as the index keeps it: what its file says (capture time, camera, lens, exposure,
/// size) and what its sidecar says (marks, words, developments, recipe), each read again only when its file changes.
struct IndexedPhoto: Codable, Equatable, Sendable {
    var path: String
    /// The file's size and date, those from before the lab wrote into it (`WrittenSizes`): its facts are the same.
    var size: Int?
    var modified: Date?
    /// The sidecar as last read: its date and size, empty without one.
    var sidecarStamp = ""
    var captured: Date?
    var camera: String?
    var lens: String?
    var iso: Double?
    var exposure: Double?
    var aperture: Double?
    var focalLength: Double?
    var width: Double?
    var height: Double?
    var rating = 0
    var flag: String?
    var label: String?
    var keywords: [String] = []
    var title = ""
    var caption = ""
    var edited = false
    /// A lab's scan (`ScanKind`), nil when it isn't one.
    var scan: String?
    /// The films its versions are developed on, by stock id.
    var films: [String] = []
    var recipe: String?
    /// When its sidecar was last written.
    var editedAt: Date?
    /// Its versions as its sidecar holds them (none without a sidecar), so a folder opens without reading them again;
    /// nil when not known (an index made before them, a sidecar that couldn't be read).
    var variants: [IndexedVariant]?

    init(path: String) { self.path = path }

    /// The day it belongs to: its capture time, or its file's date without one.
    var day: Date? { captured ?? modified }

    mutating func adopt(facts: FrameFacts) {
        captured = facts.date; camera = facts.camera; lens = facts.lens
        iso = facts.iso; exposure = facts.exposure; aperture = facts.aperture; focalLength = facts.focalLength
        width = facts.pixels.map { Double($0.width) }; height = facts.pixels.map { Double($0.height) }
    }

    mutating func adopt(sidecar: PhotoSidecar?) {
        let summary = sidecar?.summary ?? LibrarySummary()
        adopt(summary: summary)
        variants = sidecar.map { sidecar in
            sidecar.variants.enumerated().map { index, variant in
                IndexedVariant(id: index == 0 ? "" : variant.id, summary: PhotoSidecar.summary(of: variant),
                               look: PhotoSidecar.look(of: variant.edits, defaultsVersion: sidecar.defaultsVersion))
            }
        } ?? []
        films = (sidecar?.developedFilms ?? []).sorted()
        let recipe = sidecar?.raw["variants"].array.first?["recipe"].string ?? ""
        self.recipe = recipe.isEmpty || summary.scan != .off ? nil : recipe
    }

    /// Takes the marks and words of `summary`; whether anything changed.
    @discardableResult mutating func adopt(summary: LibrarySummary) -> Bool {
        let before = self
        rating = summary.rating; flag = summary.flag?.rawValue; edited = summary.edited
        label = summary.words.label?.rawValue; keywords = summary.words.keywords
        title = summary.words.title; caption = summary.words.caption
        scan = summary.scan == .off ? nil : summary.scan.rawValue
        return self != before
    }
}

/// One version of a photograph as its sidecar holds it: what the film strip shows of it.
struct IndexedVariant: Codable, Equatable, Sendable {
    /// Empty for the photograph itself, the first version.
    var id = ""
    var rating = 0
    var flag: String?
    var edited = false
    var label: String?
    var keywords: [String] = []
    var title = ""
    var caption = ""
    /// Identifies its stored edits (`PhotoSidecar.look`).
    var look: String?
    /// A lab's scan (`ScanKind`), nil when it isn't one.
    var scan: String?

    init(id: String, summary: LibrarySummary, look: String?) {
        self.id = id; self.look = look
        rating = summary.rating; flag = summary.flag?.rawValue; edited = summary.edited
        label = summary.words.label?.rawValue; keywords = summary.words.keywords
        title = summary.words.title; caption = summary.words.caption
        scan = summary.scan == .off ? nil : summary.scan.rawValue
    }

    var summary: LibrarySummary {
        LibrarySummary(rating: rating, flag: flag.flatMap(PhotoSidecar.Flag.init(rawValue:)), edited: edited,
                       scan: scan.flatMap(ScanKind.init(rawValue:)) ?? .off, words: PhotoWords(label: label.flatMap(ColorLabel.init(rawValue:)), keywords: keywords, title: title, caption: caption))
    }
}

/// Every photograph of every Archive (those removed from the lab aside), indexed once and kept in the caches:
/// what All Photographs, Picks, By Date, the Smart Rolls and the search are drawn from. Read off the main thread;
/// a later reading lists the folders again and reads only the files that changed.
@MainActor @Observable final class CatalogIndex {
    nonisolated static let version = 2

    /// Moves when what the index knows changes.
    private(set) var generation = 0
    /// Reading files now (the first time, most of all).
    private(set) var building = false
    @ObservationIgnored private(set) var photos: [String: IndexedPhoto] = [:]
    /// The paths in their folders' order.
    @ObservationIgnored private(set) var order: [String] = []
    /// Has been read at least once, from the caches or the disk.
    @ObservationIgnored private(set) var ready = false
    /// The folders whose listing it holds (standardized paths): a folder that isn't here, it doesn't know.
    @ObservationIgnored private(set) var listed: Set<String> = []

    /// What a reading needs, asked of the lab when it starts: the folders, where sidecars are read, the import dates.
    struct Inputs: Sendable {
        var folders: [URL]
        var store: SidecarStore?
        var imported: [String: Date]
    }
    @ObservationIgnored var inputs: (() -> Inputs?)?
    /// Told after each reading that changed something.
    @ObservationIgnored var changed: (() -> Void)?

    @ObservationIgnored private var cacheURL: URL?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var waiting: Task<Void, Never>?
    /// The cache still being read, past the moment the window waited for it.
    @ObservationIgnored private var reading: Task<Void, Never>?
    @ObservationIgnored private var again = false
    /// What the next reading lists: every folder, or only these (the open folder's, after marks given on screen).
    @ObservationIgnored private var wantsAll = false
    @ObservationIgnored private var wanted: Set<String> = []
    @ObservationIgnored private var importDates: [String: Date] = [:]

    /// The cache of a catalogue: in the app's caches, named after the catalogue's folder.
    nonisolated static func cacheFile(forCatalog directory: URL) -> URL {
        let name = SHA256.hash(data: Data(directory.labStandardized.path.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        return AppDataLocations.cachesDirectory.appendingPathComponent("Catalog Index", isDirectory: true).appendingPathComponent(name + ".json")
    }

    /// How long opening a catalogue waits for its cache: what it held shows in the same frame, but a very large one
    /// never holds the window up.
    nonisolated static let patience: TimeInterval = 0.25

    private struct CacheFile: Codable, Sendable {
        var version: Int
        var photos: [IndexedPhoto]
        /// The folders listed; missing in a cache written before them.
        var folders: [String]?
    }

    /// Another catalogue: its cache is read now (what it held shows at once), the disk after.
    func open(catalog directory: URL, cache: Bool = true, patience: TimeInterval = patience) {
        task?.cancel(); task = nil; waiting?.cancel(); waiting = nil; reading?.cancel(); reading = nil; again = false
        cacheURL = cache ? Self.cacheFile(forCatalog: directory) : nil
        photos = [:]; order = []; listed = []; ready = false; wantsAll = false; wanted = []
        if let cacheURL {
            let read = CacheRead(cacheURL)
            if read.wait(patience) { adopt(read.file) } else {
                reading = Task { [weak self] in
                    let file = await read.finished()
                    guard let self, !Task.isCancelled else { return }
                    self.reading = nil
                    self.adopt(file)
                    self.generation += 1
                    self.changed?()
                    // What was asked meanwhile, now that it knows which files haven't changed.
                    if self.again { self.again = false; self.refreshNow() }
                }
            }
        }
        generation += 1
    }

    private func adopt(_ file: CacheFile?) {
        guard let file else { return }
        for var photo in file.photos {
            // A cache from before a scan was kept beside its versions.
            if photo.scan == nil { photo.scan = photo.variants?.first?.scan }
            photos[photo.path] = photo
        }
        order = file.photos.map(\.path)
        listed = Set(file.folders ?? [])
        ready = true
    }

    /// A cache read off the main thread, which may wait for it a moment.
    private final class CacheRead: @unchecked Sendable {
        private let group = DispatchGroup()
        /// Read once `group` is done; nil without a cache of this version.
        private(set) var file: CacheFile?

        init(_ url: URL) {
            DispatchQueue.global(qos: .userInitiated).async(group: group) {
                guard let data = try? Data(contentsOf: url), let file = try? JSONDecoder().decode(CacheFile.self, from: data),
                      file.version == CatalogIndex.version else { return }
                self.file = file
            }
        }

        func wait(_ patience: TimeInterval) -> Bool { group.wait(timeout: .now() + patience) == .success }
        func finished() async -> CacheFile? {
            await withCheckedContinuation { done in group.notify(queue: .global(qos: .userInitiated)) { done.resume() } }
            return file
        }
    }

    /// Reads the folders again in a moment; asked again meanwhile, it waits a little more.
    func refresh(after delay: Duration = .milliseconds(800)) {
        wantsAll = true
        schedule(after: delay)
    }

    /// Lists only `folders` again in a moment (those of the catalogue; the others aren't indexed), as after marks
    /// given on screen: their sidecars changed, not the catalogue's other folders.
    func refresh(folders: [URL], after delay: Duration) {
        guard !folders.isEmpty else { return }
        wanted.formUnion(folders.map { $0.labStandardized.path })
        schedule(after: delay)
    }

    private func schedule(after delay: Duration) {
        waiting?.cancel()
        waiting = Task { [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled else { return }
            self?.refreshNow()
        }
    }

    /// Reads the folders again now (only what changed is read); a reading under way is followed by another.
    func refreshNow() {
        guard task == nil, reading == nil else { again = true; return }
        guard let inputs = inputs?() else { return }
        // Asked for every folder, or none in particular (the first reading): all of them.
        let all = wantsAll || wanted.isEmpty || !ready
        let only = wanted
        wantsAll = false; wanted = []
        let folders = all ? inputs.folders : inputs.folders.filter { only.contains($0.labStandardized.path) }
        // Every Archive gone: the index empties. Only some asked, none of them the catalogue's: nothing to read.
        guard all || !folders.isEmpty else { return }
        building = true
        let old = photos, cacheURL = cacheURL
        importDates = inputs.imported
        task = Task { [weak self] in
            let built = await Task.detached(priority: .utility) {
                Self.build(folders: folders, old: old, store: inputs.store)
            }.value
            guard let self else { return }
            self.task = nil
            if let built, !Task.isCancelled {
                let merged = all ? built : Self.merge(built, into: (self.photos, self.order, self.listed), folders: Set(folders.map { $0.labStandardized.path }))
                if merged.photos != self.photos || merged.order != self.order || merged.listed != self.listed {
                    self.photos = merged.photos
                    self.order = merged.order
                    self.listed = merged.listed
                    self.generation += 1
                    self.changed?()
                    if let cacheURL {
                        let file = CacheFile(version: Self.version, photos: merged.order.compactMap { merged.photos[$0] }, folders: merged.listed.sorted())
                        Task.detached(priority: .background) {
                            try? FileManager.default.createDirectory(at: cacheURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                            try? JSONEncoder().encode(file).write(to: cacheURL, options: .atomic)
                        }
                    }
                }
                self.ready = true
            }
            self.building = false
            if self.again { self.again = false; self.refreshNow() }
        }
    }

    typealias Built = (photos: [String: IndexedPhoto], order: [String], listed: Set<String>)

    /// A reading of some `folders` put in place of what the index held of them; the other folders stay as they were.
    nonisolated static func merge(_ built: Built, into current: Built, folders: Set<String>) -> Built {
        func folder(_ path: String) -> String { (path as NSString).deletingLastPathComponent }
        var photos = current.photos, order: [String] = []
        let fresh = Dictionary(grouping: built.order, by: folder)
        var done: Set<String> = []
        for path in current.order {
            let parent = folder(path)
            guard folders.contains(parent) else { order.append(path); continue }
            photos[path] = nil
            // The folder's photographs, as now listed, where its first one was.
            if done.insert(parent).inserted { order += fresh[parent] ?? [] }
        }
        for parent in folders where !done.contains(parent) { order += fresh[parent] ?? [] }
        for path in built.order { photos[path] = built.photos[path] }
        let listed = current.listed.subtracting(folders).union(built.listed)
        return (photos, order, listed)
    }

    /// The versions of `photo` as the index knows them, when the sidecar the listing shows (`sidecar`, nil without
    /// one) is the one it read: a folder opens with them without reading the sidecars again. Nil when it doesn't know.
    func reads(for photo: URL, sidecar: PhotoFile?) -> [LibraryItemRead]? {
        guard ready, let known = photos[photo.labStandardized.path], let variants = known.variants,
              known.sidecarStamp == Self.stamp(of: sidecar) else { return nil }
        guard !variants.isEmpty else { return [LibraryItemRead(item: photo)] }
        return variants.enumerated().map { index, variant in
            LibraryItemRead(item: index == 0 ? photo : photo.variant(variant.id), summary: variant.summary, look: variant.look)
        }
    }

    /// The shape of `file` (width ÷ height, upright) when the index read the file as it is now.
    func ratio(of file: PhotoFile) -> CGFloat? {
        guard ready, let known = photos[file.url.photoFile.labStandardized.path], known.size == file.cacheSize, known.modified == file.cacheModified,
              let width = known.width, let height = known.height, width > 0, height > 0 else { return nil }
        return CGFloat(width / height)
    }

    /// A sidecar file's stamp as the index keeps it: its date and size; empty without one.
    nonisolated static func stamp(of sidecar: PhotoFile?) -> String {
        sidecar.map { "\($0.modified?.timeIntervalSince1970 ?? 0)|\($0.size ?? 0)" } ?? ""
    }

    /// The marks on screen, laid over what the index read: a pick shows in Picks at once. The photographs whose
    /// marks changed.
    @discardableResult func adopt(_ summaries: [URL: LibrarySummary]) -> [URL] {
        var changed: [URL] = []
        for (item, summary) in summaries where item.variantID == nil && summary.problem == nil {
            let path = item.labStandardized.path
            guard var photo = photos[path], photo.adopt(summary: summary) else { continue }
            photos[path] = photo
            changed.append(item)
        }
        if !changed.isEmpty { generation += 1 }
        return changed
    }

    /// What each of `folders` holds, it and the folders under it, counted from the index without reading the disk:
    /// only the folders it has listed are answered (`CatalogStore.countAll`).
    nonisolated static func stats(of folders: [String], photos: [String: IndexedPhoto], order: [String], listed: Set<String>) -> [String: FolderStats] {
        // The index's folders in its order, each with its photographs.
        var inFolder: [String: [String]] = [:], sequence: [String] = []
        for path in order {
            let parent = (path as NSString).deletingLastPathComponent
            if inFolder[parent] == nil { sequence.append(parent) }
            inFolder[parent, default: []].append(path)
        }
        var counted: [String: FolderStats] = [:]
        for folder in folders where counted[folder] == nil {
            let below = folder + "/"
            let parts = sequence.filter { $0 == folder || $0.hasPrefix(below) }
            guard listed.contains(folder) || listed.contains(where: { $0.hasPrefix(below) }) else { continue }
            var stats = FolderStats()
            // The folder's own photographs first, then those under it.
            for part in parts.filter({ $0 == folder }) + parts.filter({ $0 != folder }) {
                let prefix = part == folder ? "" : String(part.dropFirst(below.count)) + "/"
                for path in inFolder[part] ?? [] {
                    guard let photo = photos[path] else { continue }
                    stats.total += 1
                    stats.names.append(prefix + (path as NSString).lastPathComponent)
                    if photo.flag == PhotoSidecar.Flag.pick.rawValue { stats.picks += 1 }
                    if photo.flag == PhotoSidecar.Flag.reject.rawValue { stats.rejects += 1 }
                    if photo.edited { stats.edited += 1 }
                    for film in Set(photo.films) { stats.films[film, default: 0] += 1 }
                    for word in photo.keywords { stats.keywords[word, default: 0] += 1 }
                }
            }
            counted[folder] = stats
        }
        return counted
    }

    /// One photograph put in by hand, as a reading would (the tests).
    func insert(_ photo: IndexedPhoto) {
        if photos[photo.path] == nil { order.append(photo.path) }
        photos[photo.path] = photo
        ready = true
        generation += 1
    }

    /// When the photograph was imported, if the import's ledger knows.
    func imported(_ path: String) -> Date? { importDates[path] }

    // MARK: Reading

    /// The index of `folders`' photographs: those of `old` whose files haven't changed are kept as they are, the
    /// others read (their facts, their sidecars), several at once. Nil when cancelled.
    nonisolated static func build(folders: [URL], old: [String: IndexedPhoto], store: SidecarStore?) -> Built? {
        var photos: [String: IndexedPhoto] = [:], order: [String] = [], listed: Set<String> = []
        struct Work { var path: String; var url: URL; var facts: Bool; var sidecar: Bool; var inside: Bool; var written: Date? }
        var work: [Work] = []
        for folder in folders {
            if Task.isCancelled { return nil }
            guard let listing = try? PhotoFolder.listing(in: folder) else { continue }
            listed.insert(folder.labStandardized.path)
            for file in listing.photos {
                let path = file.url.labStandardized.path
                guard photos[path] == nil else { continue }
                let sidecar = listing.sidecars[PhotoFolder.sidecarKey(file.url)]
                let stamp = Self.stamp(of: sidecar)
                var photo = old[path] ?? IndexedPhoto(path: path)
                let known = old[path] != nil
                let size = file.cacheSize, modified = file.cacheModified
                let facts = !known || photo.size != size || photo.modified != modified
                // An entry from before the versions were kept reads its sidecar once more.
                var marks = !known || photo.sidecarStamp != stamp || photo.variants == nil
                photo.size = size; photo.modified = modified; photo.sidecarStamp = stamp
                // No sidecar and nothing waiting to be written: nothing to read.
                if marks, sidecar == nil, store?.isPending(file.url) != true { photo.adopt(sidecar: nil); marks = false }
                // A DNG keeping its sidecar inside it: its date is known once it's read (below).
                let inside = sidecar?.url == file.url
                if !inside { photo.editedAt = sidecar?.modified }
                photos[path] = photo
                order.append(path)
                if facts || marks { work.append(Work(path: path, url: file.url, facts: facts, sidecar: marks, inside: inside, written: file.modified)) }
            }
        }
        guard !work.isEmpty else { return (photos, order, listed) }
        let results = Results(count: work.count)
        let jobs = work, listedPhotos = photos
        DispatchQueue.concurrentPerform(iterations: max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))) { lane in
            var index = lane
            let lanes = max(1, min(8, ProcessInfo.processInfo.activeProcessorCount))
            while index < jobs.count {
                if Task.isCancelled { return }
                let item = jobs[index]
                var photo = listedPhotos[item.path]!
                if item.facts { photo.adopt(facts: FrameFacts.read(item.url)) }
                if item.sidecar {
                    var sidecar: PhotoSidecar?, readable = true
                    do {
                        if let store { sidecar = try store.read(photo: item.url) }
                        else { sidecar = try SidecarStore.readRaw(photo: item.url).map { try PhotoSidecar(raw: $0) } }
                    } catch { readable = false }
                    photo.adopt(sidecar: sidecar)
                    // Not known: the film strip reads it itself, and says what's wrong with it.
                    if !readable { photo.variants = nil }
                    // A DNG keeping its sidecar inside: its file's date is when it was last written, if it holds one.
                    if item.inside { photo.editedAt = sidecar == nil ? nil : item.written }
                }
                results.set(index, photo)
                index += lanes
            }
        }
        if Task.isCancelled { return nil }
        for (index, item) in work.enumerated() { if let read = results.get(index) { photos[item.path] = read } }
        return (photos, order, listed)
    }

    private final class Results: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [IndexedPhoto?]
        init(count: Int) { list = Array(repeating: nil, count: count) }
        func set(_ index: Int, _ photo: IndexedPhoto) { lock.lock(); list[index] = photo; lock.unlock() }
        func get(_ index: Int) -> IndexedPhoto? { lock.lock(); defer { lock.unlock() }; return list[index] }
    }
}

/// The photographs the last import brought in, in the catalogue's folder (`last-import.json`, top-level key
/// `qlick`): what Last Import shows. Written at the end of each import, copied or left in place.
enum LastImportFile {
    static let fileName = "last-import.json"
    static let schema = 1

    struct Content: Codable, Equatable {
        var schema = LastImportFile.schema
        var date: Date
        var photos: [String]
    }
    private struct File: Codable { var qlick: Content }

    static func url(inCatalog directory: URL) -> URL { directory.appendingPathComponent(fileName) }

    static func read(inCatalog directory: URL) -> Content? {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let data = try? Data(contentsOf: url(inCatalog: directory)), let file = try? decoder.decode(File.self, from: data),
              file.qlick.schema <= schema else { return nil }
        return file.qlick
    }

    static func write(_ photos: [URL], inCatalog directory: URL, date: Date = Date()) {
        guard !photos.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var seen: Set<String> = []
        let paths = photos.map { $0.photoFile.labStandardized.path }.filter { seen.insert($0).inserted }
        let content = Content(date: date, photos: paths)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? encoder.encode(File(qlick: content)).write(to: url(inCatalog: directory), options: .atomic)
    }
}
