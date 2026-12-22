import AppKit
import XCTest
@testable import QlickLab

/// The test strip: its bands in stops, where they lie on the print, and the exposure a click sets.
@MainActor final class TestStripTests: XCTestCase {
    func testBandsGoUpInStopsAroundThePrintsOwnExposure() {
        let bands = TestStrip.bands(around: 0, step: 0.5)
        XCTAssertEqual(bands.map(\.stops), [-1.5, -1, -0.5, 0, 0.5, 1, 1.5])
        XCTAssertEqual(bands.firstIndex(where: \.current), 3)
        XCTAssertEqual(bands.filter(\.current).count, 1)
    }

    func testBandsStopWhereTheEnlargerDoes() {
        XCTAssertEqual(TestStrip.bands(around: 2.5, step: 0.5).map(\.stops), [1, 1.5, 2, 2.5, 3])
        XCTAssertEqual(TestStrip.bands(around: -3, step: 1).map(\.stops), [-3, -2, -1, 0])
    }

    func testAnExposureBetweenTheStepsKeepsItsOwnBand() {
        let bands = TestStrip.bands(around: 0.35, step: 0.25)
        XCTAssertEqual(bands[3], TestStrip.Band(stops: 0.35, current: true))
        for (band, wanted) in zip(bands, [-0.4, -0.15, 0.1, 0.35, 0.6, 0.85, 1.1]) { XCTAssertEqual(band.stops, wanted, accuracy: 1e-9) }
    }

    func testPlacesCoverThePhotoWithoutAGap() {
        let photo = CGRect(x: 12.5, y: 40, width: 703, height: 470)
        let places = TestStrip.places(7, in: photo)
        XCTAssertEqual(places.count, 7)
        XCTAssertEqual(places.first?.minX, photo.minX)
        XCTAssertEqual(places.last?.maxX, photo.maxX)
        for (left, right) in zip(places, places.dropFirst()) { XCTAssertEqual(left.maxX, right.minX) }
        XCTAssertTrue(places.allSatisfy { $0.minY == photo.minY && $0.height == photo.height && $0.width > 98 })
        XCTAssertEqual(TestStrip.places(0, in: photo), [])
    }

    func testThePhotoSitsInsideItsBorder() {
        let print = CGRect(x: 10, y: 20, width: 600, height: 500)
        XCTAssertEqual(TestStrip.photoRect(in: print, photo: CGSize(width: 1000, height: 800), document: CGSize(width: 1200, height: 1000)),
                       CGRect(x: 60, y: 70, width: 500, height: 400))
        XCTAssertEqual(TestStrip.photoRect(in: print, photo: .zero, document: .zero), print)
    }

    func testStopsReadAsOnACamera() {
        XCTAssertEqual([0, 0.5, -0.5, 1, -1.25, 2.75, 0.35, -1.4, 0.001].map(TestStrip.words),
                       ["0", "+½", "−½", "+1", "−1¼", "+2¾", "+0.35", "−1.40", "0"])
    }

    func testABandChangesTheExposureAlone() {
        var state = EditState()
        state.params[PrintTone.contrast] = .number(12)
        state.params[PrintTone.printExposure] = .number(1)
        let next = TestStrip.exposed(state, stops: 1)
        XCTAssertEqual(next.params[PrintTone.printExposure], .number(2))
        var back = next
        back.params[PrintTone.printExposure] = state.params[PrintTone.printExposure]
        XCTAssertEqual(back, state)
    }

