// Qlick Lab — GPL-3.0-only.
import AppKit
import XCTest
@testable import QlickLab

/// Film Edges: a scan cropped to the photograph on its film, and back.
@MainActor final class FilmEdgesTests: XCTestCase {
    private let found = FilmEdges.Found(rect: CGRect(x: 0.04, y: 0.05, width: 0.92, height: 0.9), angle: 0.5, size: CGSize(width: 1500, height: 1000))
    private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private func assertEqual(_ a: CGRect, _ b: CGRect, accuracy: CGFloat = 1e-6, _ message: String = "", line: UInt = #line) {
        for (x, y) in [(a.minX, b.minX), (a.minY, b.minY), (a.width, b.width), (a.height, b.height)] { XCTAssertEqual(x, y, accuracy: accuracy, message, line: line) }
    }
    private func onFilm(_ crop: CropSettings, slack: CGFloat = 0.01, line: UInt = #line) {
        let size = found.size, film = found.rect.scaled(to: size).insetBy(dx: -slack, dy: -slack)
        XCTAssertTrue(CropGeometry.fits(crop.rect.scaled(to: size), angle: crop.angle, on: film, filmAngle: found.angle, photo: size), "\(crop.rect) at \(crop.angle)", line: line)
    }

    func testTheCropIsTheFrameLessItsMarginAndComesBack() {
        let plain = CropSettings()
        let cut = plain.filmed(found, margin: 0.01)
        XCTAssertEqual(cut.angle, 0.5)
        assertEqual(cut.rect, CGRect(x: 0.05, y: 0.065, width: 0.9, height: 0.87))
        XCTAssertEqual(cut.unfilmed, plain)
        // Again, with another margin: what comes back is still what there was at first.
        XCTAssertEqual(cut.filmed(found, margin: 0).unfilmed, plain)
        assertEqual(cut.filmed(found, margin: 0).rect, found.rect)
    }

