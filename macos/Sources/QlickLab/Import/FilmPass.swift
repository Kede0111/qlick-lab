// Qlick Lab — GPL-3.0-only.
import Foundation
import Observation

/// The film as it passes in front of the gate while an import runs, one photograph after the other at a pace the eye
/// follows. The import never waits for it: a fast one is over long before its film, which goes on; a slow one leads,
/// and the film waits at the photograph being copied.
///
/// Each photograph comes up on the film as a negative, then its print on the contact sheet once its copy is checked.
@MainActor @Observable final class FilmPass {
    let count: Int
    /// Photographs that reached the gate.
    private(set) var passed: Int
    /// The prints on the contact sheet, in order: a photograph that failed has none.
    private(set) var prints: [Int]
    /// The last print is up, or nobody stayed to see it: the import's account takes the film's place.
    private(set) var over = false
    /// When each reached the gate, and when its print went in the bath; none for those developed beforehand.
    @ObservationIgnored private var began: [Int: Date] = [:]
    @ObservationIgnored private var printed: [Int: Date] = [:]
    /// The next one to print.
    @ObservationIgnored private var next: Int
    @ObservationIgnored private var away = false

    /// `before`: those an interrupted import had settled, and whether each has its copy.
    init(count: Int, before: [Bool] = []) {
        self.count = count
        passed = before.count
        next = before.count
        prints = before.indices.filter { before[$0] }
    }

    /// The photograph at the gate.
    var gate: Int { max(passed - 1, 0) }

    // MARK: Time

    /// How long a negative takes to come up, and a print.
    nonisolated static let rise = 2.2, printRise = 2.4
    /// A print goes in the bath this long after its negative.
    nonisolated static let printLag = 1.2
    /// The last print stays in sight this long.
    nonisolated static let rest = 1.6
    /// From one photograph to the next: unhurried for a roll, closer for hundreds.
    nonisolated static func spacing(_ count: Int) -> Double { min(max(60 / Double(max(count, 1)), 0.75), 1.5) }

    /// How far a photograph's negative has come up, 0…1.
    func negative(_ index: Int, at now: Date) -> Double {
        guard index < passed else { return 0 }
        return began[index].map { min(max(now.timeIntervalSince($0) / Self.rise, 0), 1) } ?? 1
    }

    /// How far its print has.
    func print(_ index: Int, at now: Date) -> Double {
        printed[index].map { min(max(now.timeIntervalSince($0) / Self.printRise, 0), 1) } ?? 1
    }

    // MARK: Passing

    /// Moves the film on, if it's time and the import is that far.
    func advance(now: Date = Date(), finished: Bool, state: (Int) -> ImportFrameState) {
        guard !over else { return }
        if passed < count, state(passed) != .waiting,
           began[passed - 1].map({ now.timeIntervalSince($0) >= Self.spacing(count) }) ?? true {
            began[passed] = now
            passed += 1
        }
        while next < passed {
            let settled = state(next)
            guard settled == .failed || settled == .verified else { break }
            if settled == .verified {
                guard began[next].map({ now.timeIntervalSince($0) >= Self.printLag }) ?? true else { break }
                printed[next] = now
                prints.append(next)
            }
            next += 1
        }
        if finished, next == count, prints.last.flatMap({ printed[$0] }).map({ now.timeIntervalSince($0) >= Self.printRise + Self.rest }) ?? true { over = true }
    }

    func end() { over = true }

    /// The room is left. Back in it, the film is where the import is.
    func leave() { away = true }

    func comeBack(finished: Bool, state: (Int) -> ImportFrameState) {
        guard away else { return }
        away = false
        if finished { over = true; return }
        while next < count, state(next) == .verified || state(next) == .failed {
            if state(next) == .verified { prints.append(next) }
            next += 1
        }
        passed = max(passed, next)
        began = [:]; printed = [:]
    }
}
