import XCTest
@testable import QlickLab

/// Tone on the print: Auto sets the grade and the enlarger's time from the print meter; Print Exposure reads in stops.
final class PrintToneTests: XCTestCase {
    private func state(printExposure: Double = 1) -> EditState {
        var state = EditState()
        state.params[PrintTone.mode] = .string(PrintTone.print)
        state.params[PrintTone.contrast] = .number(0)
        state.params[PrintTone.brightness] = .number(25)
        state.params[PrintTone.shadows] = .number(10)
        state.params[PrintTone.printExposure] = .number(printExposure)
        return state
    }

    func testAutoSetsTheGradeAndTheTimeFromTheMeter() {
        let meter: JSONValue = .object(["contrast": .number(48.6), "exposure_stops": .number(-0.5)])
        let next = PrintTone.metered(meter, state(printExposure: 2))
        XCTAssertEqual(next.params[PrintTone.contrast], .number(49))
        // Half a stop less than the time already set.
        XCTAssertEqual(next.params[PrintTone.printExposure].double, 2 * pow(2, -0.5), accuracy: 0.001)
        XCTAssertEqual(next.params[PrintTone.brightness], .number(0), "Brightness is the hand's, after Auto")
        XCTAssertEqual(next.params[PrintTone.shadows], .number(10))
        XCTAssertEqual(PrintTone.metered(.null, state()), state(), "No reading changes nothing")
    }

    func testPrintExposureReadsInStopsWithinItsRange() {
        XCTAssertEqual(PrintTone.stops(ofMultiplier: 1), 0)
        XCTAssertEqual(PrintTone.stops(ofMultiplier: 4), 2, accuracy: 1e-9)
        XCTAssertEqual(PrintTone.multiplier(ofStops: -1), 0.5, accuracy: 1e-9)
        XCTAssertEqual(PrintTone.multiplier(ofStops: 5), 8, accuracy: 1e-9)
        XCTAssertEqual(PrintTone.multiplier(ofStops: -5), 0.125, accuracy: 1e-9)
    }

    /// Whites and Blacks, Tone's Post settings, are kept when a photograph is reopened; the rest of Post is not.
    @MainActor func testReopeningKeepsWhitesAndBlacks() {
        let model = EditorModel()
        model.defaults = .object(["post": .object(["whites": .number(0), "blacks": .number(0), "glow": .number(0)])])
        var saved = EditState()
        saved.params["post.whites"] = .number(30)
        saved.params["post.blacks"] = .number(-20)
        saved.params["post.glow"] = .number(5)
        let restored = model.restoredState(saved, legacy: false)
        XCTAssertEqual(restored.params["post.whites"], .number(30))
        XCTAssertEqual(restored.params["post.blacks"], .number(-20))
        XCTAssertEqual(restored.params["post.glow"], .number(0))
    }
}
