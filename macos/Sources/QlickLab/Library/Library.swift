import CryptoKit
import Foundation
import Observation

// The opened photograph's folder is the library: its photographs, and the
// ratings and flags in their sidecars (`Sidecar.swift`). There is no catalog.

/// A duplicate (a sidecar's second or later variant) is a library item of its
/// own, addressed as its photograph's URL with the variant in the fragment:
/// `IMG_0412.CR3#variant=a1b2c3d4`. The first variant is the plain URL.
/// File access always goes through `photoFile`.
extension URL {
    private static let variantPrefix = "variant="

    func variant(_ id: String) -> URL {
        var components = URLComponents(url: photoFile, resolvingAgainstBaseURL: false)
        components?.fragment = Self.variantPrefix + id
        return components?.url ?? self
    }

    /// The duplicate's variant id; nil for a photograph itself.
    var variantID: String? {
        guard let fragment, fragment.hasPrefix(Self.variantPrefix) else { return nil }
        return String(fragment.dropFirst(Self.variantPrefix.count))
    }

    /// The photograph's own file.
    var photoFile: URL {
        guard fragment != nil, var components = URLComponents(url: self, resolvingAgainstBaseURL: false) else { return self }
        components.fragment = nil
        return components.url ?? self
    }
}

/// What the film strip shows of a photograph or duplicate: its variant's
/// rating and flag, and whether it has edits.
struct LibrarySummary: Equatable, Sendable {
    /// As drawn with the pencil's marks hidden (View › Pencil Marks): no ring, no cross.
    var unmarked: LibrarySummary { var summary = self; summary.flag = nil; return summary }
    var rating = 0
    var flag: PhotoSidecar.Flag?
    var edited = false
    /// A lab's scan, as declared.
    var scan = ScanKind.off
    /// Why its sidecar isn't used (unreadable, from a newer version).
    var problem: String?
    /// Its colour label, keywords, title and caption.
    var words = PhotoWords()
    var label: ColorLabel? {
        get { words.label }
        set { words.label = newValue }
    }
}

extension PhotoSidecar {
    var summary: LibrarySummary { variants.first.map(Self.summary(of:)) ?? LibrarySummary() }

    static func summary(of variant: Variant) -> LibrarySummary {
        LibrarySummary(rating: variant.rating, flag: variant.flag, edited: variant.edits.map(edited(in:)) ?? false,
                       scan: scan(in: variant.edits), words: variant.words)
    }

    /// Each library item of the photograph: itself (the first variant) and its duplicates.
    func items(of photo: URL) -> [LibraryItemRead] {
        guard !variants.isEmpty else { return [LibraryItemRead(item: photo)] }
        return variants.enumerated().map { index, variant in
            LibraryItemRead(item: index == 0 ? photo : photo.variant(variant.id), summary: Self.summary(of: variant),
                            look: Self.look(of: variant.edits, defaultsVersion: defaultsVersion))
        }
    }

    /// Whether stored edits change anything: a scan only declared one is the lab's own picture still.
    static func edited(in edits: JSONValue) -> Bool {
        scan(in: edits) == .off || edits["crop"] != .null || edits["border"] != .null || ScanKind.touched(edits["params"])
    }

    /// What stored edits declare the photograph as.
    static func scan(in edits: JSONValue?) -> ScanKind { edits.flatMap { ScanKind(rawValue: $0["params"][ScanKind.path].string) } ?? .off }

    /// The films its versions are developed on, by stock id: none for a lab's scan.
    var developedFilms: Set<String> {
        Set(variants.compactMap { Self.scan(in: $0.edits) == .off ? $0.edits?["film"].string : nil }.filter { !$0.isEmpty })
    }

