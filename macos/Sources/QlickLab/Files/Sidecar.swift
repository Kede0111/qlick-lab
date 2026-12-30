import Foundation
import os

// Each photo's rating, flag and edits live in a small JSON file beside it,
// named after the photo's full file name: `IMG_0412.CR3.qlick`. The format is
// JSON with a schema number under the key `qlick`; keys a version doesn't
// know are kept as found.

extension JSONValue {
    /// `self` with `changes` laid over it: objects merge key by key, anything
    /// else is replaced whole. Keys `self` lacks are kept, so the engine's
    /// defaults (`restoring`) decide later whether they still mean anything.
    func overlaid(with changes: JSONValue) -> JSONValue {
        guard case .object(var base) = self, case .object(let values) = changes else { return changes }
        for (key, value) in values { base[key] = base[key].map { $0.overlaid(with: value) } ?? value }
        return .object(base)
    }

    /// What `self` changes from `base`, compared exactly so that reading the
    /// change back gives the same values bit for bit: objects recurse, any
    /// other value is kept whole when it differs. Nil when nothing does.
    func changes(from base: JSONValue) -> JSONValue? {
        if case .object(let values) = self, case .object(let defaults) = base {
            var changed: [String: JSONValue] = [:]
            for (key, value) in values {
                if let fallback = defaults[key] {
                    if let change = value.changes(from: fallback) { changed[key] = change }
                } else {
                    changed[key] = value
                }
            }
            return changed.isEmpty ? nil : .object(changed)
        }
        return self == base ? nil : self
    }

    /// The parts of `self`, a stored change, under keys that none of `known`
    /// has at that place: what a newer version stored and this one can't
    /// read, to be written back unchanged.
    func unknown(to known: [JSONValue]) -> JSONValue? {
        guard case .object(let values) = self else { return nil }
        var kept: [String: JSONValue] = [:]
        for (key, value) in values {
            let children = known.compactMap { node -> JSONValue? in
                if case .object(let object) = node { return object[key] }
                return nil
            }
            if children.isEmpty { kept[key] = value } else if let deeper = value.unknown(to: children) { kept[key] = deeper }
        }
        return kept.isEmpty ? nil : .object(kept)
    }

    var object: [String: JSONValue]? { if case .object(let v) = self { return v }; return nil }
    /// A whole number, or nil.
    var integer: Int? {
        guard case .number(let v) = self, v.rounded() == v, abs(v) < 1e15 else { return nil }
        return Int(v)
    }
}

/// The frozen defaults a sidecar's edits are stored against
/// (`data/sidecar-defaults/v<n>.json`). A diff only means something against
/// the defaults it was saved with, so a release that changes a default ships
/// a new table and never edits an old one; `SidecarDefaultsTests` hashes each.
struct SidecarDefaults: Equatable, Sendable {
    /// New sidecars get this version.
    static let latest = 1

    let version: Int
    let film: String
    let paper: String
    let params: JSONValue
    let border: JSONValue
    let crop: JSONValue

    static func url(version: Int, data: URL) -> URL {
        data.appendingPathComponent("sidecar-defaults/v\(version).json")
    }

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var tables: [String: SidecarDefaults] = [:]
    }
    private static let cache = Cache()

    /// Read once per data folder and version.
    static func load(version: Int, data: URL) throws -> SidecarDefaults {
        let file = url(version: version, data: data)
        cache.lock.lock()
        if let table = cache.tables[file.path] { cache.lock.unlock(); return table }
        cache.lock.unlock()
        let table = try SidecarDefaults(json: JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file)), version: version)
        cache.lock.lock(); cache.tables[file.path] = table; cache.lock.unlock()
        return table
    }

    init(json: JSONValue, version: Int) throws {
        guard json["defaultsVersion"].integer == version, case .string(let film) = json["film"], case .string(let paper) = json["paper"],
              case .object = json["params"], case .object = json["border"], case .object = json["crop"] else {
            throw EngineError(message: "The defaults table v\(version) is damaged. Reinstall Qlick Lab.")
        }
        self.version = version
        self.film = film; self.paper = paper
        params = json["params"]; border = json["border"]; crop = json["crop"]
    }
}

