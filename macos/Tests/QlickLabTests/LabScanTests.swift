// Qlick Lab — GPL-3.0-only.
import AppKit
import XCTest
@testable import QlickLab

/// A lab's finished scan: declared, kept from everything a film brings, changed back.
final class LabScanTests: XCTestCase {
    private func state(_ kind: ScanKind = .off) -> EditState {
        var state = EditState(params: .object([
            "prep": .object(["contrast": .number(4)]),
            "io": .object(["scan_film": .bool(false), "rotate_cw": .number(0)]),
            "spotting": .object(["spots": .array([])]),
            "reprint": .object(["kind": .string("off"), "warmth": .number(0), "highlights": .number(0)]),
        ]), film: "kodak_portra_400", paper: "kodak_portra_endura")
        state.params[ScanKind.path] = .string(kind.rawValue)
        return state
    }

    func testAFilmsChangesNeverReachAScan() {
        let scan = state(.color)
        var change = state()
        change.film = "kodak_gold_200"
        change.params["prep.contrast"] = .number(20)
        change.params["io.scan_film"] = .bool(true)
        change.params["io.rotate_cw"] = .number(1)
        change.params["reprint.warmth"] = .number(12)
        let kept = change.keepingScan(of: scan)
        XCTAssertEqual(kept.scan, .color, "only a declaration changes what it is")
        XCTAssertEqual(kept.film, "kodak_portra_400")
        XCTAssertEqual(kept.params["prep.contrast"], .number(4))
        XCTAssertEqual(kept.params["io.scan_film"], .bool(false))
        XCTAssertEqual(kept.params["io.rotate_cw"], .number(1), "its frame is its own")
        XCTAssertEqual(kept.params["reprint.warmth"], .number(12))
    }

    func testNoPhotographBecomesAScanByAChange() {
        var change = state(.color)
        change.params["reprint.warmth"] = .number(12)
        change.params["prep.contrast"] = .number(20)
        let kept = change.keepingScan(of: state())
        XCTAssertFalse(kept.isScan)
        XCTAssertEqual(kept.params["reprint.warmth"], .number(0))
        XCTAssertEqual(kept.params["prep.contrast"], .number(20))
    }

    func testDeclaringKeepsTheFilmForTheDayItsChangedBack() {
        let defaults = state().params
        var scan = state().declared(.color, defaults: defaults)
        scan.params["reprint.warmth"] = .number(30)
        let gray = scan.declared(.blackAndWhite, defaults: defaults)
        XCTAssertEqual(gray.scan, .blackAndWhite)
        XCTAssertEqual(gray.params["reprint.warmth"], .number(30), "from colour to black and white, its settings stay")
        XCTAssertEqual(gray.declared(.off, defaults: defaults), state(), "back as it was before")
    }

    func testARAWIsNeverAScan() {
        XCTAssertTrue(ScanKind.suits(URL(fileURLWithPath: "/a/0001.TIF")))
        XCTAssertTrue(ScanKind.suits(URL(fileURLWithPath: "/a/0001.jpg")))
        XCTAssertFalse(ScanKind.suits(URL(fileURLWithPath: "/a/L1000.DNG")))
    }

