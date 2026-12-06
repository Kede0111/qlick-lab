// Qlick Lab — GPL-3.0-only.
import Foundation

/// Looks at many files off the main thread, a few at a time: on a share each look is a trip over the network, and
/// one after another they add up, while too many at once only queue on the share.
enum ParallelLooks {
    /// How many looks are out at once.
    static let width = 6

    /// The items `keep` says yes to, in their order; nil when cancelled meanwhile.
    static func filter<T: Sendable>(_ items: [T], width: Int = width, _ keep: @escaping @Sendable (T) -> Bool) async -> [T]? {
        guard let answers = await map(items, width: width, keep) else { return nil }
        return zip(items, answers).filter(\.1).map(\.0)
    }

    /// `look` of each item, in their order; nil when cancelled meanwhile.
    static func map<T: Sendable, R: Sendable>(_ items: [T], width: Int = width, _ look: @escaping @Sendable (T) -> R) async -> [R]? {
        guard !items.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, R).self) { group -> [R]? in
            var results = [R?](repeating: nil, count: items.count)
            var next = 0
            func add() {
                let index = next, item = items[index]
                group.addTask(priority: .utility) { (index, look(item)) }
                next += 1
            }
            while next < min(width, items.count) { add() }
            for await (index, value) in group {
                results[index] = value
                if Task.isCancelled { group.cancelAll(); return nil }
                if next < items.count { add() }
            }
            return results.map { $0! }
        }
    }

    /// Looks made by `mapNow`, all callers together: several Folders counted at once share these, so a share is
    /// never asked more than this many questions at a time by them.
    private static let gate = DispatchSemaphore(value: width)

    /// `look` of each item, in their order, a few at a time (`gate`), waited for on this thread (never the main one).
    /// Once `stop` says so, the items not yet looked at are left nil.
    static func mapNow<T: Sendable, R>(_ items: [T], width: Int = width, stop: @Sendable () -> Bool = { false },
                                       _ look: @Sendable (T) -> R) -> [R?] {
        let results = Slots<R>(count: items.count)
        let lanes = min(width, items.count)
        guard lanes > 0 else { return [] }
        DispatchQueue.concurrentPerform(iterations: lanes) { lane in
            var index = lane
            while index < items.count, !stop() {
                gate.wait()
                if !stop() { results.set(index, look(items[index])) }
                gate.signal()
                index += lanes
            }
        }
        return results.all
    }

    private final class Slots<R>: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [R?]
        init(count: Int) { values = Array(repeating: nil, count: count) }
        func set(_ index: Int, _ value: R) { lock.withLock { values[index] = value } }
        var all: [R?] { lock.withLock { values } }
    }
}