/// A photo's edits as saved: the parameters are the defaults table with the
/// stored changes laid over it, before the engine's own defaults fill in
/// what the table lacks (`EditorModel` does that).
struct SavedEdits: Equatable, Sendable {
    var state: EditState
    /// The stored brightness match was solved for these edits, so opening
    /// the photo doesn't solve it again.
    var matchSolved: Bool
}

/// One sidecar file, decoded. `raw` is the whole file, kept so that keys this
/// version doesn't know are written back unchanged.
struct PhotoSidecar: Equatable, Sendable {
    static let schema = 1
    /// The `.qsidecar` shared with QLab (docs/q-formats.md): Qlick Lab's format under the key `qsidecar`.
    static let fileExtension = "qsidecar"
    /// Before it: `.qlick`, schema under the key `qlick`. Still read, never written; left as it is.
    static let legacyExtension = "qlick"
    static let extensions: Set<String> = [fileExtension, legacyExtension]
    /// What a photograph's development may be kept in beside it, the one read first before the others: the lab's and
    /// QLab's, the lab's former one, QLab's former one. An import takes the first there is.
    static let companionExtensions = [fileExtension, legacyExtension, "qlab.json"]
    static let schemaKey = "qsidecar"
    static let maximumSize = 16 * 1_048_576

    /// A new file's top level.
    static func newTop(defaultsVersion: Int = SidecarDefaults.latest) -> [String: JSONValue] {
        [schemaKey: .number(Double(schema)), "defaultsVersion": .number(Double(defaultsVersion))]
    }

    /// The keys a file has with nothing of its own in it.
    static let plainKeys: Set<String> = [schemaKey, "qlick", "app", "defaultsVersion", "variants"]

    enum Flag: String, Sendable { case pick, reject }

    struct Variant: Equatable, Sendable {
        var id: String
        /// 0 (unrated) to 5 stars.
        var rating: Int
        var flag: Flag?
        /// The stored edits, as in the file; nil when none.
        var edits: JSONValue?
        /// Its colour label, keywords, title and caption.
        var words = PhotoWords()
    }

    var raw: JSONValue
    var defaultsVersion: Int
    var variants: [Variant]

    /// Why a sidecar isn't used. It is then never written over either.
    enum Problem: Error, Equatable, Sendable {
        case unreadable(String), newer, tooLarge