    /// Identifies how stored edits develop: a hash of them and the table
    /// they're stored against. Nil without edits.
    static func look(of edits: JSONValue?, defaultsVersion: Int) -> String? {
        guard let edits else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(JSONValue.object(["edits": edits, "defaultsVersion": .number(Double(defaultsVersion))])) else { return nil }
        return SHA256.hash(data: data).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// One library item as its sidecar was read.
struct LibraryItemRead: Sendable {
    var item: URL
    var summary = LibrarySummary()
    var look: String?
}

/// Which photographs the film strip shows. Remembered for the app, not per
/// folder.
struct LibraryFilter: Codable, Equatable, Sendable {
    enum Rating: Codable, Hashable, Sendable {
        case any
        /// At least this many stars, 1 to 5.
        case atLeast(Int)
        case unrated
        /// At most this many stars (≤); and exactly this many.
        case atMost(Int)
        case exactly(Int)
    }
    enum Flag: String, Codable, CaseIterable, Sendable { case pick, unflagged, reject }

    var rating: Rating = .any
    /// The flags shown; empty shows every one.
    var flags: Set<Flag> = []
    var editedOnly = false
    /// The colour labels shown (and those without one, with `unlabelled`); none chosen shows every one.
    var labels: Set<ColorLabel> = []
    var unlabelled = false
    /// Only the photographs with this keyword.
    var keyword: String?
    /// The search over the sheet (`PhotoQuery`: words and fields such as `iso:>800`).
    var search = ""
    /// The period they were taken in: `2026`, `2026-09`, `2026-09-19`, or `last:30` (days).
    var period: String?
    /// Only the photographs of this film (loaded or developed on), camera or lens, as their files and cards
    /// name them.
    var film: String?
    var camera: String?
    var lens: String?
    /// Only a lab's scans, RAW files or other pictures (`PhotoField.source`'s choices).
    var source: String?

    var active: Bool { self != LibraryFilter() }

    init(rating: Rating = .any, flags: Set<Flag> = [], editedOnly: Bool = false, labels: Set<ColorLabel> = [], unlabelled: Bool = false,
         keyword: String? = nil, search: String = "", period: String? = nil, film: String? = nil, camera: String? = nil, lens: String? = nil, source: String? = nil) {
        self.rating = rating; self.flags = flags; self.editedOnly = editedOnly
        self.labels = labels; self.unlabelled = unlabelled; self.keyword = keyword
        self.search = search; self.period = period; self.film = film; self.camera = camera; self.lens = lens; self.source = source
    }

    private enum CodingKeys: String, CodingKey { case rating, flags, editedOnly, labels, unlabelled, keyword, search, period, film, camera, lens, source }

    /// A filter saved before the labels and keywords reads as it was.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        rating = try container.decodeIfPresent(Rating.self, forKey: .rating) ?? .any
        flags = try container.decodeIfPresent(Set<Flag>.self, forKey: .flags) ?? []
        editedOnly = try container.decodeIfPresent(Bool.self, forKey: .editedOnly) ?? false
        labels = try container.decodeIfPresent(Set<ColorLabel>.self, forKey: .labels) ?? []
        unlabelled = try container.decodeIfPresent(Bool.self, forKey: .unlabelled) ?? false
        keyword = try container.decodeIfPresent(String.self, forKey: .keyword)
        search = try container.decodeIfPresent(String.self, forKey: .search) ?? ""
        period = try container.decodeIfPresent(String.self, forKey: .period)
        film = try container.decodeIfPresent(String.self, forKey: .film)
        camera = try container.decodeIfPresent(String.self, forKey: .camera)
        lens = try container.decodeIfPresent(String.self, forKey: .lens)
        source = try container.decodeIfPresent(String.self, forKey: .source)
    }

    /// What the filter asks of more than the marks (the search, the period, film, camera, lens), as rules
    /// over each photograph's record (`PhotoRecord`); empty when it asks nothing of them.
    var recordRules: RuleGroup {
        var group = PhotoQuery.parse(search, label: LabState.labelWord)
        if let period {
            if period.hasPrefix("last:") { group.rules.append(SmartRule(field: .captureDate, op: .inLast, value: String(period.dropFirst(5)))) }
            else { group.rules.append(SmartRule(field: .captureDate, op: .is, value: period)) }
        }
        if let film { group.rules.append(SmartRule(field: .film, op: .is, value: film)) }
        if let camera { group.rules.append(SmartRule(field: .camera, op: .is, value: camera)) }
        if let lens { group.rules.append(SmartRule(field: .lens, op: .is, value: lens)) }
        if let source { group.rules.append(SmartRule(field: .source, op: .is, value: source)) }
        return group
    }

    /// The filter as a Smart Roll's rules: the marks, then the rest (`recordRules`).
    var asRules: RuleGroup {
        var group = recordRules
        var marks: [SmartRule] = []
        switch rating {
        case .any: break
        case .atLeast(let stars): marks.append(SmartRule(field: .rating, op: .atLeast, value: "\(stars)"))
        case .unrated: marks.append(SmartRule(field: .rating, op: .is, value: "0"))
        case .atMost(let stars): marks.append(SmartRule(field: .rating, op: .atMost, value: "\(stars)"))
        case .exactly(let stars): marks.append(SmartRule(field: .rating, op: .is, value: "\(stars)"))
        }
        let flagRules = flags.sorted { $0.rawValue < $1.rawValue }.map { flag in
            SmartRule(field: .flag, op: .is, value: flag == .unflagged ? "none" : flag.rawValue)
        }
        if flagRules.count == 1 { marks += flagRules } else if !flagRules.isEmpty { group.groups.insert(RuleGroup(match: .any, rules: flagRules), at: 0) }
        var labelRules = labels.sorted { $0.rank < $1.rank }.map { SmartRule(field: .label, op: .is, value: $0.rawValue) }
        if unlabelled { labelRules.append(SmartRule(field: .label, op: .is, value: "none")) }
        if labelRules.count == 1 { marks += labelRules } else if !labelRules.isEmpty { group.groups.insert(RuleGroup(match: .any, rules: labelRules), at: 0) }
        if let keyword { marks.append(SmartRule(field: .keyword, op: .is, value: keyword)) }
        if editedOnly { marks.append(SmartRule(field: .developed, op: .is, value: "yes")) }
        group.rules = marks + group.rules
        return group
    }

    func includes(_ summary: LibrarySummary) -> Bool {
        switch rating {
        case .any: break
        case .atLeast(let stars): if summary.rating < stars { return false }
        case .unrated: if summary.rating != 0 { return false }
        case .atMost(let stars): if summary.rating > stars { return false }
        case .exactly(let stars): if summary.rating != stars { return false }
        }
        if !flags.isEmpty {
            let flag: Flag = switch summary.flag { case .pick: .pick; case .reject: .reject; case nil: .unflagged }
            if !flags.contains(flag) { return false }
        }
        if !labels.isEmpty || unlabelled {
            if let label = summary.label { if !labels.contains(label) { return false } } else if !unlabelled { return false }
        }
        if let keyword, !summary.words.has(keyword: keyword) { return false }
        return !editedOnly || summary.edited
    }

    static let defaultsKey = "libraryFilter"

    static func load(_ defaults: UserDefaults = .standard) -> LibraryFilter {
        defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode(LibraryFilter.self, from: $0) } ?? LibraryFilter()
    }

