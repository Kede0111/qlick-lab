// Qlick Lab — GPL-3.0-only.
import Foundation

/// An import's photographs on a share still waiting for their own Auto white balance, kept on the Mac.
///
/// On the Mac's own disks an import's photographs are balanced in the background from their proxies, all of them,
/// at once. On a share each proxy reads a whole RAW over the network, so only those near the open photograph get
/// theirs (`ProxyMaker`); the others are balanced as they come near it, or before they're exported. Until then they
/// wait here, on the Mac's own disk, so that a lab quit meanwhile still balances each one once, at its next launch.
enum PendingBalance {
    /// Where the list is kept; the tests use their own.
    nonisolated(unsafe) static var file = AppDataLocations.supportDirectory.appendingPathComponent("Pending Balance.json", isDirectory: false)

    private final class State: @unchecked Sendable {
        let lock = NSLock()
        /// The photographs' paths, read from the file on first use; nil until then.
        var paths: Set<String>?
        var file: URL?
    }
    private static let state = State()
    /// Written one after another, away from the main actor, in the order asked.
    private static let queue = DispatchQueue(label: "be.jackfrom.qlicklab.pending-balance", qos: .utility)

    private static func key(_ photo: URL) -> String { photo.photoFile.labStandardized.path }

    /// Reads the file the first time (the caller holds the lock).
    private static func loaded() -> Set<String> {
        if let paths = state.paths, state.file == file { return paths }
        let read = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String].self, from: $0) } ?? []
        state.paths = Set(read)
        state.file = file
        return state.paths ?? []
    }

    private static func change(_ body: (inout Set<String>) -> Void) {
        state.lock.lock()
        var paths = loaded()
        let before = paths
        body(&paths)
        state.paths = paths
        state.lock.unlock()
        guard paths != before else { return }
        let target = file, list = paths.sorted()
        queue.async {
            if list.isEmpty { unlink(target.path); return }
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? JSONEncoder().encode(list).write(to: target, options: .atomic)
        }
    }

    static func add(_ photos: [URL]) { change { $0.formUnion(photos.map(key)) } }
    static func remove(_ photos: [URL]) { change { $0.subtract(photos.map(key)) } }
    static func clear() { change { $0.removeAll() } }

    static func contains(_ photo: URL) -> Bool {
        state.lock.lock(); defer { state.lock.unlock() }
        return loaded().contains(key(photo))
    }

    static var isEmpty: Bool {
        state.lock.lock(); defer { state.lock.unlock() }
        return loaded().isEmpty
    }

    /// Those of `photos` still waiting, as their photographs (`photoFile`).
    static func among(_ photos: [URL]) -> [URL] {
        state.lock.lock(); defer { state.lock.unlock() }
        let paths = loaded()
        guard !paths.isEmpty else { return [] }
        var seen = Set<URL>()
        return photos.map(\.photoFile).filter { paths.contains(key($0)) && seen.insert($0).inserted }
    }

    /// Waits for the list to be on disk.
    static func settle() { queue.sync {} }

    #if DEBUG
    /// For the tests: forgets what was read, as a new launch.
    static func reset() { settle(); state.lock.lock(); state.paths = nil; state.lock.unlock() }
    #endif
}