    func testTheCurvesPointsStayInOrder() {
        let straight = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)]
        XCTAssertEqual(PointCurve.points(.null), straight)
        let added = PointCurve.adding(CGPoint(x: 0.5, y: 0.7), to: straight)
        XCTAssertEqual(added?.index, 1)
        let points = added?.points ?? []
        XCTAssertNil(PointCurve.adding(CGPoint(x: 0.501, y: 0.2), to: points), "no room beside another")
        let pushed = PointCurve.moving(1, to: CGPoint(x: 1.4, y: -1), in: points)
        XCTAssertEqual(pushed[1].x, 0.99, accuracy: 1e-9)
        XCTAssertEqual(pushed[1].y, 0)
        XCTAssertEqual(PointCurve.points(PointCurve.value(points)), points)
        XCTAssertEqual(PointCurve.evaluate(straight, at: 0.3), 0.3, accuracy: 1e-9)
        XCTAssertEqual(PointCurve.evaluate(points, at: 0.5), 0.7, accuracy: 1e-9)
        var last = 0.0
        for step in 0...100 { let y = PointCurve.evaluate(points, at: Double(step) / 100); XCTAssertGreaterThanOrEqual(y, last - 1e-9); last = y }
    }

    func testBlackAndWhiteIsToldFromColour() throws {
        func image(_ color: (Int, Int) -> (CGFloat, CGFloat, CGFloat)) -> CGImage {
            let context = CGContext(data: nil, width: 40, height: 40, bitsPerComponent: 8, bytesPerRow: 160, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            for x in 0..<40 { for y in 0..<40 {
                let (r, g, b) = color(x, y)
                context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1)); context.fill(CGRect(x: x, y: y, width: 1, height: 1))
            } }
            return context.makeImage()!
        }
        let warm = try XCTUnwrap(ScanKind.colorSpread(image { x, _ in let v = CGFloat(x) / 45; return (v + 0.04, v + 0.02, v) }))
        let colored = try XCTUnwrap(ScanKind.colorSpread(image { x, y in (CGFloat(x) / 40, 0.4, CGFloat(y) / 40) }))
        XCTAssertLessThan(warm, ScanKind.graySpread, "a warm black and white scan is still black and white")
        XCTAssertGreaterThan(colored, ScanKind.graySpread)
    }

    func testABlackAndWhiteScanListsNoColour() {
        let paths = Set(ScanControls.all(.blackAndWhite).map(\.path))
        XCTAssertTrue(paths.isSuperset(of: ["reprint.keys.d", "reprint.highlights", "reprint.curve"]))
        XCTAssertTrue(paths.isDisjoint(with: ["reprint.warmth", "reprint.tint", "reprint.keys.c", "reprint.keys.m", "reprint.keys.y", "reprint.saturation", "reprint.color_boost", "reprint.curve_red", "reprint.mixer_hue.0"]))
        XCTAssertTrue(ScanControls.all(.off).isEmpty)
        let saved = Set(PresetSection.scanBlackAndWhite.paths)
        XCTAssertTrue(saved.isDisjoint(with: ["reprint.warmth", "reprint.tint", "reprint.keys.c", "reprint.keys.m", "reprint.keys.y"]))
        XCTAssertTrue(PresetSection.scanColor.paths.contains("reprint.warmth"))
        // What it was given in colour waits, unused: no edit in black and white.
        func scan(_ kind: ScanKind, _ key: String, _ value: JSONValue) -> JSONValue {
            .object(["reprint": .object(["kind": .string(kind.rawValue), key: value])])
        }
        for (key, value) in [("warmth", JSONValue.number(20)), ("keys", .object(["c": .number(2)])), ("mixer_hue", .array([.number(5)]))] {
            XCTAssertTrue(ScanKind.touched(scan(.color, key, value)), key)
            XCTAssertFalse(ScanKind.touched(scan(.blackAndWhite, key, value)), key)
        }
        XCTAssertTrue(ScanKind.touched(scan(.blackAndWhite, "keys", .object(["d": .number(1)]))))
    }
}

extension LabScanTests {
    /// A declaration alone isn't an edit: no dot on the contact sheet, nothing to reset.
    func testAScanOnlyDeclaredIsntEdited() {
        var scan = EditState(params: .object(["reprint": .object(["kind": .string("color"), "warmth": .number(0), "mixer_hue": .array([.number(0)]),
                                                                  "curve": PointCurve.value([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)])]),
                                              "spotting": .object(["spots": .array([])])]))
        XCTAssertFalse(scan.touched)
        XCTAssertFalse(PhotoSidecar.edited(in: .object(["film": .string("x"), "params": scan.params])))
        XCTAssertTrue(PhotoSidecar.edited(in: .object(["film": .string("x"), "params": scan.params, "crop": .object(["angle": .number(1)])])))
        scan.params["reprint.curve"] = PointCurve.value([CGPoint(x: 0, y: 0.1), CGPoint(x: 1, y: 1)])
        XCTAssertTrue(scan.touched)
        scan.params["reprint.curve"] = PointCurve.value([CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)])
        scan.params["reprint.white_point"] = .array([.number(0), .number(0), .number(0)])
        scan.params["reprint.keys"] = .object(["c": .number(0), "d": .number(0)])
        XCTAssertFalse(scan.touched)
        scan.params["reprint.keys.d"] = .number(-1)
        XCTAssertTrue(scan.touched)
        XCTAssertTrue(PhotoSidecar.edited(in: .object(["film": .string("x")])), "any other photograph's edits are edits")
    }
}