    func save(_ defaults: UserDefaults = .standard) {
        if active, let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.defaultsKey) }
        else { defaults.removeObject(forKey: Self.defaultsKey) }
    }
}

/// The open folder's photographs and their ratings. The listing comes first
/// and the sidecars are read after it, off the main actor, so thumbnails
/// never wait for them; only an active filter does. Later listings re-read
/// only the sidecars whose modification date or size changed.
@MainActor @Observable final class PhotoLibrary {
    private(set) var directory: URL?
    private(set) var files: [PhotoFile] = []
    /// Each photograph's duplicates, by variant id, in the sidecar's order.
    private(set) var duplicates: [URL: [String]] = [:]
    private(set) var loading = false
    private(set) var failed = false
    /// Every sidecar of the listing has been read.
    private(set) var summariesLoaded = false
    private(set) var summaries: [URL: LibrarySummary] = [:]
    /// Each edited item's look (`PhotoSidecar.look`), which names its
    /// edited thumbnail.
    private(set) var looks: [URL: String] = [:]
    /// Ratings and edits can't be saved in the folder (a locked card, a
    /// read-only share).
    private(set) var readOnly = false
    var filter: LibraryFilter {
        didSet { if filter != oldValue { filter.save(defaults); filterChanged?() } }
    }
    /// Library › Filter › Hide JPEGs with a RAW: a JPEG beside a RAW of the same name (shot RAW+JPEG) isn't shown.
    var hidesRawJPEGs: Bool {
        didSet { if hidesRawJPEGs != oldValue { defaults.set(hidesRawJPEGs, forKey: Self.hidesRawJPEGsKey); filterChanged?() } }
    }
    static let hidesRawJPEGsKey = "hideJPEGsWithRaw"

