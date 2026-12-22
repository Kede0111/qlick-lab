import AppKit
import XCTest
@testable import QlickLab

/// Dodge and burn masks and spotting: what the sidecar keeps, and where the edges burn falls.
@MainActor final class RetouchTests: XCTestCase {
    func testAMaskReadsWhatItLacksAsDefaults() throws {
        let json: JSONValue = .object(["kind": .string("wand"), "stops": .number(-1.5), "points": .array([.array([.number(0.25), .number(0.75)])])])
        let mask = try XCTUnwrap(json.decoded(LabMask.self))
        XCTAssertEqual(mask.kind, .wand)
        XCTAssertEqual(mask.stops, -1.5)
        XCTAssertEqual(mask.point, [CGPoint(x: 0.25, y: 0.75)])
        XCTAssertTrue(mask.enabled)
        XCTAssertFalse(mask.invert)
        // An unknown shape (from a later lab) is read as a card, not lost.
        XCTAssertEqual(JSONValue.object(["kind": .string("stencil")]).decoded(LabMask.self)?.kind, .card)
    }

    func testMasksAndSpotsGoThroughTheEngineJSONUnchanged() {
        var mask = LabMask(kind: .hand)
        mask.strokes = [[[0.1, 0.2], [0.3, 0.4]]]
        mask.invert = true
        XCTAssertEqual(JSONValue.encoding([mask]).decoded([LabMask].self), [mask])
        var spot = LabSpot(at: CGPoint(x: 0.4, y: 0.6), radius: 0.01)
        spot.end = [0.5, 0.6]
        XCTAssertEqual(JSONValue.encoding([spot]).decoded([LabSpot].self), [spot])
        // No source yet: the key is left out, which the engine reads as "look for one".
        guard case .object(let fields) = JSONValue.encoding(spot) else { return XCTFail() }
        XCTAssertNil(fields["source"])
    }

    func testStopsReadAsOnAnFStopTimer() {
        XCTAssertEqual(LabMask.stopsText(0.5), "½ stop")
        XCTAssertEqual(LabMask.stopsText(1), "1 stop")
        XCTAssertEqual(LabMask.stopsText(4.0 / 3), "1⅓ stops")
        var mask = LabMask(kind: .card)
        mask.stops = -0.5
        XCTAssertEqual(mask.words, "Dodge ½ stop")
        mask.stops = 2
        XCTAssertEqual(mask.words, "Burn 2 stops")
        mask.grade = 1.5
        XCTAssertEqual(mask.words, "Burn 2 stops, Grade +1½")
        mask.stops = 0; mask.grade = -0.5
        XCTAssertEqual(mask.words, "Grade −½")
        // A mask saved before grades reads none.
        XCTAssertEqual(JSONValue.object(["kind": .string("card")]).decoded(LabMask.self)?.grade, 0)
    }

    /// The saved lists are kept whatever their length; the defaults are empty.
    func testSavedListsAreRestoredAsSaved() {
        let defaults: JSONValue = .object(["spotting": .object(["spots": .array([])]), "dodge_burn": .object(["masks": .array([])])])
        let mask = JSONValue.encoding(LabMask(kind: .gradient)), spot = JSONValue.encoding(LabSpot(at: .zero, radius: 0.02))
        let saved: JSONValue = .object(["spotting": .object(["spots": .array([spot, spot])]), "dodge_burn": .object(["masks": .array([mask])])])
        let restored = defaults.restoring(saved)
        XCTAssertEqual(restored["spotting"]["spots"].array.count, 2)
        XCTAssertEqual(restored["dodge_burn"]["masks"].array, [mask])
    }

