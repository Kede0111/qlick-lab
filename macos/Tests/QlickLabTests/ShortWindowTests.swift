// Qlick Lab — GPL-3.0-only.
import XCTest
@testable import QlickLab

/// A small window: the film strip folds by itself and leaves its setting alone.
@MainActor final class ShortWindowTests: XCTestCase {
    func testTheStripFoldsInAShortWindowAndComesBack() {
        let model = EditorModel()
        let before = model.filmstripVisible
        defer { model.filmstripVisible = before }
        model.filmstripVisible = true
        model.windowResized(contentHeight: 900)
        XCTAssertTrue(model.filmstripOpen)
        model.windowResized(contentHeight: 560)
        XCTAssertFalse(model.filmstripOpen)
        XCTAssertTrue(model.filmstripVisible, "the setting stays")
        // Asked for, it opens in the short window too, and folds again.
        model.toggleFilmstrip()
        XCTAssertTrue(model.filmstripOpen)
        model.toggleFilmstrip()
        XCTAssertFalse(model.filmstripOpen)
        model.windowResized(contentHeight: 900)
        XCTAssertTrue(model.filmstripOpen)
        model.toggleFilmstrip()
        XCTAssertFalse(model.filmstripVisible)
    }
}