    /// Where sidecars are read, pending writes included; nil with sidecars off.
    var store: SidecarStore? {
        didSet {
            guard store !== oldValue else { return }
            summaries = [:]; looks = [:]; sidecarFiles = [:]; summariesLoaded = false
            refreshNow()
        }
    }
    /// Told of each photograph whose sidecar changed on disk since it was
    /// last read here.
    @ObservationIgnored var sidecarChanged: ((URL) -> Void)?
    /// Told when the filter changes, so the selection can follow it.
    @ObservationIgnored var filterChanged: (() -> Void)?
    /// Told when items' stored edits changed, items came, or their sidecars
    /// were first read, so their thumbnails follow: an item without edits
    /// gets one once it's known to have none.
    @ObservationIgnored var looksChanged: (() -> Void)?

    @ObservationIgnored private let defaults: UserDefaults
    /// Each photograph's sidecar file as last read; nil, it had none.
    @ObservationIgnored private var sidecarFiles: [URL: PhotoFile?] = [:]
    /// Counts the app's own changes to a summary, so a read that started
    /// before one doesn't undo it.
    @ObservationIgnored private var revisions: [URL: Int] = [:]
    @ObservationIgnored private var rescans: [UUID: AsyncStream<Void>.Continuation] = [:]
    /// Photographs being deleted: never listed, even while their files are
    /// still on their way to the Trash.
    @ObservationIgnored private var hidden: Set<URL> = []

    init(store: SidecarStore? = nil, defaults: UserDefaults = .standard) {
        self.store = store
        self.defaults = defaults
        filter = LibraryFilter.load(defaults)
        hidesRawJPEGs = defaults.bool(forKey: Self.hidesRawJPEGsKey)
    }

    /// Whether `photo`'s sidecar has been read: until then its summary says nothing of it.
    func knows(_ photo: URL) -> Bool { summaries[photo] != nil }
    func summary(for photo: URL) -> LibrarySummary { summaries[photo] ?? LibrarySummary() }

    /// The photographs, each followed by its duplicates.
    var items: [PhotoFile] {
        guard !duplicates.isEmpty else { return files }
        var items: [PhotoFile] = []
        items.reserveCapacity(files.count + duplicates.count)
        for file in files {
            items.append(file)
            for (index, id) in (duplicates[file.url] ?? []).enumerated() { items.append(file.duplicate(id, number: index + 2)) }
        }
        return items
    }

    /// The item's name: `IMG_0412.CR3`, or `IMG_0412.CR3 (2)` for its first duplicate.
    func name(of item: URL) -> String {
        let name = item.lastPathComponent
        guard let id = item.variantID, let index = duplicates[item.photoFile]?.firstIndex(of: id) else { return name }
        return "\(name) (\(index + 2))"
    }

    /// Reads `photo`'s sidecar again now, pending writes included: after the
    /// app changed it in ways the summaries can't follow (duplicates, edits).
    /// The photographs' sidecars as they now are, already read (by whoever changed them): one change
    /// for all of them, without reading the disk here.
    func update(_ reads: [URL: [LibraryItemRead]]) {
        guard !reads.isEmpty else { return }
        var updated = summaries
        let before = looks
        for (photo, read) in reads {
            apply(read, for: photo, to: &updated)
            for item in read.map(\.item) { revisions[item, default: 0] += 1 }
        }
        if updated != summaries { summaries = updated }
        if looks != before { looksChanged?() }
    }

    /// The sidecars of photographs it hadn't read yet; what it learnt meanwhile stays.
    func learn(_ reads: [URL: [LibraryItemRead]]) { update(reads.filter { !knows($0.key) }) }

    /// `reload` for several photographs, with one change at the end: a preset on thousands of frames
    /// doesn't recount the whole folder for each one.
    func reload(_ photos: [URL]) {
        let callback = looksChanged
        looksChanged = nil
        let before = looks
        for photo in photos { reload(photo) }
        looksChanged = callback
        if looks != before { looksChanged?() }
    }

