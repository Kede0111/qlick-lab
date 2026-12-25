// Qlick Lab — GPL-3.0-only.
import CryptoKit
import Foundation
import Observation
import os

/// One of an Archive's Folders: a folder of photographs where it lies, as it was imported or added. Nothing is copied
/// or moved: the folder stays the library, and each photograph's marks and developments stay in its `.qlick` sidecar
/// beside it. The Folder only adds what a folder can't say: a name, the film loaded, the camera, notes (its card).
/// The folders under it are read from the disk (`FolderTrees`); one of them gets an entry of its own once its card is
/// written.
struct ArchiveFolder: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    /// The folder's path, and a bookmark that still finds it after it's renamed or moved on the same volume.
    var folder: String
    var bookmark: Data?
    /// What was in the camera, as the photographer writes it ("Portra 400 poussée +1"). Free text: it describes the
    /// shoot, it doesn't choose a simulation.
    var film = ""
    var camera = ""
    var notes = ""
    var addedAt = Date()

    var url: URL { URL(fileURLWithPath: folder, isDirectory: true) }
}

/// A Roll inside a Box: photographs chosen from any Archive, by their paths. Kept in the catalogue only.
struct Roll: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var frames: [String] = []
    var createdAt = Date()
    /// A Smart Roll's rules. Its photographs are those of the catalogue that meet them, found when it's
    /// shown (`CatalogStore.smartFrames`); none are kept in `frames`.
    var rules: RuleGroup? = nil
    /// The Roll's look, as a real roll has one film: a film stock's id (`film:<id>`) or a recipe's name
    /// (`recipe:<name>`) chosen from its menu. With Settings' "One film stock per Roll", photographs put in it later get
    /// it too. Nil: each photograph keeps its own.
    var look: String? = nil

    var isSmart: Bool { rules != nil }
}

/// A Box: photographs chosen from any Archive (a portfolio, a trip, an edit for a client), held directly, in its Rolls,
/// or in the Boxes inside it, to any depth. Kept in the catalogue only: a photograph stays where it is, and can be in
/// any number of Boxes.
extension LabBox {
    /// The Box with every photograph's path passed through `move`, the Boxes and Rolls inside it too.
    func moving(_ move: (String) -> String) -> LabBox {
        var box = self
        box.frames = frames.map(move)
        box.order = order?.map(move)
        box.boxes = boxes.map { $0.moving(move) }
        box.rolls = rolls.map { roll in var roll = roll; roll.frames = roll.frames.map(move); return roll }
        return box
    }
}

struct LabBox: Codable, Identifiable, Hashable, Sendable {
    var id = UUID()
    var name: String
    var frames: [String] = []
    /// The Boxes inside it.
    var boxes: [LabBox] = []
    var rolls: [Roll] = []
    var createdAt = Date()
    /// The order its photographs were put in by hand (Custom Order), everything it shows included; nil until
    /// they are. Those not in it follow, as they come.
    var order: [String]? = nil

    /// What the Box shows: its own photographs, then those of the Boxes inside it, then its Rolls', each once.
    var allFrames: [String] {
        var seen: Set<String> = []
        return everyFrame.filter { seen.insert($0).inserted }
    }

    private var everyFrame: [String] { frames + boxes.flatMap(\.everyFrame) + rolls.flatMap(\.frames) }

    /// This Box and every Box inside it, depth first.
    var all: [LabBox] { [self] + boxes.flatMap(\.all) }

    /// The chain of Boxes from this one down to `id`, if it's in it.
    func path(to id: UUID) -> [LabBox]? {
        if self.id == id { return [self] }
        for box in boxes { if let path = box.path(to: id) { return [self] + path } }
        return nil
    }

    /// Changes the Box `id`, this one or one inside it. Whether it was found.
    mutating func change(_ id: UUID, _ change: (inout LabBox) -> Void) -> Bool {
        if self.id == id { change(&self); return true }
        for index in boxes.indices where boxes[index].change(id, change) { return true }
        return false
    }

    /// Takes the Box `id` out of those inside this one, at any depth.
    mutating func removeBox(_ id: UUID) -> LabBox? {
        if let index = boxes.firstIndex(where: { $0.id == id }) { return boxes.remove(at: index) }
        for index in boxes.indices { if let found = boxes[index].removeBox(id) { return found } }
        return nil
    }
}

/// An Archive: what one import subject holds ("Leica M11", "Spain 2026"): its Folders, the places on disk its
/// photographs live, shown as the disk has them.
struct Archive: Codable, Identifiable, Hashable, Sendable {
    /// 2: no more Arrivals or selections (converted at load: `CatalogStore.convert`).
    static let schema = 2
    var schema = Archive.schema
    var id = UUID()
    var name: String
    var notes = ""
    var createdAt = Date()
    /// The Archive's Folders (the imported locations, and the folders under them that have a card).
    var folders: [ArchiveFolder] = []
    var archived = false
    /// Its place among the Archives in the sidebar, once moved there by hand; before that, the order they were made in.
    var order: Int? = nil
    /// Read from catalogues before 0.4 only, to convert them: Arrivals, or a selection.
    var kind: Kind? = nil
    /// A selection's frames, before 0.4.
    var frames: [String]? = nil

    enum Kind: String, Codable, Sendable { case arrivals, selection }

    /// The names in the file: an Archive's Folders are still `rolls` there, as when they were first written.
    private enum CodingKeys: String, CodingKey {
        case schema, id, name, notes, createdAt, folders = "rolls", archived, order, kind, frames
    }
}

/// One of the catalogue's files, as the lab keeps track of what it couldn't write or read (`CatalogStore.unwritten`).
enum CatalogPart: Hashable, Sendable {
    case archive(UUID), boxes, removed, stacks, annotations

    var fileName: String {
        switch self {
        case .archive(let id): id.uuidString + ".json"
        case .boxes: BoxesFile.fileName
        case .removed: RemovedFile.fileName
        case .stacks: StacksFile.fileName
        case .annotations: AnnotationsFile.fileName
        }
    }

    /// A file that's there but can't be read isn't written over.
    struct Unreadable: LocalizedError {
        var name: String
        var errorDescription: String? { "Its file “\(name)” can’t be read, so it was left as it is." }
    }

    /// What's said of the files that couldn't be read as the catalogue `name` opened.
    static func message(unreadable parts: Set<CatalogPart>, catalog name: String) -> String {
        let archives = parts.filter { if case .archive = $0 { true } else { false } }.count
        var what: [String] = []
        if archives > 0 { what.append(archives == 1 ? "an Archive" : "\(archives) Archives") }
        if parts.contains(.boxes) { what.append("the Boxes") }
        if parts.contains(.stacks) { what.append("the stacks") }
        if parts.contains(.annotations) { what.append("the annotations") }
        if parts.contains(.removed) { what.append("the list of removed photographs") }
        let listed = what.formatted(.list(type: .and).locale(Locale(identifier: "en_GB")))
        let files = parts.map { "“\($0.fileName)”" }.sorted().joined(separator: ", ")
        let one = parts.count == 1
        return "Part of the catalog “\(name)” couldn’t be read: \(listed). \(files) \(one ? "is" : "are") damaged or from a newer Qlick Lab. "
            + "\(one ? "It’s" : "They’re") left as \(one ? "it is" : "they are"), and changes to \(one ? "it" : "them") can’t be saved."
    }
}

/// The catalogue's Boxes, in one file beside the Archives: `boxes.json`, top-level key `qlick`.
enum BoxesFile {
    static let fileName = "boxes.json"
    static let schema = 1

    private struct File: Codable { var qlick: Content }
    private struct Content: Codable { var schema: Int; var boxes: [LabBox] }

    static func url(inCatalog directory: URL) -> URL { directory.appendingPathComponent(fileName) }

    /// The Boxes, or nil when there's no file, or one this version can't read (a newer schema is left alone).
    static func read(inCatalog directory: URL) -> [LabBox]? {
        guard let data = try? Data(contentsOf: url(inCatalog: directory)) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let file = try? decoder.decode(File.self, from: data), file.qlick.schema <= schema else { return nil }
        return file.qlick.boxes
    }

    /// Whether a file is there that this version mustn't write over (newer, or unreadable).
    static func isForeign(inCatalog directory: URL) -> Bool {
        FileManager.default.fileExists(atPath: url(inCatalog: directory).path) && read(inCatalog: directory) == nil
    }

    static func write(_ boxes: [LabBox], inCatalog directory: URL) throws {
        guard !isForeign(inCatalog: directory) else { throw CatalogPart.Unreadable(name: fileName) }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(File(qlick: Content(schema: schema, boxes: boxes))).write(to: url(inCatalog: directory), options: .atomic)
    }
}