        func message(for photo: URL) -> String {
            let name = photo.lastPathComponent
            // A DNG without a sidecar keeps its edits inside it.
            let inside = DNGMetadata.isDNG(photo) && !FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path)
            let kept = inside ? "the edits saved inside it are left as they are" : "its edits file is left as it is"
            switch self {
            case .unreadable(let reason): return "The edits saved for \(name) couldn’t be read (\(reason)), so it opens with the defaults. \(kept.prefix(1).uppercased() + kept.dropFirst())."
            case .newer: return "\(name) was edited in a newer version of Qlick Lab, so it opens with the defaults. Update Qlick Lab to see its edits; \(kept)."
            case .tooLarge: return "The edits file of \(name) is too large to be one of Qlick Lab’s, so it opens with the defaults and the file is left as it is."
            }
        }
    }

    /// `IMG_0412.CR3` → `IMG_0412.CR3.qsidecar`: the same name in QLab, so its photographs come with their developments.
    static func url(for photo: URL) -> URL { photo.appendingPathExtension(fileExtension) }
    /// `IMG_0412.CR3` → `IMG_0412.CR3.qlick`, the former name.
    static func legacyURL(for photo: URL) -> URL { photo.appendingPathExtension(legacyExtension) }
    /// The hidden file a write goes through, which folder scans skip.
    static func temporaryURL(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appendingPathComponent(".\(url(for: photo).lastPathComponent).tmp")
    }

    init(raw: JSONValue) throws {
        guard case .object(let top) = raw else { throw Problem.unreadable("not a JSON object") }
        // `qsidecar`, or `qlick` in a file from before it (where `qlick` was the number).
        guard let schema = top[Self.schemaKey]?.integer ?? top["qlick"]?.integer else { throw Problem.unreadable("no schema") }
        guard schema <= Self.schema else { throw Problem.newer }
        guard schema >= 1 else { throw Problem.unreadable("schema \(schema)") }
        guard let version = top["defaultsVersion"]?.integer, version >= 1 else { throw Problem.unreadable("no defaults version") }
        guard version <= SidecarDefaults.latest else { throw Problem.newer }
        var variants: [Variant] = []
        for entry in top["variants"]?.array ?? [] {
            guard case .object(let fields) = entry, case .string(let id)? = fields["id"], !id.isEmpty,
                  !variants.contains(where: { $0.id == id }) else { throw Problem.unreadable("a variant without its own id") }
            let rating = fields["rating"]?.integer ?? 0
            guard (0...5).contains(rating) else { throw Problem.unreadable("rating \(rating)") }
            var flag: Flag?
            if case .string(let name)? = fields["flag"] {
                guard let known = Flag(rawValue: name) else { throw Problem.unreadable("flag “\(name)”") }
                flag = known
            }
            let edits = fields["edits"]
            if let edits, edits.object == nil { throw Problem.unreadable("edits that aren’t an object") }
            variants.append(Variant(id: id, rating: rating, flag: flag, edits: edits, words: PhotoWords(fields: fields)))
        }
        self.raw = raw
        defaultsVersion = version
        self.variants = variants
    }

    init(data: Data) throws {
        guard data.count <= Self.maximumSize else { throw Problem.tooLarge }
        guard let raw = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw Problem.unreadable("not JSON") }
        try self.init(raw: raw)
    }

    /// The file's bytes: sorted keys, so a file written twice with the same
    /// content is the same, which keeps sync services quiet.
    static func encode(_ raw: JSONValue) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(raw)
        data.append(10)
        return data
    }

    // MARK: Edits

    /// The edits keys this version reads and writes; others are kept as found.
    static let editKeys = ["film", "paper", "params", "crop", "border", "brightnessMatch"]

    /// The stored form of `state`: the film and paper always, and only what
    /// differs from `table` otherwise. The brightness match keeps its solved
    /// exposure, not what it was solved for: that is the edits themselves,
    /// so reading them back rebuilds it.
    static func encodeEdits(_ state: EditState, matchSolved: Bool, table: SidecarDefaults) -> JSONValue {
        var edits: [String: JSONValue] = ["film": .string(state.film), "paper": .string(state.paper)]
        var params = state.params
        // The settings of a lab's scan are written for a scan only: any other photograph's edits stay as they were.
        if !state.isScan, case .object(var sections) = params { sections["reprint"] = nil; params = .object(sections) }
        if let params = params.changes(from: table.params) { edits["params"] = params }
        if let crop = json(state.crop)?.changes(from: table.crop) { edits["crop"] = crop }
        if let border = json(state.border)?.changes(from: table.border) { edits["border"] = border }
        if let match = state.brightnessMatch {
            var stored: [String: JSONValue] = ["highlightLimited": .bool(match.highlightLimited)]
            if let ev = match.ev {
                stored["ev"] = .number(ev)
                if !matchSolved { stored["solved"] = .bool(false) }
            }
            edits["brightnessMatch"] = .object(stored)
        }
        return .object(edits)
    }

    static func decodeEdits(_ edits: JSONValue, table: SidecarDefaults) throws -> SavedEdits {
        guard case .object(let fields) = edits else { throw Problem.unreadable("edits that aren’t an object") }
        var state = EditState()
        func string(_ key: String, _ fallback: String) throws -> String {
            guard let value = fields[key] else { return fallback }
            guard case .string(let text) = value, !text.isEmpty else { throw Problem.unreadable("\(key) isn’t a name") }
            return text
        }
        state.film = try string("film", table.film)
        state.paper = try string("paper", table.paper)
        state.params = table.params.overlaid(with: fields["params"] ?? .object([:]))
        guard let crop = decode(CropSettings.self, table.crop.overlaid(with: fields["crop"] ?? .object([:]))) else { throw Problem.unreadable("crop") }
        guard let border = decode(BorderSettings.self, table.border.overlaid(with: fields["border"] ?? .object([:]))) else { throw Problem.unreadable("border") }
        state.crop = crop
        state.border = border
        var solved = false
        if let stored = fields["brightnessMatch"] {
            guard case .object(let match) = stored else { throw Problem.unreadable("brightness match") }
            var ev: Double?
            if let value = match["ev"] {
                guard case .number(let number) = value, number.isFinite, (-3...3).contains(number) else { throw Problem.unreadable("brightness match") }
                ev = number
            }
            state.brightnessMatch = BrightnessMatch(ev: ev, inputs: nil, highlightLimited: match["highlightLimited"]?.bool ?? false)
            solved = ev != nil && match["solved"] != .bool(false)
        }
        do { try state.validate() } catch { throw Problem.unreadable("edits out of range") }
        return SavedEdits(state: state, matchSolved: solved)
    }

    private static func json<T: Encodable>(_ value: T) -> JSONValue? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode(JSONValue.self, from: $0) }
    }
    private static func decode<T: Decodable>(_ type: T.Type, _ value: JSONValue) -> T? {
        (try? JSONEncoder().encode(value)).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}

