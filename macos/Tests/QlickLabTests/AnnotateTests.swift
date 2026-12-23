// Qlick Lab — GPL-3.0-only.
import AppKit
import XCTest
@testable import QlickLab

/// The Annotate room: what's drawn on the contact sheet, kept in the catalogue, following its photograph, and never
/// more than a drawing.
@MainActor final class AnnotateTests: XCTestCase {
    private func mark(_ kind: SheetMark.Kind = .arrow, variant: Int = 0, _ points: [CGPoint] = [CGPoint(x: -0.3, y: 0.2), CGPoint(x: 0.1, y: -0.1)]) -> SheetMark {
        SheetMark(kind: kind, variant: variant, seed: 7, weight: 0.014, points: points)
    }

    private func catalogue() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("annotate-\(UUID().uuidString)", isDirectory: true) }

    // MARK: The elements

    /// Fourteen ways to draw an arrow, none the same as another: compared by the way their ink covers the box.
    func testEveryVersionOfAnElementIsDrawnItsOwnWay() {
        XCTAssertGreaterThanOrEqual(InkShapes.count(.arrow), 10)
        for kind in AnnotateTool.elements {
            var seen: [[Int]] = []
            for variant in 0..<InkShapes.count(kind) {
                let strokes = InkShapes.strokes(kind, variant: variant, from: CGPoint(x: 0, y: 100), to: CGPoint(x: 160, y: 0), weight: 3, seed: 5)
                XCTAssertFalse(strokes.isEmpty, "\(kind) \(variant)")
                let paths = BristleInk.paths(strokes, seed: 5)
                XCTAssertFalse(paths.isEmpty, "\(kind) \(variant)")
                for path in paths {
                    let box = path.boundingBoxOfPath
                    XCTAssertTrue(box.minX.isFinite && box.maxX.isFinite && box.width < 400, "\(kind) \(variant)")
                }
                let way = strokes.flatMap { stroke in [stroke.nib == .brush ? 1 : 0, Int(stroke.widths.max() ?? 0)] + stroke.points.map { Int($0.x.rounded()) * 1000 + Int($0.y.rounded()) } }
                XCTAssertFalse(seen.contains(way), "\(kind) \(variant) is another's double")
                seen.append(way)
            }
        }
    }

    /// The same drawing every time it's drawn: the sheet, the room and the print show one line, not three.
    func testAMarkIsAlwaysTheSameInk() {
        let one = mark(.frame, variant: 3)
        XCTAssertEqual(BristleInk.paths(one.strokes, seed: one.seed), BristleInk.paths(one.strokes, seed: one.seed))
    }

    func testEveryVersionComesBeforeAnyComesBack() {
        let desk = AnnotateDesk()
        let kept = desk.options
        defer { desk.options = kept }
        desk.hold(nil, of: .arrow)
        let count = InkShapes.count(.arrow)
        XCTAssertEqual(Set((0..<count).map { _ in desk.next(.arrow) }).count, count)
        var last = -1
        for _ in 0..<count * 3 { let next = desk.next(.arrow); XCTAssertNotEqual(next, last); last = next }
        desk.hold(4, of: .arrow)
        XCTAssertEqual([desk.next(.arrow), desk.next(.arrow)], [4, 4])
    }

    func testTheToolsHaveKeysOfTheirOwn() {
        XCTAssertEqual(Set(AnnotateTool.all.map(\.key)).count, AnnotateTool.all.count)
        XCTAssertEqual(Set(AnnotateTool.all.map(\.title)).count, AnnotateTool.all.count)
        for tool in AnnotateTool.all { XCTAssertNotNil(NSImage(systemSymbolName: tool.symbol, accessibilityDescription: nil), tool.symbol) }
    }

    // MARK: Places

    /// A drawing keeps its place on the photograph, upright or on its side, at any size.
    func testADrawingFollowsItsPicture() {
        let p = CGPoint(x: 0.21, y: -0.12)
        let flat = SheetMarkDrawing.place(CGRect(x: 100, y: 50, width: 300, height: 200), turned: false)
        XCTAssertEqual(p.applying(flat).x, 250 + 0.21 * 300, accuracy: 1e-6)
        XCTAssertEqual(p.applying(flat).y, 150 - 0.12 * 300, accuracy: 1e-6)
        let side = SheetMarkDrawing.place(CGRect(x: 100, y: 50, width: 300, height: 200), turned: true)
        let back = p.applying(side).applying(side.inverted())
        XCTAssertEqual(back.x, p.x, accuracy: 1e-9)
        XCTAssertEqual(back.y, p.y, accuracy: 1e-9)
        // On its side, the photograph's long side (its y) runs along the picture's width.
        let top = CGPoint(x: 0, y: -0.5).applying(side), foot = CGPoint(x: 0, y: 0.5).applying(side)
        XCTAssertEqual(abs(top.x - foot.x), 300, accuracy: 1e-6)
        XCTAssertEqual(top.y, foot.y, accuracy: 1e-6)
    }

    func testAHandleStretchesFromTheOppositeCorner() {
        let ring = mark(.ring, [CGPoint(x: 0, y: 0), CGPoint(x: 0.2, y: 0.1)])
        let wide = AnnotateCanvas.resized(ring, box: CGRect(x: 0, y: 0, width: 0.2, height: 0.1), handle: 2, to: CGPoint(x: 0.4, y: 0.3), square: false)
        XCTAssertEqual(wide.points[0].x, 0, accuracy: 1e-9)
        XCTAssertEqual(wide.points[1].x, 0.4, accuracy: 1e-9)
        XCTAssertEqual(wide.points[1].y, 0.3, accuracy: 1e-9)
        // Pushed past its own corner it stays a thing one can take hold of.
        let least = AnnotateCanvas.resized(ring, box: CGRect(x: 0, y: 0, width: 0.2, height: 0.1), handle: 2, to: CGPoint(x: -1, y: -1), square: false)
        XCTAssertGreaterThan(least.points[1].x - least.points[0].x, 0.01)
        let arrow = AnnotateCanvas.resized(mark(), box: .zero, handle: 1, to: CGPoint(x: 0.4, y: 0.4), square: false)
        XCTAssertEqual(arrow.points, [CGPoint(x: -0.3, y: 0.2), CGPoint(x: 0.4, y: 0.4)])
    }

    // MARK: The catalogue

    func testAMarkIsReadBackAsWritten() throws {
        var line = mark(.brush, (0..<50).map { CGPoint(x: CGFloat($0) / 100 - 0.25, y: 0.125) })
        line.pressure = Array(repeating: 0.75, count: 50)
        line.ink = .white
        let back = try JSONDecoder().decode(SheetMark.self, from: JSONEncoder().encode(line))
        XCTAssertEqual(back.id, line.id)
        XCTAssertEqual(back.kind, .brush)
        XCTAssertEqual(back.ink, .white)
        XCTAssertEqual(back.pressure, line.pressure)
        XCTAssertEqual(back.weight, line.weight, accuracy: 1e-5)
        for (a, b) in zip(back.points, line.points) { XCTAssertEqual(a.x, b.x, accuracy: 1e-5); XCTAssertEqual(a.y, b.y, accuracy: 1e-5) }
    }

    func testTheCatalogueKeepsThemAndTheyFollowAFolder() {
        let directory = catalogue()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = ProjectStore(directory: directory)
        let photo = URL(fileURLWithPath: "/Volumes/NAS/Roll/a.DNG", isDirectory: false)
        store.setAnnotations([ProjectStore.annotationKey(photo): [mark()]])
        XCTAssertEqual(ProjectStore(directory: directory).annotations(on: photo).count, 1)
        store.relocate(from: "/Volumes/NAS/Roll", to: "/Volumes/Backup/Roll")
        XCTAssertTrue(store.annotations(on: photo).isEmpty)
        XCTAssertEqual(store.annotations(on: URL(fileURLWithPath: "/Volumes/Backup/Roll/a.DNG", isDirectory: false)).count, 1)
        store.setAnnotations([ProjectStore.annotationKey(URL(fileURLWithPath: "/Volumes/Backup/Roll/a.DNG", isDirectory: false)): []])
        XCTAssertTrue(store.annotations.isEmpty)
    }

    /// A file written by a later version is neither read nor written over.
    func testAFileFromALaterVersionIsLeftAlone() throws {
        let directory = catalogue()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let later = Data(#"{"qlick":{"schema":99,"marks":{}}}"#.utf8)
        try later.write(to: AnnotationsFile.url(inCatalog: directory))
        let store = ProjectStore(directory: directory)
        store.setAnnotations(["/a.DNG": [mark()]])
        XCTAssertEqual(try Data(contentsOf: AnnotationsFile.url(inCatalog: directory)), later)
    }

    // MARK: The room

    func testDrawingIsOneUndoStepAndChangesNothingElse() {
        let model = EditorModel()
        defer { model.shutdown() }
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let lab = model.lab, photo = URL(fileURLWithPath: "/tmp/annotate-\(UUID().uuidString).DNG", isDirectory: false), key = ProjectStore.annotationKey(photo)
        let before = model.library.summary(for: photo)
        undo.beginUndoGrouping()
        lab.annotate("Ring", [key: [mark(.ring), mark(.cross)]])
        undo.endUndoGrouping()
        XCTAssertEqual(lab.projects.annotations(on: photo).count, 2)
        XCTAssertEqual(model.library.summary(for: photo).flag, before.flag)
        XCTAssertEqual(model.library.summary(for: photo).rating, before.rating)
        XCTAssertEqual(undo.undoActionName, "Ring")
        undo.undo()
        XCTAssertTrue(lab.projects.annotations(on: photo).isEmpty)
        undo.redo()
        XCTAssertEqual(lab.projects.annotations(on: photo).count, 2)
        undo.undo()
    }

    func testTheRoomFollowsTheContactSheetInTheLab() {
        XCTAssertEqual(LabPart.of(.annotate), .lab)
        XCTAssertEqual(Workspace.ordered.firstIndex(of: .annotate), Workspace.ordered.firstIndex(of: .contactSheet).map { $0 + 1 })
    }

    /// Shown on the sheet unless hidden; never printed unless asked for.
    func testAPrintLeavesThemOutUnlessAsked() {
        XCTAssertTrue(SheetOptions().showAnnotations)
        XCTAssertFalse(SheetPrintOptions().showsAnnotations)
        var options = SheetPrintOptions()
        options.showsAnnotations = true
        XCTAssertTrue(options.showsAnnotations)
    }
}
