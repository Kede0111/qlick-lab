// Qlick Lab — GPL-3.0-only.
import CryptoKit
import Foundation

/// The open photograph's edits not yet written beside it, kept on the Mac while they wait.
///
/// On a share on the network, each write into a photograph's sidecar (or its DNG) is a trip over the network, so
/// the lab writes there less often: when the photograph changes or closes, when the window or the app goes to the
/// background, at quit, or after a while without an edit (`delay`). Meanwhile each change is kept here, on the
/// Mac's own disk, written whole and at once; a lab that stops before writing finds them at its next launch and
/// writes them then. The entry goes once the photograph's sidecar holds them.
enum PendingEdits {
    /// How long the edits of a photograph on a share wait after the last change.
    static let delay: Duration = .seconds(10)
    /// On the Mac's own disks, as always.
    static let localDelay: Duration = .seconds(1)

    /// Whether writes to `photo` wait (`delay`): it lies on a share on the network.
    static func waits(_ photo: URL) -> Bool {
        #if DEBUG
        if let forced = forceWaiting { return forced }
        #endif
        guard let volume = VolumeReach.volume(of: photo.path) else { return false }
        return !VolumeReach.isLocal(volume)
    }

    #if DEBUG
    /// For the tests: every photograph on a share (true) or none (false).
    nonisolated(unsafe) static var forceWaiting: Bool?
    #endif

    /// Where the entries are kept; the tests use their own.
    nonisolated(unsafe) static var directory = AppDataLocations.supportDirectory.appendingPathComponent("Pending Edits", isDirectory: true)

    /// One photograph's edits, as `flushSidecar` sends them.
    struct Entry: Codable, Equatable {
        var photo: String
        var variant: String
        var primary: Bool
        /// The variant's edits; nil removes them.
        var edits: JSONValue?
        var known: [String: [JSONValue]]
        var defaultsVersion: Int
        var app: String

        init(photo: URL, patch: SidecarPatch) {
            self.photo = photo.labStandardized.path
            variant = patch.variant
            primary = patch.primary
            edits = patch.edits ?? nil
            known = patch.known
            defaultsVersion = patch.defaultsVersion
            app = patch.app
        }

        var patch: SidecarPatch {
            SidecarPatch(variant: variant, primary: primary, edits: .some(edits), known: known, defaultsVersion: defaultsVersion, app: app)
        }
    }

    /// Writes happen one after another, away from the main actor, in the order they were asked.
    private static let queue = DispatchQueue(label: "be.jackfrom.qlicklab.pending-edits", qos: .utility)

    private final class Latest: @unchecked Sendable {
        let lock = NSLock()
        var entries: [String: Entry] = [:]
    }
    private static let latest = Latest()

    static func file(for photo: String) -> URL {
        let digest = SHA256.hash(data: Data(photo.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(String(digest.prefix(32)) + ".json")
    }

    /// Keeps `patch` as `photo`'s edits still to write, in place of any before it.
    static func keep(_ patch: SidecarPatch, for photo: URL) {
        let entry = Entry(photo: photo, patch: patch)
        latest.lock.withLock { latest.entries[entry.photo] = entry }
        let folder = directory
        queue.async {
            guard latest.lock.withLock({ latest.entries[entry.photo] == entry }) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? JSONEncoder().encode(entry).write(to: file(for: entry.photo), options: .atomic)
        }
    }

    /// `photo`'s sidecar holds `patch` now (or it can never be written): its entry goes, unless a newer one took its place.
    static func written(_ patch: SidecarPatch, for photo: URL) {
        let entry = Entry(photo: photo, patch: patch)
        queue.async {
            let current = latest.lock.withLock { latest.entries[entry.photo] }
            guard current == nil || current == entry else { return }
            latest.lock.withLock { latest.entries[entry.photo] = nil }
            unlink(file(for: entry.photo).path)
        }
    }

    /// Nothing waits for `photo` any more: its sidecar holds what it shows.
    static func forget(_ photo: URL) {
        let key = photo.labStandardized.path
        guard latest.lock.withLock({ latest.entries.removeValue(forKey: key) }) != nil else { return }
        queue.async {
            guard latest.lock.withLock({ latest.entries[key] == nil }) else { return }
            unlink(file(for: key).path)
        }
    }

    /// Waits for the entries asked for so far to be on disk (or gone).
    static func settle() { queue.sync {} }

    /// What a lab that stopped before writing left: queued in `store`, before any photograph is read, for those whose
    /// disk is there. Returns the photographs queued; `written` drops their entries once the store has written them.
    @discardableResult static func replay(into store: SidecarStore) -> [URL: SidecarPatch] {
        var queued: [URL: SidecarPatch] = [:]
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasSuffix(".json") {
            let url = directory.appendingPathComponent(name)
            guard let data = try? Data(contentsOf: url), let entry = try? JSONDecoder().decode(Entry.self, from: data) else {
                unlink(url.path)
                continue
            }
            // A disk that isn't there keeps its edits for the next launch.
            if VolumeReach.offline(entry.photo) { continue }
            let photo = URL(fileURLWithPath: entry.photo, isDirectory: false)
            latest.lock.withLock { latest.entries[entry.photo] = entry }
            store.enqueue(entry.patch, for: photo)
            queued[photo] = entry.patch
        }
        return queued
    }

    /// Writes what `replay` queued, and drops each entry whose photograph's sidecar now holds it.
    static func finish(_ queued: [URL: SidecarPatch], in store: SidecarStore) async {
        guard !queued.isEmpty else { return }
        _ = await store.flush()
        for (photo, patch) in queued where !store.isPending(photo) { written(patch, for: photo) }
    }

    #if DEBUG
    /// For the tests: forgets the entries in memory, as a new launch.
    static func reset() { settle(); latest.lock.withLock { latest.entries.removeAll() } }
    #endif
}