/// A change to one variant of a sidecar, applied to the file as it is on
/// disk when written, so a rating set by another app or Mac meanwhile stays.
/// Only the fields it sets change.
struct SidecarPatch: Equatable, Sendable {
    var variant: String
    /// The file's first variant, whatever its id, and a new one with
    /// `variant`'s id only if it has none: for a photograph that had no
    /// sidecar when it opened, whose file another app may have made since.
    var primary = false
    /// The variant's new stored edits (`.some(nil)` removes them); nil leaves them.
    var edits: JSONValue?? = nil
    /// The new rating, 0 to 5; nil leaves it.
    var rating: Int? = nil
    /// The new flag (`.some(nil)` unflags); nil leaves it.
    var flag: PhotoSidecar.Flag?? = nil
    /// The new colour label (`.some(nil)` takes it off); nil leaves it.
    var label: ColorLabel?? = nil
    /// The new keywords (empty: none); nil leaves them.
    var keywords: [String]? = nil
    /// The new title and caption (empty: none); nil leaves them.
    var title: String? = nil
    var caption: String? = nil
    /// The name of the recipe applied last (`.some(nil)` forgets it); nil leaves it.
    var recipe: String?? = nil
    /// What the writer's own version knows of each stored group (`params`,
    /// `crop`, `border`): the defaults table, and for the parameters also the
    /// engine's defaults. Stored values outside them are a newer version's
    /// and stay.
    var known: [String: [JSONValue]] = [:]
    /// The whole file instead (`.some(nil)` removes it): undoing a change to
    /// several photographs puts their files back as they were.
    var replacement: JSONValue?? = nil
    /// Changes nothing unless the variant's stored edits are still these: a
    /// match solved in the background never lands on edits made since.
    var onlyIfEdits: JSONValue?? = nil
    /// The table `edits` is stored against; a new file gets it.
    var defaultsVersion: Int
    var app: String

    /// Whether the change gives a variant something to hold.
    private var adds: Bool {
        (edits ?? nil) != nil || (rating ?? 0) > 0 || (flag ?? nil) != nil || (label ?? nil) != nil || !(keywords ?? []).isEmpty
            || !(title ?? "").isEmpty || !(caption ?? "").isEmpty || (recipe ?? nil) != nil
    }