/// What holds photographs by reference: a Box, or one of its Rolls.
enum Holder: Hashable, Sendable {
    case box(UUID)
    case roll(UUID, box: UUID)

    var isRoll: Bool { if case .roll = self { true } else { false } }

    /// The list that shows it.
    var view: LabView {
        switch self {
        case .box(let id): .box(id)
        case .roll(let id, let box): .roll(id, box: box)
        }
    }
}

/// What a list on the contact sheet shows (`CatalogStore.viewFolder`): a whole Archive, a Folder with the folders
/// under it, a Box, a Roll of a Box.
enum LabView: Hashable, Sendable {
    case archive(UUID)
    case folder(String, archive: UUID)
    case box(UUID)
    case roll(UUID, box: UUID)
    /// The sidebar's fixed entries: every photograph of every Archive, the last import's, the picks, and
    /// those of a year, month or day (`2026`, `2026-09`, `2026-09-19`).
    case all
    case lastImport
    case picks
    case day(String)
    /// The photographs the library's search found (`LabState.foundQuery`).
    case found

    var holder: Holder? {
        switch self {
        case .box(let id): .box(id)
        case .roll(let id, let box): .roll(id, box: box)
        default: nil
        }
    }
}

/// What a Folder holds, counted from it and the folders under it, and their sidecars.
struct FolderStats: Equatable, Sendable {
    var total = 0
    var picks = 0
    var rejects = 0
    var edited = 0
    var missing = false
    /// The films its developments are on, by stock id, with how many frames each: what the library's search finds
    /// a years-old development by.
    var films: [String: Int] = [:]
    /// The keywords its photographs carry, with how many each (`CatalogStore.keywordCounts`).
    var keywords: [String: Int] = [:]
    /// File names, in order, relative to the folder (`2026-09-19/L1004394.DNG` below it), for the search and for its
    /// first frames.
    var names: [String] = []
    var unmarked: Int { max(total - picks - rejects, 0) }
}

/// The Archives, one small JSON file each in the catalogue, and the Boxes (`BoxesFile`). Removing an Archive, a
/// Folder, a Box or a Roll only forgets it: photographs and sidecars are never touched.
@MainActor @Observable final class CatalogStore {
    static let toSortName = "To Sort"
    private(set) var archives: [Archive] = []
    private(set) var stats: [UUID: FolderStats] = [:]
    /// The open catalog's folder (`CatalogList`).
    private(set) var directory: URL
    /// The Archives' Folders as the disk has them, followed as it changes.
    let folders = FolderTrees()
    @ObservationIgnored private var counting: [UUID: Task<Void, Never>] = [:]

    init(directory: URL = AppDataLocations.supportDirectory.appendingPathComponent("Projects", isDirectory: true)) {
        self.directory = directory
        load()
    }

    // MARK: Files

    /// Another catalog's Archives in place of these. Nothing of the one before stays: its Archives, Boxes, removed
    /// photographs, stacks, counts and the folders followed on disk all go first (one catalogue at a time).
    func open(directory: URL) {
        forget()
        self.directory = directory
        isOpen = true
        load()
    }

    /// Whether a catalogue is open. Closed (File › Catalog › Close), the lab holds nothing: no Archive, no Box, and the
    /// window asks which catalogue to open (`NoCatalogView`).
    private(set) var isOpen = true

