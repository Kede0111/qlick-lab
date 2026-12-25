import CryptoKit
import Foundation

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