    // MARK: On a photograph

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(60)
        while !predicate() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(predicate())
    }

    private func developed() async throws -> (EditorModel, UndoManager) {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let paths = EnginePaths(helper: root.appendingPathComponent("target/release/spektrafilm-native"),
                                exporter: root.appendingPathComponent("target/release/spektrafilm-f64"), data: root.appendingPathComponent("data"))
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("test-strip-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        let (w, h) = (240, 160)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 3, bitsPerPixel: 24)!
        for y in 0..<h { for x in 0..<w { for c in 0..<3 { bitmap.bitmapData![(y * w + x) * 3 + c] = UInt8(60 + (x / 12 + y / 10) % 9 * 14) } } }
        let photo = dir.appendingPathComponent("strip.png")
        try bitmap.representation(using: .png, properties: [:])!.write(to: photo)

        let defaults = UserDefaults.standard
        let saved = ["autoPlaceNewImages", "sidecars", TestStrip.stepKey].map { ($0, defaults.object(forKey: $0)) }
        addTeardownBlock { for (key, value) in saved { defaults.set(value, forKey: key) } }
        defaults.set(false, forKey: "autoPlaceNewImages")
        defaults.set(false, forKey: "sidecars")
        defaults.removeObject(forKey: TestStrip.stepKey)
        let model = EditorModel(sidecars: nil)
        addTeardownBlock { @MainActor in model.shutdown() }
        let undo = UndoManager()
        model.undoManager = undo
        await model.start(paths: paths, restoration: Task { nil })
        model.open(photo)
        try await waitUntil { model.image != nil && !model.rendering }
        return (model, undo)
    }

    /// The mean of an image's red, green and blue, 0…255.
    private func mean(_ image: CGImage) -> Double {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return Double(Int(pixel[0]) + Int(pixel[1]) + Int(pixel[2])) / 3
    }

    func testAClickOnABandSetsThePrintsExposureInOneUndo() async throws {
        let (model, undo) = try await developed()
        let strip = model.lab.testStrip
        let before = model.state
        strip.open()
        XCTAssertTrue(strip.shown)
        XCTAssertEqual(strip.step, .half)
        await strip.develop(longSide: 240)
        let bands = strip.bands
        let current = try XCTUnwrap(bands.firstIndex(where: \.current))
        XCTAssertNil(strip.print(bands[current]), "the print's own exposure is the canvas")
        let tones = try bands.filter { !$0.current }.map { mean(try XCTUnwrap(strip.print($0))) }
        for (lighter, darker) in zip(tones, tones.dropFirst()) { XCTAssertGreaterThan(lighter, darker, "more time is a darker print") }

        strip.choose(current + 1)
        XCTAssertFalse(strip.shown)
        XCTAssertEqual(PrintTone.stops(ofMultiplier: model.value(PrintTone.printExposure).double), bands[current + 1].stops, accuracy: 0.002)
        undo.undo()
        XCTAssertEqual(model.state, before, "one undo takes the strip's exposure back")
    }

    func testTheStripGoesWithTheEditItWasMadeOf() async throws {
        let (model, _) = try await developed()
        let strip = model.lab.testStrip
        strip.open()
        XCTAssertTrue(strip.shown)
        model.set(PrintTone.contrast, .number(20))
        XCTAssertFalse(strip.shown, "another edit puts it away")
        strip.open()
        model.set("io.scan_film", .bool(true))
        XCTAssertFalse(strip.available, "the film scanned as it is has no paper to expose")
        strip.close(); strip.open()
        XCTAssertFalse(strip.shown)
    }

    func testTheKeysGoFromBandToBand() async throws {
        let (model, _) = try await developed()
        let strip = model.lab.testStrip
        XCTAssertFalse(strip.key(53), "nothing to put away")
        strip.open()
        let current = try XCTUnwrap(strip.bands.firstIndex(where: \.current))
        XCTAssertTrue(strip.key(124))
        XCTAssertEqual(strip.marked, current + 1)
        for _ in 0..<9 { _ = strip.key(123) }
        XCTAssertEqual(strip.marked, 0)
        XCTAssertFalse(strip.key(0), "the other keys are the window's")
        strip.step = .quarter
        XCTAssertNil(strip.marked)
        XCTAssertEqual(UserDefaults.standard.double(forKey: TestStrip.stepKey), 0.25)
        XCTAssertTrue(strip.key(53))
        XCTAssertFalse(strip.shown)
    }
}