    /// Where a closed lab points: an empty folder of its own in the temporary folder, never a catalogue, so nothing
    /// written while closed can land in one.
    nonisolated static var noCatalogDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("Qlick Lab No Catalog", isDirectory: true)
    }

    /// Closes the catalogue: everything it held is forgotten (its files stay as they are).
    func close() {
        forget()
        try? FileManager.default.removeItem(at: Self.noCatalogDirectory)
        directory = Self.noCatalogDirectory
        isOpen = false
        followFolders()
    }

    private func forget() {
        forgetUnwritten()
        unreadable = []
        counting.values.forEach { $0.cancel() }
        countingAll?.cancel(); countingAll = nil; recounting?.cancel(); recounting = nil
        archives = []
        boxes = []
        removed = []
        stacks = []
        annotations = [:]
        counting = [:]
        stats = [:]
    }

    /// Whether the photograph at `url` is one of this catalogue's: in a folder of one of its Archives, and not removed
    /// from the lab. What the lab shows is always the open catalogue's (a photograph of another isn't reopened).
    func holds(_ url: URL) -> Bool {
        guard isOpen else { return false }
        // By the path's words alone: a disk that doesn't answer is never asked.
        let path = url.labStandardized.path
        if removed.contains(path) { return false }
        return place(of: (path as NSString).deletingLastPathComponent) != nil
    }

    func load() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        // The folders of links whole Archives were shown through before 0.3: lists need none now. Only the links go.
        try? FileManager.default.removeItem(at: directory.appendingPathComponent("Views", isDirectory: true))
        let candidates = files.filter { $0.pathExtension == "json" && ![SavedImportSettings.fileName, BoxesFile.fileName, RemovedFile.fileName, LastImportFile.fileName, StacksFile.fileName, AnnotationsFile.fileName].contains($0.lastPathComponent) }
        archives = candidates
            .compactMap { try? decoder.decode(Archive.self, from: Data(contentsOf: $0)) }
            // A newer schema is left alone, never written over.
            .filter { $0.schema <= Archive.schema }
            .sorted { ($0.order ?? Int.max, $0.createdAt) < ($1.order ?? Int.max, $1.createdAt) }
        everyArchiveRead = archives.count == candidates.count
        // A file that's there but can't be read (damaged, or a newer lab's) is said, and never written over: what it
        // holds isn't known, so nothing here can stand for it.
        unreadable = []
        if BoxesFile.isForeign(inCatalog: directory) { unreadable.insert(.boxes) }
        if RemovedFile.isForeign(inCatalog: directory) { unreadable.insert(.removed) }
        if StacksFile.isForeign(inCatalog: directory) { unreadable.insert(.stacks) }
        if AnnotationsFile.isForeign(inCatalog: directory) { unreadable.insert(.annotations) }
        let read = Set(archives.map(\.id))
        for case let id? in candidates.map({ UUID(uuidString: $0.deletingPathExtension().lastPathComponent) }) where !read.contains(id) { unreadable.insert(.archive(id)) }
        boxes = unreadable.contains(.boxes) ? [] : BoxesFile.read(inCatalog: directory) ?? []
        removed = unreadable.contains(.removed) ? [] : RemovedFile.read(inCatalog: directory) ?? []
        stacks = unreadable.contains(.stacks) ? [] : StacksFile.read(inCatalog: directory) ?? []
        annotations = unreadable.contains(.annotations) ? [:] : AnnotationsFile.read(inCatalog: directory) ?? [:]
        if !unreadable.isEmpty { report(CatalogPart.message(unreadable: unreadable, catalog: CatalogList.name(of: directory))) }
        convert()
        followFolders()
    }

    /// Catalogues before 0.4, once: Arrivals becomes the Archive “To Sort”, each selection a Box of the same name.
    /// Only the catalogue's files change; nothing on disk moves.
    private func convert() {
        for index in archives.indices where archives[index].kind == .arrivals {
            let id = archives[index].id
            if archives[index].folders.isEmpty {
                try? FileManager.default.removeItem(at: file(id))
                continue
            }
            archives[index].kind = nil
            archives[index].name = uniqueName(Self.toSortName, except: id)
            save(archives[index])
        }
        archives.removeAll { $0.kind == .arrivals }
        let selections = archives.filter { $0.kind == .selection }
        guard !selections.isEmpty else { return }
        archives.removeAll { $0.kind == .selection }
        for selection in selections.sorted(by: { $0.createdAt < $1.createdAt }) where !boxes.contains(where: { $0.id == selection.id }) {
            boxes.append(LabBox(id: selection.id, name: uniqueBoxName(selection.name), frames: selection.frames ?? [], createdAt: selection.createdAt))
        }
        // The Boxes are written before the selections' own files go: a failure leaves them to convert again.
        guard saveBoxes() else { return }
        for selection in selections { try? FileManager.default.removeItem(at: file(selection.id)) }
    }

    private func file(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    /// Writes every Archive again: File › Catalog › Save. Each change is written as it's made, so this only makes sure.
    func saveAll() { for archive in archives { save(archive) }; saveBoxes(); writeUnwritten() }

    @discardableResult func save(_ archive: Archive) -> Bool {
        note(.archive(archive.id)) { try write(archive, inCatalog: directory) }
    }

    private func write(_ archive: Archive, inCatalog directory: URL) throws {
        var archive = archive
        archive.schema = Archive.schema
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try encoder.encode(archive).write(to: directory.appendingPathComponent(file(archive.id).lastPathComponent), options: .atomic)
    }

    // MARK: Changes that couldn't be written

    /// The catalogue's files whose last change couldn't be written (its disk full, gone or locked). The change stays
    /// in the lab, which says so once and tries again until it's written.
    private(set) var unwritten: Set<CatalogPart> = []
    /// The files found unreadable when the catalogue opened: never written over.
    @ObservationIgnored private var unreadable: Set<CatalogPart> = []
    @ObservationIgnored private var retrying: Task<Void, Never>?
    /// Told what couldn't be written or read, in words for the person. What came before anyone listened (the
    /// catalogue opened at launch) is told at once.
    @ObservationIgnored var problem: ((String) -> Void)? {
        didSet { if let problem, let waiting = unsaid { unsaid = nil; problem(waiting) } }
    }
    @ObservationIgnored private var unsaid: String?
    /// How long after a failed write the next tries come; the last wait repeats.
    @ObservationIgnored var retryDelays: [Duration] = [.seconds(5), .seconds(15), .seconds(60)]

    private func report(_ message: String) {
        if let problem { problem(message) } else { unsaid = message }
    }

    /// Runs one write of the catalogue and keeps whether it went through. Only the first failure is told: the ones
    /// after it, until everything is written again, are the same news.
    @discardableResult private func note(_ part: CatalogPart, _ write: () throws -> Void) -> Bool {
        do {
            guard !unreadable.contains(part) else { throw CatalogPart.Unreadable(name: part.fileName) }
            try write()
            unwritten.remove(part)
            return true
        } catch {
            FileHandle.standardError.write(Data("catalog \(part.fileName): \(error.localizedDescription)\n".utf8))
            let first = unwritten.isEmpty
            unwritten.insert(part)
            if first {
                report("Changes to the catalog “\(CatalogList.name(of: directory))” couldn’t be saved. \(error.localizedDescription)")
                retry()
            }
            return false
        }
    }

    /// Whether a list the lab couldn't read can be changed: not with what it holds unknown. It's said each time.
    private func canChange(_ part: CatalogPart) -> Bool {
        guard unreadable.contains(part) else { return true }
        report("Changes to the catalog “\(CatalogList.name(of: directory))” couldn’t be saved. \(CatalogPart.Unreadable(name: part.fileName).localizedDescription)")
        return false
    }

    private func retry() {
        retrying?.cancel()
        retrying = Task { [weak self] in
            var turn = 0
            while !Task.isCancelled, let delays = self?.retryDelays, !delays.isEmpty {
                try? await Task.sleep(for: delays[min(turn, delays.count - 1)])
                turn += 1
                guard !Task.isCancelled, let self else { return }
                if self.writeUnwritten() { return }
            }
        }
    }

    /// Tries again what couldn't be written; whether nothing is left to write.
    @discardableResult func writeUnwritten() -> Bool {
        guard !unwritten.isEmpty else { return true }
        // A disk that doesn't answer isn't waited for.
        guard VolumeReach.answers(directory.path) else { return false }
        for part in unwritten { note(part) { try write(part, inCatalog: directory) } }
        if unwritten.isEmpty { retrying?.cancel(); retrying = nil }
        return unwritten.isEmpty
    }

    /// Lets go of what couldn't be written: the person chose to close without it.
    func forgetUnwritten() {
        unwritten = []
        retrying?.cancel(); retrying = nil
    }

    private func write(_ part: CatalogPart, inCatalog directory: URL) throws {
        switch part {
        case .archive(let id):
            if let archive = archive(id) { return try write(archive, inCatalog: directory) }
            // Removed since: its file goes.
            let file = directory.appendingPathComponent(file(id).lastPathComponent)
            if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        case .boxes: try BoxesFile.write(boxes, inCatalog: directory)
        case .removed: try RemovedFile.write(removed, inCatalog: directory)
        case .stacks: try StacksFile.write(stacks, inCatalog: directory)
        case .annotations: try AnnotationsFile.write(annotations, inCatalog: directory)
        }
    }

    /// Puts what the open catalogue's files don't have yet into the copy of them at `copy` (File › Catalog › Save As).
    /// A file that couldn't be read stays where it is; the copy has what the lab holds in its place.
    func writeUnwritten(into copy: URL) throws {
        for part in unwritten {
            if unreadable.contains(part) { try? FileManager.default.removeItem(at: copy.appendingPathComponent(part.fileName)) }
            try write(part, inCatalog: copy)
        }
    }

    // MARK: Archives

    /// Every Archive (kept for the code that named them so; there is one kind now).
    var ordinary: [Archive] { archives }

    /// An Archive by its name, ignoring case.
    func archive(named name: String) -> Archive? {
        archives.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    func archive(_ id: UUID) -> Archive? { archives.first { $0.id == id } }

    /// The Archive “To Sort”, where an import without an Archive goes; made if it isn't there yet.
    func toSort() -> Archive {
        if let found = archive(named: Self.toSortName) { return found }
        return create(named: Self.toSortName)
    }

    @discardableResult func create(named name: String) -> Archive {
        let archive = Archive(name: uniqueName(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "New Archive" : name))
        archives.append(archive)
        save(archive)
        return archive
    }

    func uniqueName(_ name: String, except: UUID? = nil) -> String {
        Self.unique(name, taken: archives.filter { $0.id != except }.map(\.name))
    }

    nonisolated static func unique(_ name: String, taken names: [String]) -> String {
        let taken = Set(names.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        var n = 2
        while taken.contains("\(name) \(n)".lowercased()) { n += 1 }
        return "\(name) \(n)"
    }

    func update(_ id: UUID, _ change: (inout Archive) -> Void) {
        guard let index = archives.firstIndex(where: { $0.id == id }) else { return }
        var archive = archives[index]
        change(&archive)
        guard archive != archives[index] else { return }
        let rollsChanged = archive.folders.map(\.folder) != archives[index].folders.map(\.folder)
        archives[index] = archive
        save(archive)
        if rollsChanged { followFolders() }
    }

    func rename(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        update(id) { $0.name = name }
    }

    /// Forgets the Archive. Its photographs and their sidecars stay where they are.
    func remove(_ id: UUID) {
        for roll in archives.first(where: { $0.id == id })?.folders ?? [] { counting[roll.id]?.cancel(); stats[roll.id] = nil }
        archives.removeAll { $0.id == id }
        note(.archive(id)) { try write(.archive(id), inCatalog: directory) }
        followFolders()
    }

    // MARK: Boxes and their Rolls

    /// The catalogue's Boxes on top, each with the Boxes inside it, in its file `boxes.json` (`BoxesFile`).
    private(set) var boxes: [LabBox] = []

    /// The photographs removed from the lab (Remove from Qlick Lab), by path: left out of every listing (their
    /// Archive's, a Folder's, the counts) and out of every Box. Their files aren't touched. In `removed.json`
    /// (`RemovedFile`); put back by Undo or the Archive's Restore Removed Photos.
    private(set) var removed: Set<String> = [] {
        didSet {
            guard removed != oldValue else { return }
            PhotoFolder.excluded = removed
            removedChanged?(removed.symmetricDifference(oldValue))
        }
    }
    /// The catalogue's stacks (`PhotoStack`, `stacks.json`), and where each photograph is in them.
    private(set) var stacks: [PhotoStack] = [] {
        didSet {
            var index: [String: Int] = [:]
            for (at, stack) in stacks.enumerated() { for path in stack.frames { index[ManualOrder.canonical(path)] = at } }
            stackIndex = index
        }
    }
    @ObservationIgnored private(set) var stackIndex: [String: Int] = [:]

    /// The stacks in place of these, written at once (a command, its undo).
    func replaceStacks(_ new: [PhotoStack]) {
        guard new != stacks, canChange(.stacks) else { return }
        stacks = new
        note(.stacks) { try StacksFile.write(new, inCatalog: directory) }
    }

    /// What's drawn on the contact sheet by hand (`SheetMark`, `annotations.json`), by photograph.
    private(set) var annotations: [String: [SheetMark]] = [:]

    /// The annotations in place of these, written at once (a line drawn, its undo).
    func replaceAnnotations(_ new: [String: [SheetMark]]) {
        guard new != annotations, canChange(.annotations) else { return }
        annotations = new
        note(.annotations) { try AnnotationsFile.write(new, inCatalog: directory) }
    }

    /// Told when `removed` changes, with the photographs that came or went, so what's listed follows (`LabState`).
    @ObservationIgnored var removedChanged: ((Set<String>) -> Void)?

    /// The removed photographs in place of these, written at once (a removal, its undo, a restore).
    func replaceRemoved(_ new: Set<String>) {
        guard new != removed, canChange(.removed) else { return }
        removed = new
        note(.removed) { try RemovedFile.write(new, inCatalog: directory) }
    }

    /// The chain of Boxes from the top down to `id`.
    func boxPath(_ id: UUID) -> [LabBox]? {
        for box in boxes { if let path = box.path(to: id) { return path } }
        return nil
    }

    func box(_ id: UUID) -> LabBox? { boxPath(id)?.last }

    /// Every Box, at any depth, depth first.
    var allBoxes: [LabBox] { boxes.flatMap(\.all) }

    /// A Roll of a Box, with its Box.
    func roll(_ id: UUID, in boxID: UUID) -> (box: LabBox, roll: Roll)? {
        guard let box = box(boxID), let roll = box.rolls.first(where: { $0.id == id }) else { return nil }
        return (box, roll)
    }

    /// The name a holder goes by: its Boxes' and its own, “Spain › Madrid › Day 1”.
    func name(of holder: Holder) -> String? {
        switch holder {
        case .box(let id): return boxPath(id).map { $0.map(\.name).joined(separator: " › ") }
        case .roll(let id, let boxID):
            guard let path = boxPath(boxID), let roll = path.last?.rolls.first(where: { $0.id == id }) else { return nil }
            return (path.map(\.name) + [roll.name]).joined(separator: " › ")
        }
    }

    func exists(_ holder: Holder) -> Bool { name(of: holder) != nil }

    /// What a holder shows: a Box's own photographs and everything inside it (its Smart Rolls' too), or a Roll's.
    func frames(of holder: Holder) -> [String] {
        switch holder {
        case .box(let id):
            guard let box = box(id) else { return [] }
            let smart = box.all.flatMap(\.rolls).compactMap(\.rules)
            guard !smart.isEmpty, let smartFrames else { return ManualOrder.ordered(box.allFrames, by: box.order) }
            var seen: Set<String> = []
            return ManualOrder.ordered((box.allFrames + smart.flatMap { smartFrames($0) }).filter { seen.insert($0).inserted }, by: box.order)
        case .roll(let id, let boxID):
            guard let roll = roll(id, in: boxID)?.roll else { return [] }
            if let rules = roll.rules { return smartFrames?(rules) ?? [] }
            return roll.frames
        }
    }

    /// The photographs of the catalogue that meet a Smart Roll's rules, by path (`LabState`, from the index).
    @ObservationIgnored var smartFrames: ((RuleGroup) -> [String])?
    /// The photographs of Last Import, Picks and a day, by path (`LabState`, from the index).
    @ObservationIgnored var listedFrames: ((LabView) -> [String])?

    /// Whether the holder is a Smart Roll: filled by its rules, never by hand.
    func isSmart(_ holder: Holder?) -> Bool {
        guard case .roll(let id, let box)? = holder else { return false }
        return roll(id, in: box)?.roll.isSmart == true
    }

    /// A new Smart Roll in a Box.
    @discardableResult func createSmartRoll(named name: String, in boxID: UUID, rules: RuleGroup) -> Roll? {
        guard let box = box(boxID) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let roll = Roll(name: Self.unique(trimmed.isEmpty ? "Smart Roll" : trimmed, taken: box.rolls.map(\.name)), rules: rules)
        changeBox(boxID) { $0.rolls.append(roll) }
        return roll
    }

    /// A Smart Roll's rules and name, changed.
    func changeSmartRoll(_ id: UUID, in boxID: UUID, name: String, rules: RuleGroup) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        changeBox(boxID) { box in
            guard let index = box.rolls.firstIndex(where: { $0.id == id }), box.rolls[index].isSmart else { return }
            box.rolls[index].rules = rules
            if !name.isEmpty { box.rolls[index].name = name }
        }
    }

    /// A name no Box beside it has: on top, or inside `parent`.
    func uniqueBoxName(_ name: String, in parent: UUID? = nil) -> String {
        Self.unique(name, taken: (parent.flatMap(box)?.boxes ?? boxes).map(\.name))
    }

    /// A new Box, on top or inside `parent`, holding `frames`.
    /// The Rolls at the top of the Boxes, in no Box, are kept in a Box of their own that is never shown as one.
    static let looseID = UUID(uuidString: "0000B0C5-0000-4000-8000-000000000001")!
    /// The Boxes shown as Boxes: every one on top but the loose Rolls' own.
    var listedBoxes: [LabBox] { boxes.filter { $0.id != Self.looseID } }
    /// The Rolls at the top, in no Box.
    var looseRolls: [Roll] { boxes.first { $0.id == Self.looseID }?.rolls ?? [] }
    /// The loose Rolls' Box, made the first time one is put there.
    func looseBoxID() -> UUID {
        if !boxes.contains(where: { $0.id == Self.looseID }) {
            boxes.append(LabBox(id: Self.looseID, name: "Rolls"))
            saveBoxes()
        }
        return Self.looseID
    }

    @discardableResult func createBox(named name: String, in parent: UUID? = nil, frames: [URL] = []) -> LabBox? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let box = LabBox(name: uniqueBoxName(trimmed.isEmpty ? "New Box" : trimmed, in: parent), frames: Self.paths(frames))
        if let parent {
            guard self.box(parent) != nil else { return nil }
            changeBox(parent) { $0.boxes.append(box) }
        } else {
            boxes.append(box)
            saveBoxes()
        }
        return box
    }

    /// A new Roll in a Box, holding `frames` (photographs chosen, or a Folder's dropped on the Box).
    @discardableResult func createRoll(named name: String, in boxID: UUID, frames: [URL] = []) -> Roll? {
        guard let box = box(boxID) else { return nil }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let roll = Roll(name: Self.unique(trimmed.isEmpty ? "New Roll" : trimmed, taken: box.rolls.map(\.name)), frames: Self.paths(frames))
        changeBox(boxID) { $0.rolls.append(roll) }
        return roll
    }

    func renameBox(_ id: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        changeBox(id) { $0.name = name }
    }

    func renameRoll(_ id: UUID, in boxID: UUID, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        changeBox(boxID) { box in
            if let index = box.rolls.firstIndex(where: { $0.id == id }) { box.rolls[index].name = name }
        }
    }

    /// Forgets a Box with everything inside it. The photographs stay where they are, in their Archives and other Boxes.
    func deleteBox(_ id: UUID) {
        if boxes.contains(where: { $0.id == id }) {
            boxes.removeAll { $0.id == id }
        } else {
            var found = false
            for index in boxes.indices where !found { found = boxes[index].removeBox(id) != nil }
            guard found else { return }
        }
        saveBoxes()
    }

    /// Forgets a Roll of a Box. The photographs stay where they are.
    func deleteRoll(_ id: UUID, in boxID: UUID) {
        changeBox(boxID) { $0.rolls.removeAll { $0.id == id } }
    }

    /// Puts photographs in a Box or a Roll, after those it has; one already in it stays where it is.
    func addFrames(_ frames: [URL], to holder: Holder) {
        let adding = Self.paths(frames)
        func add(_ list: inout [String]) {
            let known = Set(list)
            list += adding.filter { !known.contains($0) }
        }
        switch holder {
        case .box(let id):
            changeBox(id) { add(&$0.frames) }
        case .roll(let id, let boxID):
            changeBox(boxID) { box in
                if let index = box.rolls.firstIndex(where: { $0.id == id }) { add(&box.rolls[index].frames) }
            }
        }
    }

    /// The photographs of a Box or a Roll in this order, by hand (Custom Order): a Roll's own list, a Box's `order`.
    func setOrder(_ order: [String], of holder: Holder) {
        switch holder {
        case .box(let id):
            changeBox(id) { $0.order = order }
        case .roll(let id, let boxID):
            changeBox(boxID) { box in
                guard let index = box.rolls.firstIndex(where: { $0.id == id }), !box.rolls[index].isSmart else { return }
                let known = Set(box.rolls[index].frames)
                let kept = order.filter(known.contains), placed = Set(kept)
                box.rolls[index].frames = kept + box.rolls[index].frames.filter { !placed.contains($0) }
            }
        }
    }

    /// Takes photographs out of a Box (its own: those of the Boxes and Rolls inside it are shown on its shelf and stay
    /// there) or a Roll. The photographs aren't touched.
    func removeFrames(_ frames: [URL], from holder: Holder) {
        let gone = Set(Self.paths(frames))
        switch holder {
        case .box(let id):
            changeBox(id) { $0.frames.removeAll { gone.contains($0) } }
        case .roll(let id, let boxID):
            changeBox(boxID) { box in
                if let index = box.rolls.firstIndex(where: { $0.id == id }) { box.rolls[index].frames.removeAll { gone.contains($0) } }
            }
        }
    }

    func changeBox(_ id: UUID, _ change: (inout LabBox) -> Void) {
        var changed = boxes
        guard changed.indices.contains(where: { changed[$0].change(id, change) }), changed != boxes else { return }
        boxes = changed
        saveBoxes()
    }

    @discardableResult func saveBoxes() -> Bool { note(.boxes) { try BoxesFile.write(boxes, inCatalog: directory) } }

    /// Every Box in place of these, written at once (a drag in the sidebar, an undo).
    func replaceBoxes(_ new: [LabBox]) {
        guard new != boxes else { return }
        boxes = new
        saveBoxes()
    }

    /// The Archives in this order, each with its place written down (`Archive.order`), so the sidebar keeps it.
    func reorderArchives(_ ids: [UUID]) {
        var ordered = ids.compactMap { id in archives.first { $0.id == id } }
        ordered += archives.filter { !ids.contains($0.id) }
        for index in ordered.indices where ordered[index].order != index {
            ordered[index].order = index
            save(ordered[index])
        }
        archives = ordered
    }

    // MARK: Locating a Folder

    /// A path under `old` as it is under `new`: the Folder found elsewhere (another disk holding the same copy, a disk
    /// mounted under another name).
    nonisolated static func moved(_ path: String, from old: String, to new: String) -> String {
        if path == old { return new }
        guard path.hasPrefix(old + "/") else { return path }
        return new + path.dropFirst(old.count)
    }

    /// Locate Folder. Every path the catalogue keeps under `old` (the Archives' Folders, the Boxes' and
    /// Rolls' photographs, their orders, the stacks, the photographs removed from the lab) now reads under `new`.
    /// Nothing on disk moves; the photographs' sidecars, beside them, come along with them.
    func relocate(from old: String, to new: String) {
        guard old != new else { return }
        let move = { (path: String) in Self.moved(path, from: old, to: new) }
        for index in archives.indices {
            var archive = archives[index], changed = false
            for entry in archive.folders.indices where move(archive.folders[entry].folder) != archive.folders[entry].folder {
                archive.folders[entry].folder = move(archive.folders[entry].folder)
                archive.folders[entry].bookmark = nil
                changed = true
            }
            if changed { archives[index] = archive; save(archive) }
        }
        replaceBoxes(boxes.map { $0.moving(move) })
        replaceRemoved(Set(removed.map(move)))
        replaceStacks(stacks.map { stack in var stack = stack; stack.frames = stack.frames.map(move); return stack })
        replaceAnnotations(Dictionary(annotations.map { key, marks in
            // A version's key is its photograph's path and its own id.
            let parts = key.split(separator: "#", maxSplits: 1).map(String.init)
            return (([move(parts[0])] + parts.dropFirst()).joined(separator: "#"), marks)
        }, uniquingKeysWith: { $0 + $1 }))
        followFolders()
        countAll()
    }

    /// The photographs the catalogue knows under `folder`, by their paths: what a Folder found elsewhere should hold.
    func knownPhotographs(under folder: String, also more: [String] = []) -> Set<String> {
        let prefix = folder + "/"
        var paths = Set(more.filter { $0.hasPrefix(prefix) })
        func add(_ box: LabBox) {
            paths.formUnion(box.frames.filter { $0.hasPrefix(prefix) })
            for roll in box.rolls { paths.formUnion(roll.frames.filter { $0.hasPrefix(prefix) }) }
            box.boxes.forEach(add)
        }
        boxes.forEach(add)
        for entry in archives.flatMap(\.folders) where entry.folder == folder || entry.folder.hasPrefix(prefix) {
            let root = entry.folder
            paths.formUnion((stats[entry.id]?.names ?? []).map { root + "/" + $0 })
        }
        return paths
    }

    // MARK: Undo

    /// What the sidebar's gestures change: the Boxes, and the Archives (their order, their Folders).
    struct Snapshot: Equatable {
        var boxes: [LabBox]
        var archives: [Archive]
        var removed: Set<String> = []
        var stacks: [PhotoStack] = []
    }

    var snapshot: Snapshot { Snapshot(boxes: boxes, archives: archives, removed: removed, stacks: stacks) }

    /// Puts the Boxes and the Archives back as they were. An Archive made or removed since is left as it is.
    func restore(_ snapshot: Snapshot) {
        replaceBoxes(snapshot.boxes)
        replaceRemoved(snapshot.removed)
        replaceStacks(snapshot.stacks)
        var restored: [Archive] = []
        for old in snapshot.archives {
            guard let now = archives.first(where: { $0.id == old.id }) else { continue }
            if now != old { save(old) }
            restored.append(old)
        }
        restored += archives.filter { archive in !snapshot.archives.contains { $0.id == archive.id } }
        let foldersChanged = restored.map { $0.folders.map(\.folder) } != archives.map { $0.folders.map(\.folder) }
        archives = restored
        if foldersChanged {
            followFolders()
            for entry in archives.flatMap(\.folders) where stats[entry.id] == nil { count(entry) }
        }
    }

    /// Undo (and Redo) of one gesture: what it changed, from `after` back to `before`, is undone on the catalogue as
    /// it is now. What changed since outside the undo steps stays: an import's Folders, the photographs it kept out or
    /// filed in a Box, its stacks. Putting back the whole catalogue as it was before the gesture lost them.
    func revert(from after: Snapshot, to before: Snapshot) {
        restore(Snapshot.reverting(snapshot, from: after, to: before))
    }

    /// The photographs' own paths, once each: a version (`#variant=`) is its photograph.
    static func paths(_ frames: [URL]) -> [String] {
        var seen: Set<String> = []
        return frames.map { $0.photoFile.labStandardized.path }.filter { seen.insert($0).inserted }
    }

    // MARK: Folders

    /// Adds `folders` to the Archive, skipping those it already has. A folder is added as it is, with every folder
    /// under it: the tree is the disk's (`FolderTrees`).
    @discardableResult func addFolders(_ folders: [URL], to id: UUID) -> [ArchiveFolder] {
        var added: [ArchiveFolder] = []
        update(id) { archive in
            for folder in folders where Self.holdsPhotographs(folder) {
                let path = folder.labStandardized.path
                guard !archive.folders.contains(where: { $0.folder == path }) else { continue }
                let entry = Self.entry(for: folder)
                archive.folders.append(entry)
                added.append(entry)
            }
        }
        for entry in added { count(entry) }
        return added
    }

    /// A new entry for a folder, with the card it brings (another catalogue, another Mac).
    private static func entry(for folder: URL) -> ArchiveFolder {
        let folder = folder.labStandardized
        var entry = ArchiveFolder(name: folder.lastPathComponent, folder: folder.path,
                           bookmark: try? folder.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil))
        FolderCardFile.read(in: folder)?.apply(to: &entry)
        return entry
    }

    /// Whether `folder` holds a photograph, itself or in any folder under it (hidden folders and packages aside).
    nonisolated static func holdsPhotographs(_ folder: URL) -> Bool {
        guard (try? folder.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else { return false }
        guard let walk = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                        options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return false }
        for case let url as URL in walk where PhotoFolder.extensions.contains(url.pathExtension.lowercased()) { return true }
        return false
    }

    /// The Archive's Folders on top, in its order: those no other of its Folders holds.
    func roots(of archive: Archive) -> [URL] {
        let folders = archive.folders.map { URL(fileURLWithPath: $0.folder, isDirectory: true) }
        return folders.filter { folder in !folders.contains { folder.path.hasPrefix($0.path + "/") } }
            .reduce(into: [URL]()) { kept, folder in if !kept.contains(folder) { kept.append(folder) } }
    }

    /// The Archive whose Folders hold `path`, the deepest Folder first: the entry for exactly that folder, or the
    /// one that holds it.
    func place(of path: String) -> (archive: Archive, entry: ArchiveFolder)? {
        var best: (archive: Archive, entry: ArchiveFolder)?
        for archive in archives {
            for entry in archive.folders where entry.folder == path || path.hasPrefix(entry.folder + "/") {
                if best == nil || entry.folder.count > best!.entry.folder.count { best = (archive, entry) }
            }
        }
        return best
    }

    /// A folder of an Archive as the lab knows it: its own entry, or one made for the moment (the disk's name, the
    /// film and camera of the Folder holding it).
    func folder(_ path: String, in archive: Archive) -> ArchiveFolder {
        if let own = archive.folders.first(where: { $0.folder == path }) { return own }
        var made = ArchiveFolder(id: Self.stableID(path), name: (path as NSString).lastPathComponent, folder: path)
        if let holder = archive.folders.filter({ path.hasPrefix($0.folder + "/") }).max(by: { $0.folder.count < $1.folder.count }) {
            made.film = holder.film; made.camera = holder.camera
        }
        return made
    }

    /// The entry of a folder under one of the Archive's Folders, made when its card is first written.
    func folderEntry(_ path: String, in archiveID: UUID) -> ArchiveFolder? {
        guard let archive = archive(archiveID) else { return nil }
        if let own = archive.folders.first(where: { $0.folder == path }) { return own }
        let entry = Self.entry(for: URL(fileURLWithPath: path, isDirectory: true))
        update(archiveID) { $0.folders.append(entry) }
        return entry
    }

    private nonisolated static func stableID(_ path: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(path.utf8)))
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// The folders of the Archive that hold photographs, in the tree's order: each Folder on top, then those under it.
    /// Before the disk is read, the Folders the catalogue knows.
    func photoFolders(of archive: Archive) -> [URL] {
        var seen: Set<String> = [], folders: [URL] = []
        for root in roots(of: archive) {
            let found: [URL]
            if let tree = tree(root) { found = tree.all.filter { $0.photos > 0 }.map(\.url) }
            else {
                let path = root.path
                found = archive.folders.filter { $0.folder == path || $0.folder.hasPrefix(path + "/") }.compactMap { resolve($0, in: archive.id) }
            }
            for folder in found where seen.insert(folder.labStandardized.path).inserted { folders.append(folder) }
        }
        return folders
    }

    private func tree(_ root: URL) -> FolderNode? { folders.trees[root.labStandardized.path] }

    /// The folders holding photographs at `path` and under it: from the tree read, or from the disk now if it isn't
    /// read yet (a Folder just added), so a folder whose photographs are all in folders under it still shows them.
    func photoFolders(under path: String) -> [URL] {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        guard let node = node(path) ?? FolderTrees.read(url) else { return [url] }
        return node.all.filter { $0.photos > 0 }.map(\.url)
    }

    /// The tree read under a folder, wherever it is in an Archive's trees.
    func node(_ path: String) -> FolderNode? {
        for tree in folders.trees.values {
            if tree.id == path { return tree }
            if path.hasPrefix(tree.id + "/"), let found = tree.all.first(where: { $0.id == path }) { return found }
        }
        return nil
    }

    /// The trees follow every Archive's Folders on top.
    func followFolders() {
        folders.follow(Set(archives.flatMap { roots(of: $0) }.map(\.labStandardized)))
    }

    func updateFolder(_ entry: UUID, in archive: UUID, _ change: (inout ArchiveFolder) -> Void) {
        var changed: ArchiveFolder?
        update(archive) { archive in
            guard let index = archive.folders.firstIndex(where: { $0.id == entry }) else { return }
            let before = FolderCardFile(archive.folders[index])
            change(&archive.folders[index])
            if FolderCardFile(archive.folders[index]) != before { changed = archive.folders[index] }
        }
        if let changed { writeCard(of: changed) }
    }

    // MARK: Folder cards

    @ObservationIgnored private var cardWrites: [UUID: Task<Void, Never>] = [:]

    /// Writes a Folder's card into it (`FolderCardFile`), a moment after the last change: the editor changes it at
    /// each letter typed. Off the main thread, as a disk on the network answers slowly.
    func writeCard(of entry: ArchiveFolder) {
        cardWrites[entry.id]?.cancel()
        let card = FolderCardFile(entry), folder = entry.url
        cardWrites[entry.id] = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled else { return }
            _ = await Task.detached(priority: .utility) { card.write(in: folder) }.value
            self?.cardWrites[entry.id] = nil
        }
    }

    /// Brings a Folder and its card together once it has been read: the card wins (it may have been changed in
    /// another catalogue or on another Mac); a Folder without a card, from before 0.3, gets one.
    private func reconcile(_ id: UUID, card: FolderCardFile?) {
        guard cardWrites[id] == nil, let archive = archives.first(where: { $0.folders.contains { $0.id == id } }),
              let entry = archive.folders.first(where: { $0.id == id }) else { return }
        if let card {
            var updated = entry
            card.apply(to: &updated)
            if updated != entry { update(archive.id) { if let index = $0.folders.firstIndex(where: { $0.id == id }) { $0.folders[index] = updated } } }
        } else if !FolderCardFile(entry).isBlank {
            writeCard(of: entry)
        }
    }

    /// Moves a Folder from one Archive to another, with its card (film, camera, notes). If the other Archive already
    /// has the folder, it only leaves the first. Nothing moves on disk.
    func moveFolder(_ entry: UUID, from source: UUID, to target: UUID) {
        guard source != target, let moving = archives.first(where: { $0.id == source })?.folders.first(where: { $0.id == entry }),
              archives.contains(where: { $0.id == target }) else { return }
        update(target) { archive in
            if !archive.folders.contains(where: { $0.folder == moving.folder }) { archive.folders.append(moving) }
        }
        update(source) { $0.folders.removeAll { $0.id == entry } }
    }

    func removeFolder(_ entry: UUID, from archive: UUID) {
        update(archive) { $0.folders.removeAll { $0.id == entry } }
        stats[entry] = nil
    }

    /// The photographs under `folders` that no Archive holds any more leave every Box and Roll, as photographs removed
    /// from the lab do: a Box shows and counts only the catalogue's photographs; and those of them removed from the
    /// lab are forgotten. Their files aren't touched; Undo of the removal puts it all back.
    func forgetFrames(under folders: [String]) {
        let roots = folders.map { URL(fileURLWithPath: $0, isDirectory: true).labStandardized.path }
        guard !roots.isEmpty else { return }
        var asked: [String: Bool] = [:]
        func gone(_ path: String) -> Bool {
            guard roots.contains(where: { path.hasPrefix($0 + "/") }) else { return false }
            let folder = (path as NSString).deletingLastPathComponent
            if let known = asked[folder] { return known }
            let known = place(of: folder) == nil
            asked[folder] = known
            return known
        }
        func strip(_ box: LabBox) -> LabBox {
            var box = box
            box.frames.removeAll(where: gone)
            if box.order != nil { box.order!.removeAll(where: gone) }
            for index in box.rolls.indices { box.rolls[index].frames.removeAll(where: gone) }
            box.boxes = box.boxes.map(strip)
            return box
        }
        let stripped = boxes.map(strip)
        if stripped != boxes { replaceBoxes(stripped) }
        // What was removed from the lab there is forgotten with it: the Folder added again comes back whole.
        let forgotten = removed.filter(gone)
        if !forgotten.isEmpty { replaceRemoved(removed.subtracting(forgotten)) }
    }

    /// Whether every Archive file of the catalogue was read when it opened (none of a newer version, none damaged).
    @ObservationIgnored private(set) var everyArchiveRead = true

    /// The photographs no Archive holds, out of the Boxes: those a Folder or an Archive removed before the lab took
    /// them out with it left there, counted but never shown. Only when every Archive could be read, so that one the
    /// lab couldn't read never empties a Box.
    func forgetFramesNoArchiveHolds() {
        guard isOpen, everyArchiveRead, !archives.isEmpty else { return }
        var asked: [String: Bool] = [:]
        var gone: [URL] = []
        func look(_ box: LabBox) {
            for path in box.frames + box.rolls.flatMap(\.frames) {
                let folder = (path as NSString).deletingLastPathComponent
                let held: Bool
                if let known = asked[folder] { held = known } else { held = place(of: folder) != nil; asked[folder] = held }
                if !held { gone.append(URL(fileURLWithPath: path, isDirectory: false)) }
            }
            box.boxes.forEach(look)
        }
        boxes.forEach(look)
        if !gone.isEmpty { takeOutOfBoxes(gone) }
    }

    /// An Archive removed, back as it was (Undo of Remove Archive): its file written again, its Folders followed and
    /// counted.
    func reinstate(_ archive: Archive) {
        guard !archives.contains(where: { $0.id == archive.id }) else { return }
        archives.append(archive)
        archives.sort { ($0.order ?? Int.max, $0.createdAt) < ($1.order ?? Int.max, $1.createdAt) }
        save(archive)
        followFolders()
        for entry in archive.folders { count(entry) }
    }

    // MARK: Lists

    /// The list (`PhotoFolder.register(list:)`) a whole Archive, a Folder with the folders under it, a Box or a Roll
    /// shows on one sheet, its photographs at their own paths. Named under `<catalogue>/Views/`, never made on disk.
    @discardableResult func viewFolder(for view: LabView) -> URL {
        let views = directory.appendingPathComponent("Views", isDirectory: true)
        let folder: URL, sources: [URL]
        switch view {
        case .archive(let id):
            folder = views.appendingPathComponent(id.uuidString, isDirectory: true)
            sources = archive(id).map(photoFolders(of:)) ?? []
        case .folder(let path, let id):
            folder = views.appendingPathComponent("folder/\(id.uuidString)", isDirectory: true).appendingPathComponent(String(path.dropFirst()), isDirectory: true)
            sources = photoFolders(under: path)
        case .box(let id):
            folder = views.appendingPathComponent("box/\(id.uuidString)", isDirectory: true)
            // Its own photographs: those of the Boxes and Rolls inside it are on its shelf (`BoxShelf`).
            sources = ownFrames(of: .box(id)).map { URL(fileURLWithPath: $0, isDirectory: false) }
        case .roll(let id, let box):
            folder = views.appendingPathComponent("roll/\(box.uuidString)/\(id.uuidString)", isDirectory: true)
            sources = frames(of: .roll(id, box: box)).map { URL(fileURLWithPath: $0, isDirectory: false) }
        case .all:
            folder = views.appendingPathComponent("all", isDirectory: true)
            var seen: Set<String> = []
            sources = archives.flatMap(photoFolders(of:)).filter { seen.insert($0.labStandardized.path).inserted }
        case .lastImport, .picks, .day, .found:
            let name: String = switch view {
            case .found: "found"
            case .lastImport: "last-import"
            case .picks: "picks"
            case .day(let key): "date/\(key)"
            default: ""
            }
            folder = views.appendingPathComponent(name, isDirectory: true)
            sources = (listedFrames?(view) ?? []).map { URL(fileURLWithPath: $0, isDirectory: false) }
        }
        PhotoFolder.register(list: folder, sources: sources)
        return folder
    }

    /// A whole Archive's list.
    func viewFolder(for archive: Archive) -> URL { viewFolder(for: .archive(archive.id)) }

    /// What the list named `directory` shows, if it's one of these.
    func view(of directory: URL?) -> LabView? {
        guard let directory else { return nil }
        let base = self.directory.appendingPathComponent("Views", isDirectory: true).labStandardized.path
        let path = directory.labStandardized.path
        guard path.hasPrefix(base + "/") else { return nil }
        let parts = path.dropFirst(base.count + 1).split(separator: "/").map(String.init)
        switch parts.first {
        case "all" where parts.count == 1: return .all
        case "last-import" where parts.count == 1: return .lastImport
        case "picks" where parts.count == 1: return .picks
        case "found" where parts.count == 1: return .found
        case "date" where parts.count == 2: return SmartRule.period(parts[1]) != nil ? .day(parts[1]) : nil
        case "box" where parts.count == 2:
            return UUID(uuidString: parts[1]).flatMap { box($0) != nil ? .box($0) : nil }
        case "roll" where parts.count == 3:
            guard let box = UUID(uuidString: parts[1]), let id = UUID(uuidString: parts[2]), roll(id, in: box) != nil else { return nil }
            return .roll(id, box: box)
        case "folder" where parts.count > 2:
            guard let id = UUID(uuidString: parts[1]), archive(id) != nil else { return nil }
            return .folder("/" + parts.dropFirst(2).joined(separator: "/"), archive: id)
        default:
            guard parts.count == 1, let id = UUID(uuidString: parts[0]), archive(id) != nil else { return nil }
            return .archive(id)
        }
    }

    /// The Archive whose whole list is `directory`.
    func archive(viewFolder directory: URL?) -> Archive? {
        guard case .archive(let id)? = view(of: directory) else { return nil }
        return archive(id)
    }

    /// The Archive and Folder whose folder is `directory`, exactly (an entry of the catalogue).
    func find(folder directory: URL?) -> (archive: Archive, entry: ArchiveFolder)? {
        guard let path = directory?.labStandardized.path else { return nil }
        for archive in archives {
            if let entry = archive.folders.first(where: { $0.folder == path }) { return (archive, entry) }
        }
        return nil
    }

    /// A Folder, found again by its bookmark if it moved; the path is then brought up to date.
    func resolve(_ entry: ArchiveFolder, in archive: UUID) -> URL? {
        if VolumeReach.exists(entry.folder) { return entry.url }
        // A disk that doesn't answer isn't searched; nor is a disk mounted, or a question asked, to find a Folder.
        guard !VolumeReach.isSilent(entry.folder) else { return nil }
        var stale = false
        guard let bookmark = entry.bookmark,
              let url = try? URL(resolvingBookmarkData: bookmark, options: [.withoutUI, .withoutMounting], relativeTo: nil, bookmarkDataIsStale: &stale),
              VolumeReach.exists(url.path) else { return nil }
        updateFolder(entry.id, in: archive) { $0.folder = url.labStandardized.path }
        return url
    }

    // MARK: Counts

    @ObservationIgnored var sidecars: SidecarStore?

    /// The counts the catalogue's index gives without reading the disk, by folder path: only the folders it knows
    /// (`CatalogIndex.stats`).
    @ObservationIgnored var knownStats: (([String]) async -> [String: FolderStats])?
    @ObservationIgnored private var countingAll: Task<Void, Never>?
    @ObservationIgnored private var recounting: Task<Void, Never>?

    /// Counts every Folder: from the catalogue's index where it knows the folder, from the disk otherwise.
    /// `onlyKnown`: the index changed; the Folders it doesn't know keep their counts.
    func countAll(onlyKnown: Bool = false) {
        let entries = archives.flatMap(\.folders)
        guard let knownStats else {
            if !onlyKnown { for entry in entries { count(entry) } }
            return
        }
        // A recount after the index changed doesn't stop a full count, which still has Folders to read from the disk.
        let task = onlyKnown ? recounting : countingAll
        task?.cancel()
        let next = Task { [weak self] in
            let known = await knownStats(entries.map(\.folder))
            guard !Task.isCancelled, let self else { return }
            for entry in entries {
                if let counted = known[entry.folder] { self.counted(entry, counted, card: !onlyKnown) }
                else if !onlyKnown { self.count(entry) }
            }
        }
        if onlyKnown { recounting = next } else { countingAll = next }
    }

    /// A Folder's counts known without listing it; its card is still read (it may have changed on the disk).
    private func counted(_ entry: ArchiveFolder, _ counted: FolderStats, card: Bool) {
        if stats[entry.id] != counted { stats[entry.id] = counted }
        guard card else { return }
        let url = entry.url, id = entry.id
        counting[id]?.cancel()
        counting[id] = Task { [weak self] in
            let card = await Task.detached(priority: .utility) { FolderCardFile.read(in: url) }.value
            guard !Task.isCancelled else { return }
            self?.reconcile(id, card: card)
        }
    }

    /// Counts a Folder's photographs and marks off the main thread. A read that failed for a passing reason
    /// (the Mac out of files to open during a big import, a share slow to answer) keeps the count shown and is
    /// tried again a little later: the Folder isn't missing.
    func count(_ entry: ArchiveFolder, attempt: Int = 0) {
        counting[entry.id]?.cancel()
        let store = sidecars, url = entry.url, id = entry.id
        counting[id] = Task { [weak self] in
            // A count started again (a Folder filling during an import) stops the one before: they'd only queue on the disk.
            let stop = StopFlag()
            let reading = Task.detached(priority: .utility) { () -> (FolderStats, FolderCardFile?)? in
                guard let counted = Self.readStats(of: url, store: store, stop: stop.isSet) else { return nil }
                return (counted, counted.missing ? nil : FolderCardFile.read(in: url))
            }
            let read = await withTaskCancellationHandler { await reading.value } onCancel: { stop.set() }
            guard !Task.isCancelled, let self else { return }
            guard let read else {
                guard attempt < Self.recountDelays.count else { return }
                try? await Task.sleep(for: Self.recountDelays[attempt])
                guard !Task.isCancelled else { return }
                if let entry = self.archives.lazy.flatMap(\.folders).first(where: { $0.id == id }) { self.count(entry, attempt: attempt + 1) }
                return
            }
            let (counted, card) = read
            if self.stats[id] != counted { self.stats[id] = counted }
            if !counted.missing { self.reconcile(id, card: card) }
        }
    }

    /// The waits before a Folder whose read failed for a passing reason is counted again.
    nonisolated static let recountDelays: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]

    /// A folder's photographs and those of every folder under it; missing when it can't be read.
    nonisolated static func stats(of folder: URL, store: SidecarStore?) -> FolderStats {
        readStats(of: folder, store: store) ?? FolderStats(missing: true)
    }

    /// `stats(of:store:)`, or nil when the read failed for a passing reason (`FileLimit.isTransient`): not known yet.
    nonisolated static func readStats(of folder: URL, store: SidecarStore?, stop: @escaping @Sendable () -> Bool = { false }) -> FolderStats? {
        // A disk that doesn't answer isn't waited for; it's counted again when it answers (`VolumeReach`).
        guard VolumeReach.answers(folder.path) else { return FolderStats(missing: true) }
        let listing: (photos: [PhotoFile], sidecars: [String: PhotoFile])
        do { listing = try PhotoFolder.listing(in: folder) } catch where FileLimit.isTransient(error) { return nil } catch { return FolderStats(missing: true) }
        var stats = FolderStats()
        func add(_ listing: (photos: [PhotoFile], sidecars: [String: PhotoFile]), prefix: String) {
            stats.total += listing.photos.count
            stats.names += listing.photos.map { prefix + $0.name }
            guard let store else { return }
            // Read a few at a time: on a share, one after another, each read waits for the one before.
            let marked = listing.photos.filter { listing.sidecars[PhotoFolder.sidecarKey($0.url)] != nil }
            for case let sidecar?? in ParallelLooks.mapNow(marked, stop: stop, { try? store.read(photo: $0.url) }) {
                let summary = sidecar.summary
                if summary.flag == .pick { stats.picks += 1 }
                if summary.flag == .reject { stats.rejects += 1 }
                if summary.edited { stats.edited += 1 }
                // Every version counts: a frame developed on two films is found by either.
                for film in Set(sidecar.variants.compactMap { $0.edits?["film"].string }.filter { !$0.isEmpty }) { stats.films[film, default: 0] += 1 }
                for word in summary.words.keywords { stats.keywords[word, default: 0] += 1 }
            }
        }
        add(listing, prefix: "")
        for sub in FolderTrees.read(folder)?.all.dropFirst() ?? [] where sub.photos > 0 {
            if stop() { return nil }
            guard let inner = try? PhotoFolder.listing(in: sub.url) else { continue }
            add(inner, prefix: String(sub.url.path.dropFirst(folder.labStandardized.path.count + 1)) + "/")
        }
        return stop() ? nil : stats
    }
}