    /// The file after this change, or nil to remove it: a single variant with
    /// nothing in it and nothing else in the file means the photo has no
    /// rating, flag or edits left.
    func applied(to raw: JSONValue?) throws -> JSONValue? {
        if let replacement { return replacement }
        var top = raw?.object ?? PhotoSidecar.newTop(defaultsVersion: defaultsVersion)
        if raw != nil {
            // Decoding checks the schema and versions: a newer file is never written over.
            let sidecar = try PhotoSidecar(raw: .object(top))
            // Ratings and flags don't depend on the table; edits are stored against it.
            if edits != nil, sidecar.defaultsVersion != defaultsVersion {
                throw PhotoSidecar.Problem.unreadable("its defaults version changed while it was open")
            }
        }
        var variants = top["variants"]?.array ?? []
        var index = primary && !variants.isEmpty ? 0 : variants.firstIndex { $0["id"] == .string(variant) }
        if index == nil {
            guard adds else { return raw }
            variants.append(.object(["id": .string(variant)]))
            index = variants.count - 1
        }
        top["app"] = .string(app)
        // Written as a .qsidecar: the schema under its new key (a former file's number goes).
        if top["qlick"]?.integer != nil { top["qlick"] = nil }
        top[PhotoSidecar.schemaKey] = .number(Double(PhotoSidecar.schema))
        var fields = variants[index!].object ?? [:]
        if let expected = onlyIfEdits, fields["edits"] != expected { return raw }
        if let edits {
            let previous = fields["edits"]?.object ?? [:]
            // Keep what this version doesn't know, then lay what it does over it.
            var stored = previous.filter { !PhotoSidecar.editKeys.contains($0.key) }
            for (group, known) in known {
                if let unknown = previous[group]?.unknown(to: known) { stored[group] = unknown }
            }
            for (key, value) in edits?.object ?? [:] {
                stored[key] = stored[key].map { $0.overlaid(with: value) } ?? value
            }
            fields["edits"] = stored.isEmpty ? nil : .object(stored)
        }
        if let rating { fields["rating"] = rating > 0 ? .number(Double(min(rating, 5))) : nil }
        if let flag { fields["flag"] = flag.map { .string($0.rawValue) } }
        if let label { fields["label"] = label.map { .string($0.rawValue) } }
        if let keywords {
            let clean = PhotoWords.clean(keywords)
            fields["keywords"] = clean.isEmpty ? nil : .array(clean.map(JSONValue.string))
        }
        for (key, text) in [("title", title), ("caption", caption)] {
            guard let text else { continue }
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            fields[key] = trimmed.isEmpty ? nil : .string(trimmed)
        }
        if let recipe {
            fields["recipe"] = recipe.map { .string($0) }
            // QLab's reference names the recipe applied before: it goes with the name it stood beside.
            fields["recipeRef"] = nil
        }
        variants[index!] = .object(fields)
        top["variants"] = .array(variants)
        let plain = variants.count == 1 && Set(fields.keys) == ["id"] && Set(top.keys).isSubset(of: PhotoSidecar.plainKeys)
        return plain ? nil : .object(top)
    }
}

/// A change made to a photograph's sidecar with others': the file as it was, and as it was left. Undone, it takes back
/// what it changed and nothing else: what has been edited since stays.
struct SidecarChange: Equatable, Sendable {
    var before: JSONValue?
    var after: JSONValue?

    /// The file `now`, without this change. `plain`: the edits a photograph without any is developed with, as they'd be
    /// stored; one that had none, edited since, is left with its new edits over them.
    func undone(in now: JSONValue?, plain: JSONValue? = nil) -> JSONValue? {
        if now == after { return before }
        guard before != after, var top = now?.object else { return now }
        func variants(_ file: JSONValue?) -> [JSONValue] { file?["variants"].array ?? [] }
        let were = variants(before), left = variants(after)
        func same(_ list: [JSONValue], _ id: JSONValue) -> JSONValue? { list.first { $0["id"] == id } }
        var kept: [JSONValue] = []
        for variant in variants(now) {
            let id = variant["id"]
            guard let after = same(left, id) else { kept.append(variant); continue }
            // A version the change made goes with it, whatever it became; the photograph's own first one stays.
            if same(were, id) == nil, !were.isEmpty || left.first?["id"] != id { continue }
            kept.append(Self.variant(variant, before: same(were, id) ?? .object(["id": id]), after: after, plain: plain))
        }
        // One the change removed comes back in its place.
        for (index, variant) in were.enumerated() where same(left, variant["id"]) == nil && same(kept, variant["id"]) == nil {
            kept.insert(variant, at: min(index, kept.count))
        }
        top["variants"] = .array(kept)
        let bare = kept.allSatisfy { Set($0.object?.keys ?? [:].keys) == ["id"] }
        return before == nil && bare && Set(top.keys).isSubset(of: PhotoSidecar.plainKeys) ? nil : .object(top)
    }