    func testCornersOfNoCropAreTheFrame() {
        let corners = CropSettings().corners(in: CGSize(width: 600, height: 400))
        let expected = [CGPoint(x: 0, y: 0), CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 1), CGPoint(x: 0, y: 1)]
        for (a, b) in zip(corners, expected) {
            XCTAssertEqual(a.x, b.x, accuracy: 1e-9); XCTAssertEqual(a.y, b.y, accuracy: 1e-9)
        }
    }

    func testCornersFollowTheCropAndItsStraightening() {
        let size = CGSize(width: 600, height: 400)
        var crop = CropSettings(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let flat = crop.corners(in: size)
        XCTAssertEqual(flat[0].x, 0.25, accuracy: 1e-9); XCTAssertEqual(flat[0].y, 0.25, accuracy: 1e-9)
        XCTAssertEqual(flat[2].x, 0.75, accuracy: 1e-9); XCTAssertEqual(flat[2].y, 0.75, accuracy: 1e-9)
        crop.angle = 5
        let turned = crop.corners(in: size)
        // Turned about the photograph's middle: the middle stays, the corners move.
        let mid = CGPoint(x: turned.map(\.x).reduce(0, +) / 4, y: turned.map(\.y).reduce(0, +) / 4)
        XCTAssertEqual(mid.x, 0.5, accuracy: 1e-9); XCTAssertEqual(mid.y, 0.5, accuracy: 1e-9)
        XCTAssertGreaterThan(hypot(turned[0].x - flat[0].x, turned[0].y - flat[0].y), 0.005)
        // Still a rectangle, in pixels: its sides as long as the crop's.
        let top = hypot((turned[1].x - turned[0].x) * size.width, (turned[1].y - turned[0].y) * size.height)
        XCTAssertEqual(top, crop.pixels(in: size).width, accuracy: 1e-6)
    }

    func testTheEdgesBurnLiesOnThePrint() {
        var state = EditState()
        var edges = LabMask(kind: .edges)
        edges.point = [.zero, .zero, .zero, .zero]
        state.params[EditorModel.masksPath] = .encoding([edges, LabMask(kind: .card)])
        state.crop = CropSettings(rect: CGRect(x: 0.1, y: 0.2, width: 0.5, height: 0.6))
        let placed = state.edgesOnPrint(frame: CGSize(width: 1000, height: 1000))
        let masks = placed.params[EditorModel.masksPath].decoded([LabMask].self) ?? []
        XCTAssertEqual(masks.count, 2)
        XCTAssertEqual(masks[0].point.first?.x ?? 0, 0.1, accuracy: 1e-9)
        XCTAssertEqual(masks[0].point.first?.y ?? 0, 0.2, accuracy: 1e-9)
        // The other masks are left as they were.
        XCTAssertEqual(masks[1], LabMask(kind: .card))
    }

    /// A point cut short (a damaged file, or one changed by hand) is left out, never read past its end; the strokes
    /// keep their places, which the brush sizes follow.
    func testAPointCutShortIsLeftOut() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"dodge_burn": {"masks": [{"kind": "hand", "stops": 1, "strokes": [[[0.1, 0.2], [0.3]], [[0.5]]], "stroke_radii": [0.02, 0.04],
                                   "erase": [[[0.4], [0.6, 0.7]]], "points": [[0.9], [0.8, 0.7]], "radii": [0.3]}]},
         "spotting": {"spots": [{"x": 0.4, "y": 0.6, "radius": 0.01, "source": [0.2], "end": [0.5]}],
                      "heals": [{"points": [[0.1], [0.2, 0.3]], "radius": 0.02, "source_offset": [0.1]}]}}
        """.utf8))
        var params = json
        params.mendRetouching()
        // Read as it is, or from the settings mended for the engine: the same.
        for params in [json, params] {
            let mask = try XCTUnwrap(params[EditorModel.masksPath].decoded([LabMask].self)?.first)
            XCTAssertEqual(mask.strokes, [[[0.1, 0.2]], []])
            XCTAssertEqual(mask.erase, [[[0.6, 0.7]]])
            XCTAssertEqual(mask.points, [[0.8, 0.7]])
            XCTAssertEqual(mask.radii, [0.1, 0.1])
            XCTAssertEqual(mask.stops, 1)
            let spot = try XCTUnwrap(params[EditorModel.spotsPath].decoded([LabSpot].self)?.first)
            XCTAssertNil(spot.source); XCTAssertNil(spot.end)
            let heal = try XCTUnwrap(params[EditorModel.healsPath].decoded([LabHeal].self)?.first)
            XCTAssertEqual(heal.points, [[0.2, 0.3]]); XCTAssertNil(heal.sourceOffset)
        }
        guard case .array(let masks) = params[EditorModel.masksPath] else { return XCTFail() }
        XCTAssertEqual(masks[0]["strokes"], .array([.array([.array([.number(0.1), .number(0.2)])]), .array([])]), "nothing cut short goes to the engine")
    }

    func testWholeRetouchingIsLeftAsItIs() throws {
        let json = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"dodge_burn": {"masks": [{"kind": "hand", "strokes": [[[0.1, 0.2]]], "later": 3}]}, "spotting": {"spots": [], "heals": [{"points": [[0.1, 0.2]], "source_offset": null}]}}
        """.utf8))
        var params = json
        params.mendRetouching()
        XCTAssertEqual(params, json, "what a later lab wrote stays")
    }
}
