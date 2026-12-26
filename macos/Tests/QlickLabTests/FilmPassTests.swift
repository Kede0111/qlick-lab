// Qlick Lab — GPL-3.0-only.
import XCTest
@testable import QlickLab

/// The Film Lab's film passes at its own pace: behind a fast import, never ahead of a slow one.
@MainActor final class FilmPassTests: XCTestCase {
    private let start = Date(timeIntervalSinceReferenceDate: 0)

    /// Advances the film every 40 ms from `from` to `to`, seconds.
    private func play(_ pass: FilmPass, from: Double = 0, to: Double, finished: Bool = true, state: (Int) -> ImportFrameState) {
        for step in 0...Int((to - from) / 0.04) { pass.advance(now: start + from + Double(step) * 0.04, finished: finished, state: state) }
    }

    func testAFinishedImportStillPassesOneByOne() {
        let pass = FilmPass(count: 36), spacing = FilmPass.spacing(36)
        play(pass, to: spacing * 0.5) { _ in .verified }
        XCTAssertEqual(pass.passed, 1)
        play(pass, from: spacing * 0.5, to: spacing * 3.5) { _ in .verified }
        XCTAssertEqual(pass.passed, 4)
        XCTAssertFalse(pass.over)
        play(pass, from: spacing * 3.5, to: spacing * 40 + 10) { _ in .verified }
        XCTAssertEqual(pass.prints, Array(0..<36))
        XCTAssertTrue(pass.over)
    }

    func testTheFilmWaitsForASlowImport() {
        let pass = FilmPass(count: 5)
        play(pass, to: 30, finished: false) { $0 == 0 ? .verified : $0 == 1 ? .copying : .waiting }
        XCTAssertEqual(pass.passed, 2, "the one being copied is at the gate")
        XCTAssertEqual(pass.prints, [0], "a print needs its copy checked")
        XCTAssertFalse(pass.over)
    }

    func testAFailureHasNoPrint() {
        let pass = FilmPass(count: 3)
        play(pass, to: 30, finished: false) { $0 == 1 ? .failed : .verified }
        XCTAssertEqual(pass.prints, [0, 2])
    }

    func testBackInTheRoomTheFilmIsWhereTheImportIs() {
        let pass = FilmPass(count: 10)
        play(pass, to: 1, finished: false) { _ in .verified }
        pass.comeBack(finished: false) { _ in .verified }
        XCTAssertEqual(pass.passed, 1, "the room wasn't left")
        pass.leave()
        pass.comeBack(finished: false) { $0 < 6 ? .verified : .waiting }
        XCTAssertEqual(pass.passed, 6)
        XCTAssertEqual(pass.prints, Array(0..<6))
        XCTAssertEqual(pass.negative(5, at: start), 1)
        pass.leave()
        pass.comeBack(finished: true) { _ in .verified }
        XCTAssertTrue(pass.over, "an import over meanwhile shows its account")
    }

    func testAResumedImportStartsAfterWhatWasDone() {
        let pass = FilmPass(count: 4, before: [true, false, true])
        XCTAssertEqual(pass.prints, [0, 2], "the one that failed has no print")
        play(pass, to: 0.1, finished: false) { $0 < 3 ? .verified : .copying }
        XCTAssertEqual(pass.passed, 4)
    }

    func testThePaceStaysReadable() {
        XCTAssertEqual(FilmPass.spacing(1), 1.5)
        XCTAssertEqual(FilmPass.spacing(500), 0.75)
        XCTAssertGreaterThan(FilmPass.spacing(50), FilmPass.spacing(70))
    }
}