    private static func variant(_ now: JSONValue, before: JSONValue, after: JSONValue, plain: JSONValue?) -> JSONValue {
        guard var fields = undone(now, before: before, after: after)?.object else { return now }
        let edits = now.object?["edits"], were = before.object?["edits"], left = after.object?["edits"]
        if let edits, edits != left, were != left { fields["edits"] = undone(edits, before: were ?? plain, after: left ?? plain) }
        return .object(fields)
    }

    /// `now` with what differs between `before` and `after` as it was, where it's still as it was left.
    private static func undone(_ now: JSONValue?, before: JSONValue?, after: JSONValue?) -> JSONValue? {
        if before == after { return now }
        if now == after { return before }
        guard var fields = now?.object, before?.object != nil || after?.object != nil else { return now }
        let were = before?.object ?? [:], left = after?.object ?? [:]
        for key in Set(were.keys).union(left.keys) { fields[key] = undone(fields[key], before: were[key], after: left[key]) }
        return fields.isEmpty && before == nil ? nil : .object(fields)
    }
}

/// What was done to several photographs' sidecars, each one's changes in their order.
typealias SidecarChanges = [URL: [SidecarChange]]

extension SidecarChanges {
    mutating func note(_ photo: URL, before: JSONValue?, after: JSONValue?) {
        guard before != after else { return }
        // One right after the other is a single change; an edit made in between belongs to neither.
        if let last = self[photo]?.last, last.after == before { self[photo]![self[photo]!.count - 1].after = after }
        else { self[photo, default: []].append(SidecarChange(before: before, after: after)) }
    }

    /// `patch` made right after `photo`'s last change, and part of it.
    mutating func note(_ photo: URL, _ patch: SidecarPatch?) {
        guard let patch, let last = self[photo]?.last, let after = try? patch.applied(to: last.after) as JSONValue?? else { return }
        note(photo, before: last.after, after: after)
    }

    mutating func follow(_ later: SidecarChanges) {
        for (photo, changes) in later { for change in changes { note(photo, before: change.before, after: change.after) } }
    }
}

/// An undo step of changes to several photographs, which what comes after (each one's own balance) can still join.
@MainActor final class SidecarUndo {
    var changes: SidecarChanges
    /// Taken back: nothing more joins it.
    var undone = false
    init(_ changes: SidecarChanges) { self.changes = changes }
}

/// Reads and writes photos' sidecars. Writes run one at a time, away from
/// the main actor; a read sees the changes still waiting to be written.
final class SidecarStore: Sendable {
    /// Off for benchmarks, which must not leave files beside their photo.
    let writes: Bool
    /// Where a DNG's changes go, asked at each write.
    let storage: @Sendable () -> SidecarStorage
    private let queue = Queue()

    init(writes: Bool = true, storage: @escaping @Sendable () -> SidecarStorage = { SidecarStorage.current }) {
        self.writes = writes
        self.storage = storage
    }

    /// The app's store; none under XCTest, whose models must not write
    /// beside the user's photos (tests that check sidecars make their own).
    static let forApp: SidecarStore? = NSClassFromString("XCTestCase") != nil ? nil
        : SidecarStore(writes: ProcessInfo.processInfo.environment["SPEKTRAFILM_BENCHMARK_PHOTO"] == nil)

    private final class Queue: @unchecked Sendable {
        private let lock = NSLock()
        private var pending: [URL: [SidecarPatch]] = [:]
        private var stamps: [URL: Int] = [:]
        private var running: Task<Void, Never>?

        func patches(for photo: URL) -> [SidecarPatch] { lock.withLock { pending[photo] ?? [] } }
        func add(_ patch: SidecarPatch, for photo: URL) { lock.withLock { pending[photo, default: []].append(patch); stamps[photo, default: 0] += 1 } }
        func stamp(of photo: URL) -> Int { lock.withLock { stamps[photo] ?? 0 } }
        var all: [URL: [SidecarPatch]] { lock.withLock { pending } }
        /// Drops the first `count` patches of `photo`, which have been written.
        func written(_ count: Int, for photo: URL) {
            lock.withLock {
                guard let waiting = pending[photo] else { return }
                pending[photo] = waiting.count > count ? Array(waiting.dropFirst(count)) : nil
            }
        }
        /// Runs `work` after every earlier flush.
        func chain(_ work: @escaping @Sendable () async -> [URL: String]) -> Task<[URL: String], Never> {
            lock.withLock {
                let previous = running
                let task = Task.detached(priority: .utility) { () -> [URL: String] in
                    await previous?.value
                    return await work()
                }
                running = Task { _ = await task.value }
                return task
            }
        }
    }

