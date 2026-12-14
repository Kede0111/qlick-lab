// Qlick Lab — GPL-3.0-only.
import CryptoKit
import Darwin
import Foundation

/// What a DNG held before the lab wrote into it in place, kept on the Mac until the write is done and checked.
///
/// On a disk that can't clone a file (a share on the network, an exFAT or HFS disk), a DNG's XMP is written in the
/// file itself: copying the whole photograph for a few kilobytes of metadata would send it over the network each
/// time. Before the first byte changes, the bytes about to be written over (and the file's size, when the packet
/// goes at its end) are saved here, on the Mac's own disk. Once the write is read back right, the entry goes. A
/// write that fails puts the old bytes back at once; one cut short (the share gone, the Mac stopped) is put back the
/// next time the lab sees the file: before it reads or writes it, and at launch for every disk that is there.
enum DNGJournal {
    struct Piece: Codable, Equatable {
        var at: Int
        var bytes: Data
    }

    struct Entry: Codable, Equatable {
        var path: String
        /// The file's size before the write, and after it.
        var size: Int
        var newSize: Int
        /// The file's creation and modification dates (seconds, nanoseconds), put back with its bytes.
        var created: [Int]
        var modified: [Int]
        /// The bytes the write goes over, as they were.
        var pieces: [Piece]
    }

    /// Where the entries are kept; the tests use their own.
    nonisolated(unsafe) static var directory = AppDataLocations.supportDirectory.appendingPathComponent("DNG Journal", isDirectory: true)

    private final class Index: @unchecked Sendable {
        let lock = NSLock()
        /// The paths with an entry, read from the folder on first use; nil until then.
        var paths: Set<String>?
        var folder: URL?
    }
    private static let index = Index()

    static func file(for path: String) -> URL {
        let digest = SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(String(digest.prefix(32)) + ".json")
    }

    private static func paths() -> Set<String> {
        index.lock.lock(); defer { index.lock.unlock() }
        if let known = index.paths, index.folder == directory { return known }
        var found: Set<String> = []
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".json") {
            if let data = try? Data(contentsOf: directory.appendingPathComponent(name)),
               let entry = try? JSONDecoder().decode(Entry.self, from: data) { found.insert(entry.path) }
        }
        index.paths = found
        index.folder = directory
        return found
    }

    /// Whether a write into `path` was left unfinished. Asked before each read of a DNG's XMP: no disk is touched.
    static func pending(_ path: String) -> Bool {
        let known = paths()
        return !known.isEmpty && known.contains(path)
    }

    /// Whether any write was left unfinished: most often none, and nothing more is asked.
    static var anyPending: Bool { !paths().isEmpty }

    /// Saves `entry` on the Mac, synced, before the DNG is touched.
    static func save(_ entry: Entry) throws {
        _ = paths()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = file(for: entry.path)
        let data = try JSONEncoder().encode(entry)
        try data.write(to: url, options: .atomic)
        let fd = open(url.path, O_RDONLY)
        if fd >= 0 { _ = fcntl(fd, F_FULLFSYNC); close(fd) }
        index.lock.lock(); index.paths?.insert(entry.path); index.lock.unlock()
    }

    static func remove(_ path: String) {
        unlink(file(for: path).path)
        index.lock.lock(); index.paths?.remove(path); index.lock.unlock()
    }

    static func entry(for path: String) -> Entry? {
        guard let data = try? Data(contentsOf: file(for: path)) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    /// Puts back what `entry` holds into the open file `fd`: its old bytes, its old size, its dates, synced.
    static func restore(_ entry: Entry, into fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw EngineError(message: String(cString: strerror(errno))) }
        // Cut short, the file is somewhere between its two sizes; any other was changed since by someone else, and
        // the old bytes would land on something new.
        guard (entry.size...max(entry.size, entry.newSize)).contains(Int(info.st_size)) else {
            throw DNGMetadata.Unsupported(reason: "it was changed by another app since")
        }
        for piece in entry.pieces { try DNGMetadata.write(fd, Array(piece.bytes), at: piece.at) }
        if Int(info.st_size) > entry.size, ftruncate(fd, off_t(entry.size)) != 0 { throw EngineError(message: String(cString: strerror(errno))) }
        try DNGMetadata.sync(fd)
        try DNGMetadata.setDates(fd, created: timespec(tv_sec: entry.created[0], tv_nsec: entry.created[1]),
                                 modified: timespec(tv_sec: entry.modified[0], tv_nsec: entry.modified[1]))
    }

    /// The files the lab is writing into now. Their entries are those writes', not writes cut short: a read meanwhile
    /// (the library, a thumbnail, the open photograph's watcher) waits for the write to finish, rather than putting the
    /// old bytes back under it and losing the edits just written.
    private final class Writing: @unchecked Sendable {
        let condition = NSCondition()
        var paths: Set<String> = []
    }
    private static let writing = Writing()

    /// Runs `work`, a write into `path` with its entry, as the only one into that file; reads of it wait for it.
    static func writing<T>(_ path: String, _ work: () throws -> T) rethrows -> T {
        writing.condition.lock()
        while writing.paths.contains(path) { writing.condition.wait() }
        writing.paths.insert(path)
        writing.condition.unlock()
        defer {
            writing.condition.lock()
            writing.paths.remove(path)
            writing.condition.broadcast()
            writing.condition.unlock()
        }
        return try work()
    }

    /// Waits while the lab writes into `path`.
    private static func waitForWrite(_ path: String) {
        writing.condition.lock()
        while writing.paths.contains(path) { writing.condition.wait() }
        writing.condition.unlock()
    }

    /// Puts back the DNG at `path` if a write into it was left unfinished. False when it couldn't be (its disk isn't
    /// there): the entry stays for the next time.
    @discardableResult static func recover(_ path: String) -> Bool {
        // One being made now isn't unfinished: once done, its entry is gone.
        waitForWrite(path)
        guard pending(path) else { return true }
        guard let entry = entry(for: path) else { remove(path); return true }
        if VolumeReach.offline(path) { return false }
        let fd = open(path, O_RDWR)
        guard fd >= 0 else {
            // Gone from a disk that is there: nothing left to put back.
            if errno == ENOENT { remove(path); return true }
            return false
        }
        defer { close(fd) }
        do {
            try restore(entry, into: fd)
        } catch is DNGMetadata.Unsupported {
            NSLog("Qlick Lab: %@ changed since an unfinished write; left as it is.", (path as NSString).lastPathComponent)
        } catch {
            return false
        }
        remove(path)
        return true
    }

    /// Puts back every DNG left half written whose disk is there: at launch, and when a disk comes back.
    static func recoverAll() {
        for path in paths() where !VolumeReach.offline(path) { recover(path) }
    }

    #if DEBUG
    /// For the tests: forgets what was read of the folder.
    static func reset() { index.lock.lock(); index.paths = nil; index.lock.unlock() }
    #endif
}
