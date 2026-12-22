import AppKit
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

    /// Every control of the print's exposure writes the same value, in the same stops.
    @MainActor func testPrintStopsAreTheOnePrintExposure() {
        let model = EditorModel()
        model.set(PrintTone.printExposure, .number(1))
        model.setPrintStops(0.52)
        XCTAssertEqual(model.printStops, 0.5, accuracy: 0.001)
        XCTAssertEqual(model.value(PrintTone.printExposure).double, 1.414, accuracy: 0.0005)
        model.setPrintStops(-9)
        XCTAssertEqual(model.printStops, -3, accuracy: 0.001)
        XCTAssertEqual(PrintTone.words(ofMultiplier: 1.414), "+0.5")
        XCTAssertEqual(PrintTone.words(ofMultiplier: 1), "0")
        XCTAssertEqual(PrintTone.words(ofMultiplier: 0.5), "-1")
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

private let labRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// Auto as the button runs it, with the engine: the click meters the frame on screen (one the engine has already
/// developed, which it reuses) and sets the grade and the time as one step, which an undo takes back.
@MainActor final class AutoPrintTests: XCTestCase {
    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(60)
        while !predicate() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(predicate())
    }

    func testTheAutoButtonSetsTheGradeAndTheTime() async throws {
        let paths = EnginePaths(helper: labRoot.appendingPathComponent("target/release/spektrafilm-native"),
                                exporter: labRoot.appendingPathComponent("target/release/spektrafilm-f64"), data: labRoot.appendingPathComponent("data"))
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-auto-print-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        // A dark, flat frame: Auto gives it more contrast and less time.
        let (w, h) = (160, 120)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 3, bitsPerPixel: 24)!
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { bitmap.bitmapData![(y * w + x) * 3 + c] = UInt8(18 + (x / 8 + y / 6) % 7 * 3 + c) } } }
        let photo = dir.appendingPathComponent("dark.png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: photo)

        let defaults = UserDefaults.standard
        let saved = ["autoPlaceNewImages", "sidecars"].map { ($0, defaults.object(forKey: $0)) }
        addTeardownBlock { for (key, value) in saved { defaults.set(value, forKey: key) } }
        defaults.set(false, forKey: "autoPlaceNewImages")
        defaults.set(false, forKey: "sidecars")
        let model = EditorModel(sidecars: nil)
        addTeardownBlock { @MainActor in model.shutdown() }
        let undo = UndoManager()
        model.undoManager = undo
        await model.start(paths: paths, restoration: Task { nil })
        model.open(photo)
        try await waitUntil { model.image != nil && !model.rendering }
        model.set("camera.auto_exposure", .bool(false))
        model.set(PrintTone.mode, .string(PrintTone.print))
        try await waitUntil { !model.rendering && model.previewCurrent }
        let before = model.state
        XCTAssertTrue(model.canAutoPrint)

        model.autoPrint()
        try await waitUntil { model.printMeterAsked == nil && !model.rendering }
        XCTAssertGreaterThan(model.value(PrintTone.contrast).double, 10, "a flat frame is graded harder")
        XCTAssertLessThan(model.value(PrintTone.printExposure).double, 0.95, "a dense print gets less time")
        undo.undo()
        XCTAssertEqual(model.state, before, "one undo takes Auto back")
    }
}
