// Qlick Lab — GPL-3.0-only.
import Foundation

/// The DNGs the lab made longer by writing its XMP into them. A DNG whose XMP has no room left takes the lab's
/// packet at its end, so its size changes; its pixels don't (the write checks it), and its dates are put back. What
/// the lab keeps of a photograph on this Mac (its developed thumbnails and previews, its proxies, the copy of its
/// embedded picture, its brightness matches) is named by the file's path, size and date: named by the size the file
/// had before the lab wrote into it, they are found again, and a rating on a new DNG doesn't develop it anew.
///
/// A file changed by anything else has another date or size and finds nothing: what was kept of it is made again.
final class WrittenSizes: @unchecked Sendable {
    /// The app's; under XCTest a temporary file, never the user's Caches.
    static let shared = WrittenSizes(file: NSClassFromString("XCTestCase") != nil
        ? FileManager.default.temporaryDirectory.appendingPathComponent("qlick-written-sizes-\(UUID().uuidString).json")
        : AppDataLocations.cachesDirectory.appendingPathComponent("Written Sizes.json"))
    /// Past this many files, those noted longest ago go.
    static let limit = 100_000

    struct Entry: Codable, Equatable {
        /// The file's size and modification date once the lab wrote into it.
        var size: Int
        var modified: TimeInterval
        /// The size that names what's kept of it.
        var original: Int
        var noted: TimeInterval
    }

    private let file: URL
    private let lock = NSLock()
    private var entries: [String: Entry]?

    init(file: URL) { self.file = file }

    /// The size that names what's kept of the file at `path`, as listed: the size it had before the lab first wrote
    /// into it, if it's still as the lab left it; else its own.
    func cacheSize(path: String, size: Int?, modified: Date?) -> Int? {
        guard let size, let modified else { return size }
        return lock.withLock { Self.original(of: loaded()[path], size: size, modified: modified) } ?? size
    }

    /// The lab is about to make the file at `path` `new` bytes long instead of `old`, keeping its modification date.
    /// Noted before the file changes, so a listing that sees it changed already finds what's kept of it. Should the
    /// write fail, the file keeps its old size and this is never used.
    func grow(path: String, from old: Int, to new: Int, modified: Date) {
        guard old != new else { return }
        lock.withLock {
            var entries = loaded()
            let original = Self.original(of: entries[path], size: old, modified: modified) ?? old
            entries[path] = original == new ? nil
                : Entry(size: new, modified: modified.timeIntervalSince1970, original: original, noted: Date().timeIntervalSince1970)
            if entries.count > Self.limit {
                for (path, _) in entries.sorted(by: { $0.value.noted < $1.value.noted }).prefix(entries.count - Self.limit * 3 / 4) {
                    entries[path] = nil
                }
            }
            self.entries = entries
            save(entries)
        }
    }

    /// `entry`'s original size if the file is still as the lab left it. Dates are compared to the millisecond: one
    /// read through `stat` and one through Foundation may round apart.
    private static func original(of entry: Entry?, size: Int, modified: Date) -> Int? {
        guard let entry, entry.size == size, abs(entry.modified - modified.timeIntervalSince1970) < 0.001 else { return nil }
        return entry.original
    }

    private func loaded() -> [String: Entry] {
        if let entries { return entries }
        let read = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        entries = read
        return read
    }

    private func save(_ entries: [String: Entry]) {
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(entries).write(to: file, options: .atomic)
    }
}

extension PhotoFile {
    /// The size that names what's kept of the photograph on this Mac (`WrittenSizes`).
    var cacheSize: Int? {
        WrittenSizes.shared.cacheSize(path: url.photoFile.labStandardized.path, size: size, modified: modified)
    }

    /// Whether what's kept of `self` is what's kept of `other`: the same item, and the same file but for the lab's
    /// own XMP.
    func keepsSame(as other: PhotoFile) -> Bool {
        self == other || url == other.url && modified == other.modified && cacheSize == other.cacheSize
    }
}