    func reload(_ photo: URL) {
        guard let store else { return }
        let read: [LibraryItemRead]
        do { read = try store.read(photo: photo)?.items(of: photo) ?? [LibraryItemRead(item: photo)] }
        catch let problem as PhotoSidecar.Problem { read = [LibraryItemRead(item: photo, summary: LibrarySummary(problem: problem.message(for: photo)))] }
        catch { read = [LibraryItemRead(item: photo, summary: LibrarySummary(problem: error.localizedDescription))] }
        var updated = summaries
        let before = looks
        apply(read, for: photo, to: &updated)
        for item in read.map(\.item) { revisions[item, default: 0] += 1 }
        if updated != summaries { summaries = updated }
        if looks != before { looksChanged?() }
    }

    /// Sets the summaries and duplicates of `photo` from its sidecar as read.
    private func apply(_ read: [LibraryItemRead], for photo: URL, to summaries: inout [URL: LibrarySummary]) {
        let ids = read.compactMap { $0.item.variantID }
        for gone in duplicates[photo] ?? [] where !ids.contains(gone) {
            summaries[photo.variant(gone)] = nil
            if looks[photo.variant(gone)] != nil { looks[photo.variant(gone)] = nil }
        }
        if (duplicates[photo] ?? []) != ids { duplicates[photo] = ids.isEmpty ? nil : ids }
        for read in read {
            summaries[read.item] = read.summary
            if looks[read.item] != read.look { looks[read.item] = read.look }
        }
    }

    /// The app's own change, shown at once; the sidecar is written separately.
    func set(_ summary: LibrarySummary, for photo: URL) {
        revisions[photo, default: 0] += 1
        if summaries[photo] != summary { summaries[photo] = summary }
    }

    /// What the opened photograph's sidecar held, unless a summary is known
    /// already (one that couldn't be saved, say).
    func opened(_ photo: URL, summary: LibrarySummary) {
        if summaries[photo] == nil { summaries[photo] = summary }
    }

    /// Stops listing `photos`, with their duplicates, before their files go.
    func remove(_ photos: [URL]) {
        guard !photos.isEmpty else { return }
        hidden.formUnion(photos)
        let gone = Set(photos)
        files.removeAll { gone.contains($0.url) }
        for photo in photos {
            for id in duplicates[photo] ?? [] { summaries[photo.variant(id)] = nil; looks[photo.variant(id)] = nil }
            duplicates[photo] = nil; summaries[photo] = nil; looks[photo] = nil; sidecarFiles[photo] = nil
        }
    }

    /// Lists `photos` again if they're there: once their files have gone,
    /// or come back.
    func unhide(_ photos: [URL]) {
        hidden.subtract(photos)
        refreshNow()
    }

    /// The photographs the strip and grid show: those the filter lets
    /// through, and always `current`, so a filter chosen while it's open
    /// never hides it. A rating or flag that leaves it out moves on to the
    /// next instead (`EditorModel.changeLibrary`).
    func shown(current: URL?) -> [PhotoFile] {
        var items = items
        if hidesRawJPEGs { items = Self.withoutRawJPEGs(items, keeping: current) }
        guard filter.active else { return items }
        // The search, the period, film, camera and lens ask the photograph's record (`LabState.record`).
        let rules = filter.recordRules
        let records = rules.isEmpty ? nil : recordFilter
        return items.filter { item in
            item.url == current || (filter.includes(summary(for: item.url)) && (records?(item.url, rules) ?? true))
        }
    }

    /// `items` without the JPEGs that have a RAW of the same name in the same folder, but `current`.
    nonisolated static func withoutRawJPEGs(_ items: [PhotoFile], keeping current: URL? = nil) -> [PhotoFile] {
        func stem(_ url: URL) -> String { url.photoFile.deletingPathExtension().path.lowercased() }
        let raws = Set(items.lazy.filter { EditorModel.rawExtensions.contains($0.url.photoFile.pathExtension.lowercased()) }.map { stem($0.url) })
        guard !raws.isEmpty else { return items }
        return items.filter { item in
            item.url == current || !["jpg", "jpeg"].contains(item.url.photoFile.pathExtension.lowercased()) || !raws.contains(stem(item.url))
        }
    }