extension LabScanTests {
    /// A scan's saved settings hold all of its own and nothing else: not its declaration, not a mark made on one picture.
    func testAScansPresetHoldsItsSettingsAlone() {
        XCTAssertNil(PresetSection(ScanKind.off))
        XCTAssertEqual(PresetSection(ScanKind.color), .scanColor)
        XCTAssertEqual(PresetSection(ScanKind.blackAndWhite)?.scan, .blackAndWhite)
        XCTAssertFalse(PresetSection.film.contains { $0.scan != .off })
        for kind in [ScanKind.color, .blackAndWhite] {
            let paths = Set(PresetSection(kind)!.paths)
            XCTAssertFalse(paths.contains(ScanKind.path))
            XCTAssertTrue(paths.allSatisfy { $0.hasPrefix("reprint.") })
            // Every control of the panel is saved; a band of the mixer is in its property's list.
            // The points aside, read on each picture's own edge.
            let points = [ScanControls.blackPoint, ScanControls.whitePoint]
            XCTAssertTrue(paths.isDisjoint(with: points))
            for control in ScanControls.all(kind) where !points.contains(control.path) {
                let base = control.path.hasPrefix("reprint.mixer_") ? control.path.split(separator: ".").dropLast().joined(separator: ".") : control.path
                XCTAssertTrue(paths.contains(base), control.path)
            }
        }
        XCTAssertFalse(PresetSection.scanBlackAndWhite.paths.contains("reprint.saturation"))
    }
}

extension LabScanTests {
    /// A film photograph's curves, on the scene and on the print, are kept by a recipe, said once each, and are edits.
    func testTheCurvesOfAFilmPhotograph() throws {
        XCTAssertEqual(CurvePlace.film.count, 8)
        XCTAssertEqual(PointCurve.red.path(.print), "post.curve_red")
        XCTAssertTrue(Set(CurvePlace.print.paths).isSubset(of: EditorModel.postToneKept))
        let bent = PointCurve.value([CGPoint(x: 0, y: 0), CGPoint(x: 0.5, y: 0.6), CGPoint(x: 1, y: 1)])
        XCTAssertEqual(PointCurve.points(bent)[1].y, 0.6, accuracy: 1e-9)
        XCTAssertEqual(PointCurve.points(PointCurve.straight), [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 1)])
    }
}

extension LabScanTests {
    /// Apply writes the points asked for alone, never one that isn't a black or a white.
    func testApplyingToASelection() {
        XCTAssertTrue(BatchEdits().isEmpty)
        let black = JSONValue.array([.number(0.10004), .number(0.08), .number(0.06)]), white = JSONValue.array([.number(0.02), .number(0.02), .number(0.02)])
        var edits = BatchEdits(blackPoint: true)
        XCTAssertTrue(edits.scan)
        XCTAssertFalse(edits.film)
        XCTAssertEqual(edits.points(black: black, white: white).map(\.0), [ScanControls.blackPoint])
        XCTAssertEqual(edits.points(black: black, white: white)[0].1.array[0].double, 0.1, accuracy: 1e-9)
        edits.whitePoint = true
        XCTAssertEqual(edits.points(black: black, white: white).map(\.0), [ScanControls.blackPoint, ScanControls.whitePoint])
        XCTAssertTrue(edits.points(black: .null, white: .array([.number(0.9), .number(0.9), .number(0.9)])).isEmpty)
        XCTAssertTrue(BatchEdits(exposure: .auto).film)
        XCTAssertFalse(BatchEdits(pasted: .copied).isEmpty)
    }

    /// Saved grain goes to what a film develops alone, a saved setting to the scans of its kind alone.
    func testAppliedSettingsGoToTheirKind() {
        let grain = SectionPreset(name: "Off", values: ["film_render.grain.active": .bool(false)])
        let warm = SectionPreset(name: "Warm", values: [PresetSection.scanColor.paths[0]: .number(12)])
        let edits = BatchEdits(grain: grain, scanPresets: [.scanColor: warm])
        XCTAssertEqual(edits.settings(for: .off).map(\.0), ["film_render.grain.active"])
        XCTAssertEqual(edits.settings(for: .color).map(\.0), [PresetSection.scanColor.paths[0]])
        XCTAssertTrue(edits.settings(for: .blackAndWhite).isEmpty)
    }

    /// One change for a mixed selection: exposure reaches the photograph, and leaves the scan as it is.
    @MainActor func testOneChangeForAMixedSelection() async throws {
        let model = EditorModel()
        let change = try await model.batchChange(BatchEdits(exposure: .auto))
        var photo = EditState(params: .object(["prep": .object(["exposure_ev": .number(1.5)]), "camera": .object([:])]))
        XCTAssertEqual(change(photo)?.params["prep.exposure_ev"], .number(0))
        photo.params["reprint"] = .object(["kind": .string(ScanKind.color.rawValue)])
        XCTAssertNil(change(photo))
    }