// MARK: Undoing one gesture

/// What Undo puts back. A gesture is undone as a change, not as a whole catalogue: each part it touched
/// (the removed photographs, the stacks, the Archives, the Boxes) goes back as it was before it, and what the catalogue
/// gained since by other means (an import adds Folders, keeps photographs out, files them in a Box, stacks bursts) stays.
extension CatalogStore.Snapshot {
    /// `current` with the change from `after` to `before` made: the gesture that went from `before` to `after`, undone.
    /// Called with the two swapped, it is done again (Redo).
    static func reverting(_ current: Self, from after: Self, to before: Self) -> Self {
        Self(boxes: reverting(boxes: current.boxes, from: after.boxes, to: before.boxes),
             archives: reverting(archives: current.archives, from: after.archives, to: before.archives),
             removed: current.removed.subtracting(after.removed.subtracting(before.removed))
                .union(before.removed.subtracting(after.removed)),
             stacks: reverting(current.stacks, from: after.stacks, to: before.stacks))
    }

    /// Things kept by identity: those the gesture made go, those it took away come back (where they were, as near as
    /// can be), those it changed are as they were before it; the others, and those made since, stay as they are now.
    static func reverting<T: Identifiable & Equatable>(_ current: [T], from after: [T], to before: [T],
                                                     merge: (_ now: T, _ after: T, _ before: T) -> T = { _, _, before in before }) -> [T] {
        guard after != before else { return current }
        let afterByID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result: [T] = []
        for item in current {
            if let old = beforeByID[item.id] {
                if let new = afterByID[item.id], new != old { result.append(merge(item, new, old)) } else { result.append(item) }
            } else if afterByID[item.id] == nil {
                result.append(item)
            }
        }
        let present = Set(result.map(\.id))
        for (index, old) in before.enumerated() where afterByID[old.id] == nil && !present.contains(old.id) {
            // After the one it followed before the gesture, if it's still there.
            let previous = index > 0 ? before[index - 1].id : nil
            let at = previous.flatMap { id in result.firstIndex { $0.id == id }.map { $0 + 1 } } ?? (index == 0 ? 0 : result.count)
            result.insert(old, at: at)
        }
        return result
    }