    /// Whether a photograph meets rules over its record (its file's facts, its folder's card…).
    @ObservationIgnored var recordFilter: ((URL, RuleGroup) -> Bool)?

    /// What the lab already knows of a photograph's sidecar (the catalogue's index, `CatalogIndex.reads`), given the
    /// sidecar file the listing shows: nil when it doesn't know that file as it is now. On a network share each
    /// sidecar read is a round trip; a folder whose sidecars haven't changed opens without them.
    @ObservationIgnored var knownSidecar: ((URL, PhotoFile?) -> [LibraryItemRead]?)?

    /// An active filter is waiting for sidecars still being read.
    var filtering: Bool { filter.active && (loading || !summariesLoaded) }

    /// What the sheet says when the listing couldn't be read: the disk away, by name, or the folder.
    var unreadable: String {
        guard let directory else { return "This folder couldn’t be read." }
        if let away = PhotoFolder.folders(of: directory).first(where: { VolumeReach.offline($0.path) }) {
            return "“\(VolumeReach.volumeName(of: away.path))” \(VolumeReach.isSilent(away.path) ? "isn’t answering" : "isn’t connected"). Its photographs show when it’s back."
        }
        return PhotoFolder.isList(directory) ? "These photographs couldn’t be read." : "This folder couldn’t be read."
    }

    /// No folder open any more (its Archive was removed from the catalogue).
    func close() {
        directory = nil
        files = []; sidecarFiles = [:]; duplicates = [:]; summaries = [:]; looks = [:]
        summariesLoaded = false; failed = false; loading = false
    }

    /// Lists the folder again, such as when the window becomes key: file
    /// events on network shares get lost.
    func refreshNow() {
        for rescan in rescans.values { rescan.yield(()) }
    }