    /// The sidecar as it will be once queued changes are written. Nil when
    /// the photo has none. Small enough to read on the main actor.
    func read(photo: URL) throws -> PhotoSidecar? {
        guard let raw = try readPending(photo: photo) else { return nil }
        return try PhotoSidecar(raw: raw)
    }

    /// The file's JSON as it will be once queued changes are written; nil if
    /// there'll be none.
    func readPending(photo: URL) throws -> JSONValue? {
        let patches = queue.patches(for: photo.labStandardized)
        var raw = try Self.readRaw(photo: photo)
        for patch in patches { raw = try patch.applied(to: raw) }
        return raw
    }

    /// The photograph's sidecar JSON, or nil if there's none: its `.qlick`
    /// file, or for a DNG without one, what its XMP holds.
    static func readRaw(photo: URL) throws -> JSONValue? {
        if let raw = try readQlick(photo: photo) { return raw }
        guard DNGMetadata.isDNG(photo) else { return nil }
        countOpen()
        return try DNGMetadata.sidecar(of: photo)
    }

    #if DEBUG
    /// Files opened to read sidecars (a DNG's XMP included), for the tests that check a folder opens from what the
    /// lab already knows.
    static let opened = OSAllocatedUnfairLock(initialState: 0)
    private static func countOpen() { opened.withLock { $0 += 1 } }
    #else
    @inline(__always) private static func countOpen() {}
    #endif

    /// The `.qsidecar` file's JSON, else the former `.qlick` file's, or nil if there's neither.
    static func readQlick(photo: URL) throws -> JSONValue? {
        if let raw = try readFile(PhotoSidecar.url(for: photo)) { return raw }
        return try readFile(PhotoSidecar.legacyURL(for: photo))
    }

    private static func readFile(_ file: URL) throws -> JSONValue? {
        countOpen()
        let data: Data
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            data = try handle.read(upToCount: PhotoSidecar.maximumSize + 1) ?? Data()
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch let error as NSError where error.domain == NSPOSIXErrorDomain && error.code == Int(ENOENT) {
            return nil
        } catch where FileLimit.isTransient(error) {
            // Not the file's fault: tried again later (`flush`).
            throw error
        } catch {
            throw PhotoSidecar.Problem.unreadable(error.localizedDescription)
        }
        return try PhotoSidecar(data: data).raw
    }

    /// How many photographs have changes still to write.
    var pendingCount: Int { queue.all.count }

    /// Whether `photo` has changes still to write.
    func isPending(_ photo: URL) -> Bool { !queue.patches(for: photo.labStandardized).isEmpty }

    /// Changes with each change queued for `photo`: the same before and after a read, it's still what was read.
    func stamp(of photo: URL) -> Int { queue.stamp(of: photo.labStandardized) }

    /// Queues `patch`; `flush` writes it.
    func enqueue(_ patch: SidecarPatch, for photo: URL) {
        queue.add(patch, for: photo.labStandardized)
    }

    /// The waits before each new try of a write that failed for a passing reason (`FileLimit.isTransient`).
    nonisolated(unsafe) static var retryDelays: [Duration] = [.milliseconds(500), .seconds(1), .seconds(2), .seconds(4)]

