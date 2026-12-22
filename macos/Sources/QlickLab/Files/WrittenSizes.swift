// Qlick Lab — GPL-3.0-only.
import Foundation

/// The DNGs the lab wrote its XMP into. A write moves the file's modification date, so a backup that compares sizes and
/// dates copies it, and may make it longer; its pixels don't change (the write checks it). What the lab keeps of a
/// photograph on this Mac (its developed thumbnails and previews, its proxies, the copy of its embedded picture, its
/// brightness matches) is named by the file's path, size and date: named by the size and date the file had before the
/// lab first wrote into it, they are found again, and a rating on a DNG doesn't develop it anew.
///
/// A file changed by anything else has another date or size and finds nothing: what was kept of it is made again.
final class WrittenSizes: @unchecked Sendable {
    /// The app's; under XCTest a temporary file, never the user's Caches.
    static let shared = WrittenSizes(file: NSClassFromString("XCTestCase") != nil
        ? FileManager.default.temporaryDirectory.appendingPathComponent("qlick-written-sizes-\(UUID().uuidString).json")
        : AppDataLocations.cachesDirectory.appendingPathComponent("Written Sizes.json"))
    /// Past this many files, those noted longest ago go.
    static let limit = 100_000
    /// The states of one file remembered while the lab is open: a listing, or a picture in memory, may be a few
    /// writes behind.
    static let recentLimit = 16

    /// A file's size and modification date.
    struct State: Equatable, Sendable {
        var size: Int
        var modified: Date

        /// Dates are compared to the millisecond: one read through `stat` and one through Foundation may round apart.
        func matches(_ other: State) -> Bool { size == other.size && abs(modified.timeIntervalSince(other.modified)) < 0.001 }
    }

    struct Entry: Codable, Equatable {
        /// The file's size and modification date once the lab wrote into it.
        var size: Int
        var modified: TimeInterval
        /// The size and the date that name what's kept of it. No date in an entry from when a write kept it: `modified`.
        var original: Int
        var originalModified: TimeInterval?
        var noted: TimeInterval

        var state: State { State(size: size, modified: Date(timeIntervalSince1970: modified)) }
        var first: State { State(size: original, modified: Date(timeIntervalSince1970: originalModified ?? modified)) }
    }

    private let file: URL
    private let lock = NSLock()
    private var entries: [String: Entry]?
    /// What the lab wrote since it opened, oldest first, by path.
    private var recent: [String: [State]] = [:]
    private var saveScheduled = false
    private let saving = DispatchQueue(label: "be.jackfrom.qlicklab.written-sizes", qos: .utility)

    init(file: URL) { self.file = file }

    /// The size and date that name what's kept of the file at `path`, as listed: those it had before the lab first
    /// wrote into it, if it's still as the lab left it; else its own.
    func kept(path: String, size: Int?, modified: Date?) -> (size: Int?, modified: Date?) {
        guard let size, let modified else { return (size, modified) }
        let state = State(size: size, modified: modified)
        guard let first = lock.withLock({ first(of: path, as: state) }) else { return (size, modified) }
        return (first.size, first.modified)
    }

    /// Whether the file at `path`, as listed, is as the lab wrote it since it opened: nothing in it is news.
    func wrote(path: String, size: Int?, modified: Date?) -> Bool {
        guard let size, let modified else { return false }
        return lock.withLock { recent[path]?.contains { $0.matches(State(size: size, modified: modified)) } ?? false }
    }

    /// The lab is about to write into the file at `path`, which goes from `old` to `new`. Noted before the file changes,
    /// so a listing that sees it changed already finds what's kept of it. Should the write fail, the file keeps its old
    /// state and this is never used.
    func note(path: String, from old: State, to new: State) {
        guard !old.matches(new) else { return }
        lock.withLock {
            var entries = loaded()
            let known = first(of: path, as: old)
            let first = known ?? old
            // A file changed elsewhere since: what the lab wrote before that is no longer it.
            var states = known == nil ? [] : recent[path] ?? []
            if let entry = entries[path], known != nil, !states.contains(where: { $0.matches(entry.state) }) { states.append(entry.state) }
            states.append(new)
            recent[path] = Array(states.suffix(Self.recentLimit))
            entries[path] = Entry(size: new.size, modified: new.modified.timeIntervalSince1970, original: first.size,
                                  originalModified: first.modified.timeIntervalSince1970, noted: Date().timeIntervalSince1970)
            if entries.count > Self.limit {
                for (path, _) in entries.sorted(by: { $0.value.noted < $1.value.noted }).prefix(entries.count - Self.limit * 3 / 4) {
                    entries[path] = nil
                }
            }
            self.entries = entries
            scheduleSave()
        }
    }

    /// The first state of the file at `path` if `state` is one the lab wrote. With the lock.
    private func first(of path: String, as state: State) -> State? {
        guard let entry = loaded()[path] else { return nil }
        guard entry.state.matches(state) || recent[path]?.contains(where: { $0.matches(state) }) == true else { return nil }
        return entry.first
    }

    private func loaded() -> [String: Entry] {
        if let entries { return entries }
        let read = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = read
        return read
    }

    /// Written a moment after the last note, once for many: a rating on a thousand DNGs isn't a thousand files written.
    /// With the lock.
    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        saving.asyncAfter(deadline: .now() + 2) { [weak self] in self?.save() }
    }

    /// Writes what's still to be written, now: at quit.
    func flush() { saving.sync { save() } }

    /// On `saving`.
    private func save() {
        let entries: [String: Entry]? = lock.withLock {
            guard saveScheduled else { return nil }
            saveScheduled = false
            return self.entries
        }
        guard let entries else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}

extension PhotoFile {
    private var kept: (size: Int?, modified: Date?) {
        WrittenSizes.shared.kept(path: url.photoFile.labStandardized.path, size: size, modified: modified)
    }

    /// The size and date that name what's kept of the photograph on this Mac (`WrittenSizes`).
    var cacheSize: Int? { kept.size }
    var cacheModified: Date? { kept.modified }

    /// Whether what's kept of `self` is what's kept of `other`: the same item, and the same file but for the lab's
    /// own XMP.
    func keepsSame(as other: PhotoFile) -> Bool {
        guard self != other else { return true }
        guard url == other.url else { return false }
        let mine = kept, theirs = other.kept
        return mine.size == theirs.size && mine.modified == theirs.modified
    }
}