    /// The Archives: a field the gesture changed (a name, an order, its Folders) goes back; the rest is as it is now.
    /// An Archive made or removed since is left as it is.
    static func reverting(archives current: [Archive], from after: [Archive], to before: [Archive]) -> [Archive] {
        guard after != before else { return current }
        let afterByID = Dictionary(after.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let beforeByID = Dictionary(before.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var result = current.map { now -> Archive in
            guard let old = beforeByID[now.id], let new = afterByID[now.id], old != new else { return now }
            var archive = now
            if new.name != old.name { archive.name = old.name }
            if new.notes != old.notes { archive.notes = old.notes }
            if new.archived != old.archived { archive.archived = old.archived }
            if new.order != old.order { archive.order = old.order }
            archive.folders = reverting(now.folders, from: new.folders, to: old.folders) { now, new, old in
                var entry = now
                if new.name != old.name { entry.name = old.name }
                if new.folder != old.folder { entry.folder = old.folder; entry.bookmark = old.bookmark }
                if new.film != old.film { entry.film = old.film }
                if new.camera != old.camera { entry.camera = old.camera }
                if new.notes != old.notes { entry.notes = old.notes }
                return entry
            }
            return archive
        }
        // The Archives' order in the sidebar, when the gesture moved them: as the catalogue reads it (`load`).
        if after.map(\.id) != before.map(\.id) || after.map(\.order) != before.map(\.order) {
            result.sort { ($0.order ?? Int.max, $0.createdAt) < ($1.order ?? Int.max, $1.createdAt) }
        }
        return result
    }

    /// The Boxes as they were before the gesture, with the photographs put in a Box or Roll, or taken out, since (an
    /// import filing them) done again on them; and the Boxes and Rolls made since, kept.
    static func reverting(boxes current: [LabBox], from after: [LabBox], to before: [LabBox]) -> [LabBox] {
        guard after != before else { return current }
        guard current != after else { return before }
        let afterLists = frameLists(after), currentLists = frameLists(current), known = ids(of: after).union(ids(of: before))
        func replay(_ frames: [String], _ id: UUID) -> [String] {
            guard let then = afterLists[id], let now = currentLists[id], then != now else { return frames }
            let gone = Set(then).subtracting(now), had = Set(then)
            var kept = frames.filter { !gone.contains($0) }
            for frame in now where !had.contains(frame) && !kept.contains(frame) { kept.append(frame) }
            return kept
        }
        func rebuild(_ box: LabBox) -> LabBox {
            var box = box
            box.frames = replay(box.frames, box.id)
            box.rolls = box.rolls.map { roll in var roll = roll; roll.frames = replay(roll.frames, roll.id); return roll }
            box.boxes = box.boxes.map(rebuild)
            return box
        }
        var result = before.map(rebuild)
        // Boxes and Rolls made since: in the Box they were made in, if it's there; a Box on top otherwise.
        func adopt(_ box: LabBox, parent: UUID?) {
            if !known.contains(box.id) {
                if let parent, let index = result.indices.first(where: { result[$0].path(to: parent) != nil }) {
                    _ = result[index].change(parent) { $0.boxes.append(box) }
                } else { result.append(box) }
                return
            }
            for roll in box.rolls where !known.contains(roll.id) {
                if let index = result.indices.first(where: { result[$0].path(to: box.id) != nil }) {
                    _ = result[index].change(box.id) { $0.rolls.append(roll) }
                }
            }
            for inner in box.boxes { adopt(inner, parent: box.id) }
        }
        for box in current { adopt(box, parent: nil) }
        return result
    }

    private static func frameLists(_ boxes: [LabBox]) -> [UUID: [String]] {
        var lists: [UUID: [String]] = [:]
        for box in boxes.flatMap(\.all) {
            lists[box.id] = box.frames
            for roll in box.rolls { lists[roll.id] = roll.frames }
        }
        return lists
    }

    private static func ids(of boxes: [LabBox]) -> Set<UUID> {
        Set(boxes.flatMap(\.all).flatMap { [$0.id] + $0.rolls.map(\.id) })
    }
}

/// Says a piece of work running off the main thread to stop, from a task's cancellation.
final class StopFlag: Sendable {
    private let stopped = OSAllocatedUnfairLock(initialState: false)
    func set() { stopped.withLock { $0 = true } }
    var isSet: @Sendable () -> Bool { { [stopped] in stopped.withLock { $0 } } }
}