    /// Whatever is chosen in Apply, only that changes: every other setting of the photograph and its crop stay, on a
    /// photograph a film develops as on a scan. (A recipe sets the film's look whole, and what's pasted all it holds.)
    @MainActor func testEachChoiceChangesOnlyItself() async throws {
        let model = EditorModel()
        let section: (PresetSection, [String: JSONValue]) -> SectionPreset = { SectionPreset(name: $0.title, values: $1) }
        var photo = EditState(params: .object([
            "io": .object(["raw_white_balance": .string("custom")]),
            "prep": .object(["exposure_ev": .number(1.5), "contrast": .number(12), "shadows": .number(8)]),
            "camera": .object(["auto_exposure": .bool(false)]),
            "film_render": .object(["grain": .object(["active": .bool(true)]), "halation": .object(["active": .bool(true)])]),
            "post": .object(["saturation": .number(5)]), "reprint": .object(["kind": .string(ScanKind.off.rawValue)])
        ]))
        photo.crop.angle = 3; photo.film = "kodak_gold_200"
        var scan = photo
        scan.params["reprint"] = .object(["kind": .string(ScanKind.color.rawValue), "warmth": .number(30), "contrast": .number(20),
                                          "keys": .object(["m": .number(5)])])
        /// The settings that differ, as paths.
        func paths(_ a: JSONValue, _ b: JSONValue, _ path: String = "") -> [String] {
            if a == b { return [] }
            guard a.object != nil || b.object != nil else { return [path] }
            return Set((a.object ?? [:]).keys).union((b.object ?? [:]).keys).flatMap { paths(a[$0], b[$0], path.isEmpty ? $0 : path + "." + $0) }
        }
        let allowed: [(String, BatchEdits, Set<String>, scans: Bool)] = [
            ("exposure, auto", BatchEdits(exposure: .auto), ["prep.exposure_ev", EditorModel.autoExposurePath, EditorModel.meteringPath, EditorModel.headroomPath, EditorModel.asShotExposurePath], false),
            ("exposure, as shot", BatchEdits(exposure: .asShot), ["prep.exposure_ev", EditorModel.autoExposurePath, EditorModel.meteringPath, EditorModel.headroomPath, EditorModel.asShotExposurePath], false),
            ("grain", BatchEdits(grain: section(.grain, ["film_render.grain.active": .bool(false)])), ["film_render.grain.active"], false),
            ("halation", BatchEdits(halation: section(.halation, ["film_render.halation.active": .bool(false)])), ["film_render.halation.active"], false),
        ]
        for (name, edits, may, _) in allowed {
            let change = try await model.batchChange(edits)
            let after = try XCTUnwrap(change(photo), name)
            let changed = Set(paths(photo.params, after.params))
            XCTAssertFalse(changed.isEmpty, name)
            XCTAssertTrue(changed.isSubset(of: may), "\(name) changed \(changed.subtracting(may))")
            XCTAssertEqual(after.crop, photo.crop, name); XCTAssertEqual(after.film, photo.film, name); XCTAssertEqual(after.border, photo.border, name)
            XCTAssertNil(change(scan), "\(name): a scan is left alone")
        }
        // The balance and the points, measured on each picture, are the settings they write; nothing else is written.
        let balance = BatchEdits(whiteBalance: true), points = BatchEdits(blackPoint: true, whitePoint: true)
        for edits in [balance, points] {
            let change = try await model.batchChange(edits)
            XCTAssertNil(change(photo)); XCTAssertNil(change(scan))
        }
        var balanced = photo
        balanced.setBalance((5200, 1))
        XCTAssertTrue(paths(photo.params, balanced.params).allSatisfy { $0.contains("white_balance") || $0.contains("temperature") || $0.contains("tint") })
        let read: JSONValue = .array([.number(0.1), .number(0.1), .number(0.1)])
        XCTAssertEqual(points.points(black: read, white: read).map(\.0), [ScanControls.blackPoint, ScanControls.whitePoint])
    }

    func testTheFilterByType() {
        let filter = LibraryFilter(source: "scan")
        XCTAssertTrue(filter.active)
        XCTAssertEqual(filter.asRules.rules, [SmartRule(field: .source, op: .is, value: "scan")])
        XCTAssertEqual(try JSONDecoder().decode(LibraryFilter.self, from: JSONEncoder().encode(filter)), filter)
    }
}
