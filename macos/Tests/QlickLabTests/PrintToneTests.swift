import XCTest
@testable import QlickLab

/// Tone on the print: the meter sets only the sliders whose auto is on, and a slider moved by hand turns its auto off.
final class PrintToneTests: XCTestCase {
    private func state(autoContrast: Bool, autoBrightness: Bool) -> EditState {
        var state = EditState()
        state.params[PrintTone.mode] = .string(PrintTone.print)
        state.params[PrintTone.contrast] = .number(0)
        state.params[PrintTone.brightness] = .number(0)
        state.params[PrintTone.autoContrast] = .bool(autoContrast)
        state.params[PrintTone.autoBrightness] = .bool(autoBrightness)
        return state
    }

    func testTheMeterSetsOnlyTheSlidersWhoseAutoIsOn() {
        let meter: JSONValue = .object(["contrast": .number(-35.4), "brightness": .number(12)])
        let contrastOnly = PrintTone.metered(meter, state(autoContrast: true, autoBrightness: false))
        XCTAssertEqual(contrastOnly.params[PrintTone.contrast], .number(-35))
        XCTAssertEqual(contrastOnly.params[PrintTone.brightness], .number(0))
        let both = PrintTone.metered(meter, state(autoContrast: true, autoBrightness: true))
        XCTAssertEqual(both.params[PrintTone.brightness], .number(12))
        let none = state(autoContrast: false, autoBrightness: false)
        XCTAssertEqual(PrintTone.metered(meter, none), none)
        XCTAssertEqual(PrintTone.metered(.null, both), both, "no meter, no change")
    }

    func testMovingASliderTurnsItsAutoOff() {
        var moved = state(autoContrast: true, autoBrightness: true)
        PrintTone.moved(PrintTone.contrast, in: &moved)
        XCTAssertFalse(moved.params[PrintTone.autoContrast].bool)
        XCTAssertTrue(moved.params[PrintTone.autoBrightness].bool)
        PrintTone.moved(PrintTone.brightness, in: &moved)
        XCTAssertFalse(moved.params[PrintTone.autoBrightness].bool)
        var other = state(autoContrast: true, autoBrightness: true)
        PrintTone.moved(PrintTone.shadows, in: &other)
        XCTAssertEqual(other, state(autoContrast: true, autoBrightness: true))
    }
}
