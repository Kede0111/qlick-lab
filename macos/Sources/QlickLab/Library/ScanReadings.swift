// Qlick Lab — GPL-3.0-only.
import Foundation

/// What was read on the lab's scans (the film's edges, the black and white points, the lean): the same as long as the
/// file is, whatever its edits. A scan is 75 MB, seconds away on a share: Reset Edits then Apply doesn't read it again.
/// The film's edges are kept from one launch to the next.
final class ScanReadings: @unchecked Sendable {
    static let shared = ScanReadings(file: NSClassFromString("XCTestCase") != nil ? nil
        // Named after the detector: a better one (`spektrafilm_io::film_edges`) finds them all again.
        : AppDataLocations.cachesDirectory.appendingPathComponent("Film Edges 2.json"))

    private let lock = NSLock()
    private let file: URL?
    /// The frame found, its angle and the size it was read at; empty when the scan shows none.
    private var frames: [String: [Double]]
    private var others: [String: Any] = [:]
    private var unsaved = false

    init(file: URL?) {
        self.file = file
        frames = file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode([String: [Double]].self, from: $0) } ?? [:]
    }

    /// Names `file` as it now is: another once it's written again.
    static func key(_ file: URL) -> String? {
        var info = stat()
        guard stat(file.path, &info) == 0 else { return nil }
        return "\(file.path)|\(info.st_size)|\(info.st_mtimespec.tv_sec)"
    }

    /// The film's edges known for `key`: nil when it was never read, `.some(nil)` when it shows none.
    func frame(_ key: String) -> FilmEdges.Found?? {
        guard let known = lock.withLock({ frames[key] }) else { return nil }
        guard known.count == 7 else { return .some(nil) }
        return FilmEdges.Found(rect: CGRect(x: known[0], y: known[1], width: known[2], height: known[3]), angle: known[4], size: CGSize(width: known[5], height: known[6]))
    }

    func keep(_ found: FilmEdges.Found?, for key: String) {
        var values: [Double] = []
        if let found {
            values = [Double(found.rect.minX), Double(found.rect.minY), Double(found.rect.width), Double(found.rect.height),
                      found.angle, Double(found.size.width), Double(found.size.height)]
        }
        lock.withLock { frames[key] = values; unsaved = true }
    }

    /// Anything else read, for as long as the lab is open.
    func reading<Value>(_ key: String) -> Value? { lock.withLock { others[key] as? Value } }
    func note(_ value: some Sendable, for key: String) { lock.withLock { others[key] = value } }

    /// Writes the film's edges found since the last time.
    func save() {
        guard let file, let frames = lock.withLock({ unsaved ? frames : nil }) else { return }
        lock.withLock { unsaved = false }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(frames).write(to: file, options: .atomic)
    }
}