    /// Writes every queued change, oldest first, and returns the photos whose
    /// sidecar couldn't be written, with the reason. A change the file refuses
    /// (a read-only folder, a newer sidecar) is dropped; one that failed for a
    /// passing reason (too many files open, a share that didn't answer) is tried
    /// again a few times, and if it still fails stays queued for the next flush.
    @discardableResult func flush() async -> [URL: String] {
        await queue.chain { [queue, self] in
            var failures: [URL: String] = [:]
            let storage = self.storage()
            var delays = Self.retryDelays[...]
            while true {
                var again = false
                // In the order of their names: the order an import's photographs come in, and have their proxies made.
                for (photo, patches) in queue.all.sorted(by: { $0.key.path.localizedStandardCompare($1.key.path) == .orderedAscending }) {
                    do {
                        try Self.write(patches, photo: photo, storage: storage)
                        failures[photo] = nil
                    } catch where FileLimit.isTransient(error) {
                        failures[photo] = error.localizedDescription
                        again = true
                        continue
                    } catch {
                        failures[photo] = error.localizedDescription
                    }
                    queue.written(patches.count, for: photo)
                }
                guard again, let delay = delays.popFirst() else { break }
                try? await Task.sleep(for: delay)
            }
            return failures
        }.value
    }

    /// Applies `patches` to the sidecar as it is on disk and writes it: into
    /// a DNG's XMP when they're kept there, removing a `.qlick` file it had
    /// (its edits go with it); otherwise to the `.qlick` file, through a
    /// hidden temporary file and a rename, removed once nothing is left.
    private static func write(_ patches: [SidecarPatch], photo: URL, storage: SidecarStorage) throws {
        var raw: JSONValue?
        do {
            raw = try readRaw(photo: photo)
            for patch in patches { raw = try patch.applied(to: raw) }
        } catch let problem as PhotoSidecar.Problem {
            throw EngineError(message: problem.message(for: photo))
        }
        let file = PhotoSidecar.url(for: photo)
        if DNGMetadata.isDNG(photo) {
            if storage == .insideDNG {
                do {
                    // The proxy is named after the file's size and date, which the XMP written into it
                    // changes; the pixels don't change (the write checks it), so the proxy follows.
                    let proxies = [false, true].map { PreviewStorage.proxyFile(for: photo, lensCorrection: $0) }
                    try DNGMetadata.write(raw, to: photo)
                    do { try FileManager.default.removeItem(at: PhotoSidecar.legacyURL(for: photo)) } catch CocoaError.fileNoSuchFile {}
                    for (lens, before) in zip([false, true], proxies) {
                        guard let before, let after = PreviewStorage.proxyFile(for: photo, lensCorrection: lens), after != before,
                              FileManager.default.fileExists(atPath: before.path) else { continue }
                        try? FileManager.default.removeItem(at: after)
                        try? FileManager.default.moveItem(at: before, to: after)
                    }
                    do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
                    return
                } catch {
                    // A DNG that can't take it (locked, another layout) keeps a .qlick file instead.
                    NSLog("Qlick Lab: %@ keeps a .qlick file: %@", photo.lastPathComponent, error.localizedDescription)
                }
            } else if raw == nil, (try? DNGMetadata.sidecar(of: photo)) ?? nil != nil {
                // An empty .qlick file, so what the DNG holds doesn't come back.
                raw = .object(PhotoSidecar.newTop().merging(["variants": .array([])]) { a, _ in a })
            }
        }
        // Everything cleared while a former .qlick is there: an empty .qsidecar, so the former state doesn't come back.
        if raw == nil, FileManager.default.fileExists(atPath: PhotoSidecar.legacyURL(for: photo).path) {
            raw = .object(PhotoSidecar.newTop().merging(["variants": .array([])]) { a, _ in a })
        }
        guard let raw else {
            do { try FileManager.default.removeItem(at: file) } catch CocoaError.fileNoSuchFile {}
            return
        }
        let temporary = PhotoSidecar.temporaryURL(for: photo)
        do {
            let data = try PhotoSidecar.encode(raw)
            // Never a file the lab would then refuse to read.
            guard data.count <= PhotoSidecar.maximumSize else { throw EngineError(message: "the edits of \(photo.lastPathComponent) are too large.") }
            // On the disk before it takes the place of the one there: a power cut leaves one or the other, whole.
            try data.write(to: temporary)
            let handle = try FileHandle(forWritingTo: temporary)
            defer { try? handle.close() }
            try DNGMetadata.sync(handle.fileDescriptor)
            guard rename(temporary.path, file.path) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            // The rename too; a disk that can't say so has the file all the same.
            let folder = open(file.deletingLastPathComponent().path, O_RDONLY)
            if folder >= 0 { fsync(folder); close(folder) }
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw error
        }
    }
}