    /// Lists `directory` and keeps the listing current until cancelled.
    func watch(_ directory: URL) async {
        if self.directory != directory {
            self.directory = directory
            files = []; sidecarFiles = [:]; summariesLoaded = false; failed = false
            duplicates = [:]
            // The open photograph's summary stays.
            summaries = summaries.filter { $0.key.photoFile.deletingLastPathComponent().path == directory.path }
            looks = looks.filter { $0.key.photoFile.deletingLastPathComponent().path == directory.path }
        }
        loading = files.isEmpty
        let id = UUID()
        let (requests, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        rescans[id] = continuation
        // Armed before the first listing, so arrivals during it aren't missed.
        // A list (a whole Archive, a Box) follows each of its folders.
        // A folder on a disk that doesn't answer isn't followed (`VolumeReach`).
        // Made off the main thread: a stream asks the disk for each folder's real path.
        let folders = PhotoFolder.folders(of: directory)
        let watchers = await Task.detached(priority: .userInitiated) {
            folders.filter { VolumeReach.answers($0.path) }.compactMap { PhotoFolderWatcher(directory: $0) }
        }.value
        let forwards = watchers.map { watcher in Task { for await _ in watcher.changes { continuation.yield(()) } } }
        defer {
            watchers.forEach { $0.stop() }; forwards.forEach { $0.cancel() }; continuation.finish()
            rescans[id] = nil
        }
        // Listings never pile up behind one another. One asked for while another runs over the same photographs waits
        // for it, then lists once more (on a slow share, starting again each time would never end); one reading its
        // sidecars (its photographs already shown), or over photographs that changed (a Box emptied, a Folder
        // removed), is stopped and a new one starts: on a share, thousands of sidecars take minutes, and the sheet
        // would show what's gone meanwhile. A listing stopped changes nothing.
        let listings = Listings()
        func start() {
            listingGeneration += 1
            let generation = listingGeneration
            listings.sources = PhotoFolder.sources(ofList: directory)
            listings.running = true
            listings.task = Task {
                await refresh(directory, generation: generation)
                guard !Task.isCancelled else { return }
                listings.running = false
                if listings.again { listings.again = false; start() }
            }
        }
        start()
        await withTaskCancellationHandler {
            for await _ in requests {
                guard !Task.isCancelled else { break }
                if !listings.running { start(); continue }
                if PhotoFolder.sources(ofList: directory) != listings.sources || readingGeneration == listingGeneration {
                    listings.task?.cancel()
                    listings.again = false
                    start()
                } else {
                    listings.again = true
                }
            }
            listings.task?.cancel()
        } onCancel: {
            Task { @MainActor in listings.task?.cancel() }
        }
    }

    /// The listings of `watch`: the one under way, what it lists, and whether to list once more after it.
    @MainActor private final class Listings {
        var task: Task<Void, Never>?
        var sources: [URL]?
        var running = false
        var again = false
    }

    /// The listings made in turn, and the one reading its sidecars (its photographs already shown), if any.
    @ObservationIgnored private var listingGeneration = 0
    @ObservationIgnored private var readingGeneration: Int?

    private func refresh(_ directory: URL, generation: Int = 0) async {
        let filesBefore = files, looksBefore = looks, summariesBefore = summaries
        if files.isEmpty, self.directory == directory { loading = true }
        defer {
            if self.directory == directory, files != filesBefore || looks != looksBefore || summaries != summariesBefore { looksChanged?() }
        }
        let scan = Task.detached(priority: .utility) {
            (try PhotoFolder.listing(in: directory), !PhotoFolder.folders(of: directory).allSatisfy { PhotoLibrary.canWrite(in: $0) })
        }
        let listing: (photos: [PhotoFile], sidecars: [String: PhotoFile]), readOnly: Bool
        do {
            (listing, readOnly) = try await withTaskCancellationHandler { try await scan.value } onCancel: { scan.cancel() }
            try Task.checkCancellation()
        } catch {
            guard !Task.isCancelled, self.directory == directory else { return }
            failed = true; loading = false
            return
        }
        guard self.directory == directory else { return }
        let photos = hidden.isEmpty ? listing.photos : listing.photos.filter { !hidden.contains($0.url) }
        if files != photos { files = photos }
        if self.readOnly != readOnly { self.readOnly = readOnly }
        failed = false; loading = false
        guard let store else { summariesLoaded = true; return }
        // The sidecars that are new, changed or gone since last read.
        var changed: [URL: PhotoFile?] = [:]
        for photo in photos {
            let sidecar = listing.sidecars[PhotoFolder.sidecarKey(photo.url)]
            guard sidecarFiles[photo.url] != .some(sidecar) else { continue }
            // A DNG the lab has just written into: what it holds is on screen already, nothing is read again.
            if sidecarFiles[photo.url] != nil, let sidecar, sidecar.url == photo.url,
               WrittenSizes.shared.wrote(path: photo.url.labStandardized.path, size: photo.size, modified: photo.modified) {
                sidecarFiles[photo.url] = .some(sidecar)
                continue
            }
            changed[photo.url] = sidecar
        }
        let present = Set(photos.map(\.url))
        for gone in sidecarFiles.keys where !present.contains(gone) { sidecarFiles[gone] = nil }
        for gone in duplicates.keys where !present.contains(gone) { duplicates[gone] = nil }
        guard !changed.isEmpty else { summariesLoaded = true; return }
        // Known without reading: a photograph without a sidecar (and nothing waiting to be written), or one whose
        // sidecar the lab read as it now is. Changes still waiting to be written are read through the store.
        var known: [URL: [LibraryItemRead]] = [:], unread: [URL] = []
        for photo in photos.map(\.url) {
            guard let sidecar = changed[photo] else { continue }
            if store.isPending(photo) { unread.append(photo) }
            else if sidecar == nil { known[photo] = [LibraryItemRead(item: photo)] }
            else if let reads = knownSidecar?(photo, sidecar) { known[photo] = reads }
            else { unread.append(photo) }
        }
        if !known.isEmpty { adopt(known, sidecars: changed, started: revisions) }
        guard !unread.isEmpty else { summariesLoaded = true; return }
        let started = revisions
        readingGeneration = generation
        let read = await Self.read(unread, store: store)
        if readingGeneration == generation { readingGeneration = nil }
        guard self.directory == directory, self.store === store, !Task.isCancelled else { return }
        adopt(read, sidecars: changed, started: started)
        summariesLoaded = true
    }

    /// Takes the sidecars of a listing as read; tells of those that changed since last read.
    private func adopt(_ read: [URL: [LibraryItemRead]], sidecars: [URL: PhotoFile?], started: [URL: Int]) {
        var updated = summaries
        var notify: [URL] = []
        for (photo, items) in read {
            let known = sidecarFiles.keys.contains(photo)
            sidecarFiles[photo] = .some(sidecars[photo] ?? nil)
            if known { notify.append(photo) }
            // The app changed it meanwhile; its own write brings the file back here.
            guard items.allSatisfy({ revisions[$0.item] == started[$0.item] }), revisions[photo] == started[photo] else { continue }
            apply(items, for: photo, to: &updated)
        }
        if updated != summaries { summaries = updated }
        for photo in notify { sidecarChanged?(photo) }
    }

    /// How many sidecars are read at once: a network share answers a few requests together sooner than one after
    /// another (about 15% on a NAS of spinning disks, a DNG's XMP each); more only make its disks seek.
    nonisolated static let readLanes = 6

    /// The sidecars of `photos`, several at a time, off the main thread; stops when the task is cancelled.
    nonisolated static func read(_ photos: [URL], store: SidecarStore) async -> [URL: [LibraryItemRead]] {
        let results = Reads()
        await withTaskCancellationHandler {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .utility).async {
                    let lanes = min(readLanes, photos.count)
                    DispatchQueue.concurrentPerform(iterations: lanes) { lane in
                        var index = lane
                        while index < photos.count, !results.cancelled {
                            let photo = photos[index]
                            let read: [LibraryItemRead]
                            do { read = try store.read(photo: photo)?.items(of: photo) ?? [LibraryItemRead(item: photo)] }
                            catch let problem as PhotoSidecar.Problem { read = [LibraryItemRead(item: photo, summary: LibrarySummary(problem: problem.message(for: photo)))] }
                            catch { read = [LibraryItemRead(item: photo, summary: LibrarySummary(problem: error.localizedDescription))] }
                            results.set(photo, read)
                            index += lanes
                        }
                    }
                    done.resume()
                }
            }
        } onCancel: { results.cancel() }
        return results.all
    }

    private final class Reads: @unchecked Sendable {
        private let lock = NSLock()
        private var read: [URL: [LibraryItemRead]] = [:]
        private var stopped = false
        func set(_ photo: URL, _ items: [LibraryItemRead]) { lock.withLock { read[photo] = items } }
        func cancel() { lock.withLock { stopped = true } }
        var cancelled: Bool { lock.withLock { stopped } }
        var all: [URL: [LibraryItemRead]] { lock.withLock { read } }
    }

    /// Whether sidecars can be written beside `photo`.
    /// `photo`'s sidecar, to change it. A share that doesn't answer at once is asked again after each of `delays`, which
    /// the photographs of a batch share: one that's gone doesn't hold up each of them.
    nonisolated static func readToChange(_ photo: URL, store: SidecarStore, delays: inout ArraySlice<Duration>) throws -> JSONValue? {
        while true {
            do {
                if Darwin.access(photo.deletingLastPathComponent().path, W_OK) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EACCES) }
                return try store.readPending(photo: photo)
            } catch where FileLimit.isTransient(error) {
                guard let delay = delays.popFirst() else { throw error }
                Thread.sleep(forTimeInterval: Double(delay.components.seconds) + Double(delay.components.attoseconds) / 1e18)
            }
        }
    }
    nonisolated static func canWrite(beside photo: URL) -> Bool { canWrite(in: photo.deletingLastPathComponent()) }
    nonisolated static func canWrite(in folder: URL) -> Bool { Darwin.access(folder.path, W_OK) == 0 }

    /// The folders of `photos` that can't be written in, each asked once, for the main thread: a slow disk holds it up a
    /// moment at most, and its folders are then taken as writable (the write, off the main thread, finds out).
    nonisolated static func lockedFolders(of photos: [URL]) -> Set<URL> {
        let folders = Set(photos.map { $0.photoFile.deletingLastPathComponent() })
        var locked: Set<URL> = []
        for (volume, folders) in Dictionary(grouping: folders, by: { VolumeReach.volume(of: $0.path) }) {
            guard VolumeReach.answers(folders[0].path) else { locked.formUnion(folders); continue }
            locked.formUnion(VolumeReach.look(volume ?? "/") { folders.filter { !canWrite(in: $0) } } ?? [])
        }
        return locked
    }
}

