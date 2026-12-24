// Qlick Lab — GPL-3.0-only.
import AppKit
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import QlickLab

/// The hand in the Annotate room, with the mouse's own events: a drawing is where the hand puts it, as large as the hand
/// draws it.
@MainActor final class AnnotateHandTests: XCTestCase {
    private var model: EditorModel!, canvas: AnnotateCanvas!, window: NSWindow!, kept = AnnotateOptions(), sideways = true
    private var desk: AnnotateDesk { model.lab.annotateDesk }

    /// Two photographs, one lying and one upright (lying on its side on the strip), and the canvas over them.
    override func setUp() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("annotate-hand-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for (name, orientation) in [("a.jpg", 1), ("b.jpg", 6)] {
            let context = CGContext(data: nil, width: 60, height: 40, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            let file = CGImageDestinationCreateWithURL(dir.appendingPathComponent(name) as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
            CGImageDestinationAddImage(file, context.makeImage()!, [kCGImagePropertyOrientation: orientation] as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(file))
        }
        model = EditorModel()
        let library = model.library, watching = Task { await library.watch(dir) }
        let deadline = Date().addingTimeInterval(20)
        while !(library.summariesLoaded && !library.loading && library.files.count == 2), Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        watching.cancel()
        for file in library.files { model.aspects.note(file.url, image: Self.blank(file.url.lastPathComponent == "a.jpg" ? (60, 40) : (40, 60))) }
        kept = desk.options
        desk.options = AnnotateOptions()
        sideways = model.lab.sheet.sidewaysVerticals
        model.lab.sheet.sidewaysVerticals = true
        canvas = AnnotateCanvas(model: model)
        desk.canvas = canvas
        canvas.frame = CGRect(x: 0, y: 0, width: 1300, height: 860)
        window = NSWindow(contentRect: canvas.frame, styleMask: .borderless, backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.contentView = canvas
        XCTAssertEqual(canvas.files.count, 2)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
    }

    override func tearDown() async throws {
        desk.options = kept
        model.lab.sheet.sidewaysVerticals = sideways
        model.lab.annotate("Clear", Dictionary(uniqueKeysWithValues: canvas.files.map { (ProjectStore.annotationKey($0.url), []) }))
        window.contentView = nil
        model.shutdown()
        canvas = nil; window = nil; model = nil
    }

    private static func blank(_ size: (Int, Int)) -> CGImage {
        CGContext(data: nil, width: size.0, height: size.1, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
    }

    /// A press on a frame, dragged through places of its picture (fractions from its top left as it lies).
    private func press(_ frame: Int, _ way: (CGFloat, CGFloat)..., with flags: NSEvent.ModifierFlags = []) {
        let points = way.map { canvas.windowPoint(frame: frame, $0.0, $0.1)! }
        func event(_ type: NSEvent.EventType, _ at: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        canvas.mouseDown(with: event(.leftMouseDown, points[0]))
        for p in points.dropFirst() { canvas.mouseDragged(with: event(.leftMouseDragged, p)) }
        canvas.mouseUp(with: event(.leftMouseUp, points.last!))
    }

    private func marks(_ frame: Int) -> [SheetMark] { model.lab.projects.annotations(on: canvas.files[frame].url) }

    /// Close on one photograph, a tiny rectangle at the foot of its left side, drawn or laid at a click.
    func testASmallRectangleGoesWhereItsDrawn() throws {
        canvas.fly(to: 0, animated: false)
        desk.tool = .draw(.frame)
        press(0, (0.05, 0.9), (0.06, 0.92), (0.08, 0.94))
        let drawn = try XCTUnwrap(marks(0).first)
        // On the photograph, a fraction u, v of its picture is at u − ½, (v − ½) × ⅔.
        XCTAssertEqual(drawn.box.midX, 0.065 - 0.5, accuracy: 2e-3)
        XCTAssertEqual(drawn.box.midY, (0.92 - 0.5) * 2 / 3, accuracy: 2e-3)
        XCTAssertEqual(drawn.box.width, 0.03, accuracy: 2e-3)
        XCTAssertLessThanOrEqual(drawn.line, drawn.box.width * 0.2 + 1e-6)
        // A click lays the same again, its middle there.
        press(0, (0.4, 0.2))
        let again = try XCTUnwrap(marks(0).last)
        XCTAssertEqual(marks(0).count, 2)
        XCTAssertEqual(again.box.midX, -0.1, accuracy: 2e-3)
        XCTAssertEqual(again.box.width, drawn.box.width, accuracy: 1e-3)
        XCTAssertEqual(again.box.height, drawn.box.height, accuracy: 1e-3)
        // What was just laid is in hand; the tool too.
        XCTAssertEqual(desk.selected, [again.id])
        XCTAssertEqual(desk.tool, .draw(.frame))
    }

    /// Every element is laid under the pointer, wherever that is, and ⌥ takes the whole photograph.
    func testAClickLaysUnderThePointer() throws {
        canvas.fly(to: 0, animated: false)
        for kind in AnnotateTool.elements {
            desk.tool = .draw(kind)
            press(0, (0.12, 0.8))
            let mark = try XCTUnwrap(marks(0).last), p = CGPoint(x: 0.12 - 0.5, y: 0.3 * 2 / 3)
            let at = kind == .arrow ? mark.points[1] : CGPoint(x: (mark.points[0].x + mark.points[1].x) / 2, y: (mark.points[0].y + mark.points[1].y) / 2)
            XCTAssertEqual(at.x, p.x, accuracy: 2e-3, "\(kind)")
            XCTAssertEqual(at.y, p.y, accuracy: 2e-3, "\(kind)")
            XCTAssertLessThan(max(abs(mark.points[1].x - mark.points[0].x), abs(mark.points[1].y - mark.points[0].y)), 0.2, "\(kind)")
        }
        desk.tool = .draw(.ring)
        press(0, (0.9, 0.9), with: .option)
        let whole = try XCTUnwrap(marks(0).last)
        XCTAssertEqual(whole.box.midX, 0, accuracy: 1e-3)
        XCTAssertGreaterThan(whole.box.width, 0.9)
    }

    /// The ink and the line of the bar are the selection's, one undo step each; the next drawing keeps them.
    func testTheBarChangesWhatIsSelected() throws {
        desk.tool = .draw(.cross)
        press(0, (0.2, 0.2), (0.6, 0.7))
        let before = try XCTUnwrap(marks(0).first)
        desk.dip(.white)
        desk.size(true); desk.thickness(0.5); desk.thickness(0.6); desk.size(false)
        desk.hold(2, of: .cross)
        let after = try XCTUnwrap(marks(0).first)
        XCTAssertEqual(marks(0).count, 1)
        XCTAssertEqual(after.id, before.id)
        XCTAssertEqual(after.ink, .white)
        XCTAssertEqual(after.variant, 2)
        XCTAssertGreaterThan(after.weight, before.weight)
        XCTAssertEqual(after.points, before.points)
        // With nothing selected, only what comes next changes.
        desk.selected = []
        desk.dip(.black)
        XCTAssertEqual(marks(0).first?.ink, .white)
    }

    func testTheSelectionMovesCopiesAndGoes() throws {
        desk.tool = .draw(.block)
        press(0, (0.2, 0.2), (0.5, 0.5))
        press(1, (0.3, 0.3), (0.5, 0.5))
        desk.tool = .pointer
        // A box round it, from outside any drawing.
        press(0, (0.05, 0.05), (0.6, 0.6))
        XCTAssertEqual(desk.selected, Set(marks(0).map(\.id)))
        let before = try XCTUnwrap(marks(0).first)
        press(0, (0.35, 0.35), (0.45, 0.35))
        XCTAssertEqual(try XCTUnwrap(marks(0).first).box.midX, before.box.midX + 0.1, accuracy: 2e-3)
        press(0, (0.45, 0.35), (0.65, 0.35), with: .option)
        XCTAssertEqual(marks(0).count, 2)
        canvas.selectAll(nil)
        XCTAssertEqual(desk.selected.count, 3)
        canvas.removeSelected()
        XCTAssertTrue(marks(0).isEmpty && marks(1).isEmpty)
    }

    /// Words are typed where the press was, upright as seen on a photograph lying on its side, and none are kept empty.
    func testWordsAreWrittenUpright() throws {
        desk.tool = .draw(.text)
        press(1, (0.2, 0.3))
        canvas.type("4x5")
        canvas.type("!")
        canvas.endTyping()
        let text = try XCTUnwrap(marks(1).first)
        XCTAssertEqual(text.text, "4x5!")
        XCTAssertEqual(abs(text.turn), .pi / 2, accuracy: 1e-6)
        XCTAssertGreaterThan(text.box.width, text.box.height)
        XCTAssertEqual(desk.selected, [text.id])
        press(1, (0.8, 0.8))
        canvas.type("  ")
        canvas.endTyping()
        XCTAssertEqual(marks(1).count, 1)
    }

    /// A photograph alone is upright and whole, and its drawings are the ones on the strip.
    func testAPhotographAloneIsUprightAndKeepsItsDrawings() throws {
        let upright = try XCTUnwrap(canvas.files.firstIndex { $0.url.lastPathComponent == "b.jpg" }), other = 1 - upright
        XCTAssertTrue(canvas.picture(upright).turned)
        canvas.show(upright)
        XCTAssertEqual(desk.alone, canvas.files[upright].url)
        let seen = canvas.picture(upright)
        XCTAssertFalse(seen.turned)
        XCTAssertGreaterThan(seen.rect.height, seen.rect.width)
        XCTAssertNil(canvas.windowPoint(frame: other, 0.5, 0.5))
        desk.tool = .draw(.frame)
        press(upright, (0.1, 0.8), (0.2, 0.9))
        let mark = try XCTUnwrap(marks(upright).first)
        XCTAssertEqual(mark.box.midX, -0.35 * 2 / 3, accuracy: 0.01)
        XCTAssertEqual(mark.box.midY, 0.35, accuracy: 0.01)
        // Off the photograph, the hand draws nothing.
        press(upright, (-0.6, 0.5), (-0.4, 0.6))
        XCTAssertEqual(marks(upright).count, 1)
        // The next one, then the strips: the first keeps what was drawn on it.
        canvas.step(other - upright)
        XCTAssertEqual(desk.alone, canvas.files[other].url)
        press(other, (0.3, 0.3), (0.5, 0.5))
        XCTAssertEqual(marks(other).count, 1)
        canvas.showSheet()
        XCTAssertNil(desk.alone)
        XCTAssertTrue(canvas.picture(upright).turned)
        XCTAssertEqual(marks(upright), [mark])
    }
}