    /// Found again, better: the crop moves to the new frame with its margin, its own angle and what comes back once off.
    /// One cropped by hand on its film since stays as it is.
    func testOneCutAlreadyFollowsAFrameFoundBetter() {
        let better = FilmEdges.Found(rect: CGRect(x: 0.04, y: 0.05, width: 0.91, height: 0.9), angle: 0.5, size: found.size)
        let plain = CropSettings()
        let cut = plain.filmed(found, margin: 0.01)
        XCTAssertEqual(cut.refilmed(better), plain.filmed(better, margin: 0.01))
        XCTAssertEqual(cut.refilmed(better).unfilmed, plain)
        XCTAssertEqual(cut.refilmed(found), cut)
        let turned = plain.filmed(found, margin: 0.01, turn: 2)
        XCTAssertEqual(turned.refilmed(better).angle, 2)
        var byHand = cut; byHand.rect = CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)
        XCTAssertEqual(byHand.refilmed(better), byHand)
        XCTAssertEqual(plain.refilmed(better), plain)
    }

    /// What was found in a scan is kept from one launch to the next, for as long as its file is the same.
    func testWhatWasFoundIsKept() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let scan = dir.appendingPathComponent("scan.tif"), bare = dir.appendingPathComponent("bare.tif"), kept = dir.appendingPathComponent("kept/readings.json")
        try Data([1]).write(to: scan); try Data([1]).write(to: bare)
        let key = try XCTUnwrap(ScanReadings.key(scan)), other = try XCTUnwrap(ScanReadings.key(bare))
        let readings = ScanReadings(file: kept)
        XCTAssertNil(readings.frame(key))
        readings.keep(found, for: key); readings.keep(nil, for: other); readings.save()
        let again = ScanReadings(file: kept)
        XCTAssertEqual(again.frame(key), .some(found))
        XCTAssertEqual(again.frame(other), .some(nil), "read, and it shows none")
        try Data([1, 2]).write(to: scan)
        XCTAssertNil(again.frame(try XCTUnwrap(ScanReadings.key(scan))))
        XCTAssertNil(ScanReadings.key(dir.appendingPathComponent("gone.tif")))
    }

    /// In Apply, a scan alone has points and film's edges to read; any photograph can be levelled.
    func testWhatApplyReadsOnAPicture() {
        for edits in [BatchEdits(filmEdges: true), BatchEdits(blackPoint: true)] {
            XCTAssertFalse(edits.isEmpty)
            XCTAssertTrue(edits.reads(scan: true)); XCTAssertFalse(edits.reads(scan: false))
        }
        let level = BatchEdits(straighten: true)
        XCTAssertFalse(level.isEmpty)
        XCTAssertTrue(level.reads(scan: true)); XCTAssertTrue(level.reads(scan: false))
        XCTAssertFalse(BatchEdits(exposure: .auto).reads(scan: true))
    }

    func testLevellingSeveralNeedsTwoReadingsThatAgree() {
        XCTAssertTrue(AutoStraighten.agree(1.2, 0.8))
        XCTAssertFalse(AutoStraighten.agree(-1.5, 0.4))
    }

    /// Levelled for several as with the dial: the whole frame, then again at another angle, a crop made by hand, a scan cut to its film.
    func testLevellingInApplyKeepsTheCrop() {
        let size = CGSize(width: 1500, height: 1000)
        let once = CropSettings().straightened(to: 2, size: size)
        XCTAssertEqual(once.angle, 2)
        XCTAssertTrue(CropGeometry.fits(once.rect.scaled(to: size), angle: 2, photo: size))
        XCTAssertEqual(once.straightened(to: 1, size: size), CropSettings().straightened(to: 1, size: size), "no smaller for having been turned before")
        XCTAssertEqual(once.straightened(to: 0, size: size), CropSettings())
        var hand = CropSettings(); hand.rect = CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.2); hand.aspect = .freeform
        assertEqual(hand.straightened(to: 2, size: size).rect, hand.rect)
        let cut = CropSettings().filmed(found, margin: 0.004).straightened(to: 3, size: size)
        XCTAssertEqual(cut.angle, 3)
        onFilm(cut)
        XCTAssertEqual(cut.unfilmed, CropSettings())
    }

    /// A photograph levelled by hand stays level, and one cropped to a ratio keeps it: neither shows any border.
    func testWhatWasChosenStays() {
        for angle in [-4.0, 2, 12] {
            let cut = CropSettings(angle: angle).filmed(found, margin: 0)
            XCTAssertEqual(cut.angle, angle)
            onFilm(cut)
            XCTAssertGreaterThan(cut.rect.width, 0.6)
        }
        let square = CropSettings(rect: CGRect(x: 1.0 / 6, y: 0, width: 2.0 / 3, height: 1), aspect: .square)
        let cut = square.filmed(found, margin: 0)
        XCTAssertEqual(cut.rect.width * 1500, cut.rect.height * 1000, accuracy: 1e-6)
        XCTAssertEqual(cut.rect.height, 0.9, accuracy: 1e-9)
        XCTAssertEqual(cut.aspect, .square)
        onFilm(cut)
        XCTAssertEqual(cut.unfilmed, square)
    }

    func testACropByHandWithoutBordersIsKnown() {
        XCTAssertFalse(CropSettings().isInside(found))
        XCTAssertTrue(CropSettings(rect: CGRect(x: 0.2, y: 0.2, width: 0.5, height: 0.5)).isInside(found))
        XCTAssertFalse(CropSettings(rect: CGRect(x: 0.01, y: 0.2, width: 0.5, height: 0.5)).isInside(found))
        XCTAssertFalse(CropSettings().filmed(found, margin: 0.01).isInside(found))
    }

    /// In the crop tool, upright or turned a quarter: on, straightened, given a ratio, then off.
    func testTheCropToolStaysOnTheFilm() {
        for rotation in 0..<4 {
            let photo = rotation % 2 == 0 ? CGSize(width: 1500, height: 1000) : CGSize(width: 1000, height: 1500)
            var start = EditState()
            start.crop = CropSettings(rect: CGRect(x: 0.02, y: 0.1, width: 0.9, height: 0.8), aspect: .freeform)
            let session = CropSession(start: start, photo: photo, rotation: rotation)
            session.cut(to: found)
            XCTAssertEqual(session.angle, 0.5)
            onFilm(session.settings)
            for angle in [3.0, -2, 0] {
                session.beginStraightening(); session.straighten(to: angle); session.endStraightening()
                XCTAssertEqual(session.settings.angle, angle)
                onFilm(session.settings, slack: 2)
            }
            // Turned back as it lay, it's the whole frame again.
            session.beginStraightening(); session.straighten(to: 0.5); session.endStraightening()
            assertEqual(session.settings.rect, start.crop.filmed(found, margin: FilmEdges.margin / 100).rect, accuracy: 1e-4)
            session.beginStraightening(); session.straighten(to: 0); session.endStraightening()
            session.choose(.fiveFour)
            onFilm(session.settings)
            XCTAssertEqual(session.shown.width / session.shown.height, rotation % 2 == 0 ? 1.25 : 0.8, accuracy: 1e-6)
            // The margin leaves the angle as it's been turned.
            let margin = FilmEdges.margin
            defer { FilmEdges.margin = margin }
            session.filmMargin = 2
            XCTAssertEqual(session.settings.film?.margin ?? 0, 0.02, accuracy: 1e-12)
            XCTAssertEqual(session.settings.angle, 0)
            session.toggleFilm(URL(fileURLWithPath: "/none"), engine: nil)
            XCTAssertEqual(session.settings, start.crop)
        }
    }

    func testTheOriginalRatioIsTheFramesOwn() {
        let session = CropSession(start: EditState(), photo: found.size, rotation: 0)
        session.cut(to: found)
        let cut = session.shown
        session.choose(.original)
        assertEqual(session.shown, cut, accuracy: 1e-3)
        session.reset()
        XCTAssertNil(session.settings.film)
        XCTAssertFalse(session.settings.cropped)
    }

    /// Kept in the sidecar whole, and gone from it once off; pasted on another photograph, it's a crop like any other.
    func testItIsStoredWholeAndGoesWhole() throws {
        let table = try SidecarDefaults.load(version: 1, data: root.appendingPathComponent("data"))
        var state = EditState(); state.film = "f"; state.paper = "p"
        let known: [String: [JSONValue]] = ["crop": [table.crop, CropSettings.keys]]
        func patch(_ state: EditState) -> SidecarPatch {
            SidecarPatch(variant: "a", edits: PhotoSidecar.encodeEdits(state, matchSolved: false, table: table), known: known, defaultsVersion: 1, app: "test")
        }
        state.crop.angle = 2
        let before = state
        state.crop = state.crop.filmed(found, margin: 0.004)
        let on = try XCTUnwrap(try patch(state).applied(to: nil))
        let read = try PhotoSidecar.decodeEdits(try XCTUnwrap(PhotoSidecar(raw: on).variants.first?.edits), table: table).state
        XCTAssertEqual(read.crop, state.crop)
        let off = try XCTUnwrap(try patch(before).applied(to: on))
        let edits = try XCTUnwrap(PhotoSidecar(raw: off).variants.first?.edits)
        XCTAssertEqual(edits["crop"]["film"], .null)
        XCTAssertEqual(try PhotoSidecar.decodeEdits(edits, table: table).state.crop, before.crop)
        // Taken back by undo once its margin was changed: never half of it left.
        var later = state
        later.crop = later.crop.filmed(found, margin: 0.02)
        let undone = SidecarChange(before: try patch(before).applied(to: nil), after: on).undone(in: try patch(later).applied(to: on))
        XCTAssertNoThrow(try PhotoSidecar.decodeEdits(try XCTUnwrap(PhotoSidecar(raw: try XCTUnwrap(undone)).variants.first?.edits), table: table))
        let pasted = EditGroup.merge([.cropAndRotation], from: state, into: EditState())
        XCTAssertNil(pasted.crop.film)
        XCTAssertEqual(pasted.crop.rect, state.crop.rect)
    }

    /// Through the engine: a drawn scan is found, and a photograph without borders is not.
    func testTheEngineFindsADrawnScan() async throws {
        let helper = root.appendingPathComponent("target/release/spektrafilm-native")
        guard FileManager.default.isExecutableFile(atPath: helper.path) else { throw XCTSkip("Build the release helper first") }
        let engine = try EngineClient(paths: EnginePaths(helper: helper, exporter: root.appendingPathComponent("target/release/spektrafilm-f64"), data: root.appendingPathComponent("data")))
        defer { engine.stop() }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("film-edges-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func scan(_ frame: CGRect, _ name: String) throws -> URL {
            let context = try XCTUnwrap(CGContext(data: nil, width: 3000, height: 2000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(gray: 0.06, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 3000, height: 2000))
            context.clip(to: frame)
            let gradient = CGGradient(colorsSpace: nil, colors: [CGColor(red: 0.3, green: 0.4, blue: 0.3, alpha: 1), CGColor(red: 0.6, green: 0.7, blue: 0.8, alpha: 1)] as CFArray, locations: nil)!
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 3000, y: 2000), options: [])
            let file = directory.appendingPathComponent(name)
            try XCTUnwrap(NSBitmapImageRep(cgImage: XCTUnwrap(context.makeImage())).representation(using: .png, properties: [:])).write(to: file)
            return file
        }
        // Core Graphics draws from the bottom: 80 off the top, 120 off the foot.
        let read = try await FilmEdges.find(in: scan(CGRect(x: 100, y: 120, width: 2700, height: 1800), "film.png"), engine: engine)
        let film = try XCTUnwrap(read)
        XCTAssertEqual(film.size, CGSize(width: 1536, height: 1024))
        XCTAssertEqual(film.angle, 0)
        assertEqual(film.rect, CGRect(x: 100.0 / 3000, y: 80.0 / 2000, width: 0.9, height: 0.9), accuracy: 0.003)
        let none = try await FilmEdges.find(in: scan(CGRect(x: 0, y: 0, width: 3000, height: 2000), "plain.png"), engine: engine)
        XCTAssertNil(none)
    }
}
