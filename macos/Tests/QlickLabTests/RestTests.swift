import CoreGraphics
import ImageIO
import IOSurface
import UniformTypeIdentifiers
import XCTest
@testable import QlickLab

/// A photograph opened on its kept develop is developed again only once it's rested on, or needed.
@MainActor final class RestTests: XCTestCase {
    private var models: [EditorModel] = [], folders: [URL] = [], watches: [Task<Void, Never>] = []
    private var savedMatch: Any?

    override func setUp() async throws { savedMatch = UserDefaults.standard.object(forKey: "autoPlaceNewImages") }
    override func tearDown() async throws {
        watches.forEach { $0.cancel() }; models.forEach { $0.shutdown() }
        folders.forEach { try? FileManager.default.removeItem(at: $0) }
        watches = []; models = []; folders = []
        UserDefaults.standard.set(savedMatch, forKey: "autoPlaceNewImages")
    }

    /// Three photographs, `a` open and developed; `b` has a kept develop, `c` has none.
    private func opened() async throws -> (model: EditorModel, a: URL, b: URL, c: URL) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-rest-\(UUID().uuidString)").resolvingSymlinksInPath()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        folders.append(dir)
        let urls = ["a", "b", "c"].map { dir.appendingPathComponent($0 + ".png") }
        for url in urls { try Self.photograph(url) }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let model = EditorModel(sidecars: SidecarStore())
        models.append(model)
        model.autoPlaceNewImages = false
        model.restDelay = .seconds(30)
        model.editedThumbnails = EditedThumbnailStore(directory: dir.appendingPathComponent("thumbnails"))
        model.renderArchive = EditedThumbnailStore(directory: dir.appendingPathComponent("renders"), limit: 1 << 30)
        await model.start(paths: EnginePaths(helper: root.appendingPathComponent("target/release/spektrafilm-native"),
                                             exporter: root.appendingPathComponent("target/release/spektrafilm-f64"),
                                             data: root.appendingPathComponent("data")), restoration: Task { nil })
        model.open(urls[0])
        watches.append(Task { await model.library.watch(dir) })
        try await until { model.library.summariesLoaded && model.library.files.count == 3 && model.previewCurrent && model.thumbnailStamp != nil }
        try keep(urls[1], in: model)
        return (model, urls[0], urls[1], urls[2])
    }

    private func keep(_ item: URL, in model: EditorModel) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
        try model.renderArchive.save(try XCTUnwrap(context.makeImage()), as: try XCTUnwrap(model.renderKey(of: item)), photoSize: CGSize(width: 600, height: 400))
    }

    private static func photograph(_ url: URL) throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 600, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                              bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.6, green: 0.4, blue: 0.3, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 400, height: 400))
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
    }

    private func until(_ done: () -> Bool) async throws {
        let end = Date().addingTimeInterval(30)
        while !done(), Date() < end { try await Task.sleep(for: .milliseconds(2)) }
        XCTAssertTrue(done(), "Timed out")
    }

    func testNothingIsDevelopedWhileWalkingPast() async throws {
        let (model, _, b, c) = try await opened()
        let before = model.renderLog.count
        model.open(b)
        try await until { model.showsKeptRender }
        XCTAssertTrue(model.resting)
        try await until { model.histogram != nil }
        // Longer than the mark waits: nothing is said, nothing is developed.
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertFalse(model.showsActivity)
        XCTAssertNil(model.image)
        XCTAssertEqual(model.renderLog.count, before)
        // Left before it was developed: only the next one is.
        model.open(c)
        try await until { model.previewCurrent }
        XCTAssertEqual(model.renderLog.count, before + 1)
    }

    func testARestedPhotographIsDeveloped() async throws {
        let (model, _, b, _) = try await opened()
        model.restDelay = .milliseconds(150)
        let before = model.renderLog.count
        model.open(b)
        XCTAssertTrue(model.resting)
        try await until { model.previewCurrent }
        XCTAssertFalse(model.resting)
        XCTAssertNotNil(model.image)
        XCTAssertEqual(model.renderLog.count, before + 1)
    }

    func testAnEditDevelopsAtOnce() async throws {
        let (model, _, b, _) = try await opened()
        model.open(b)
        try await until { model.showsKeptRender }
        model.set("prep.lift", .number(20))
        XCTAssertFalse(model.resting)
        try await until { model.previewCurrent && model.image != nil }
        await model.flushSidecars()
    }

    func testASliderTakenHoldOfDevelopsAtOnce() async throws {
        let (model, _, b, _) = try await opened()
        model.open(b)
        model.beginInteraction()
        XCTAssertFalse(model.resting)
        model.endInteraction()
    }

    func testTheCropAskedForMeanwhileOpensOnceDeveloped() async throws {
        let (model, a, b, _) = try await opened()
        model.open(b)
        try await until { model.showsKeptRender }
        XCTAssertTrue(model.awaitsDevelop)
        model.beginCrop()
        XCTAssertFalse(model.cropping)
        try await until { model.cropping }
        XCTAssertNotNil(model.image)
        model.endCrop(apply: false)
        // Forgotten by another photograph.
        model.open(a)
        XCTAssertNil(model.afterDevelop)
    }

    func testWithoutAKeptDevelopItsDevelopedAtOnce() async throws {
        let (model, _, _, c) = try await opened()
        XCTAssertFalse(model.renderArchive.contains(try XCTUnwrap(model.renderKey(of: c))))
        model.open(c)
        XCTAssertFalse(model.resting)
        try await until { model.previewCurrent }
    }

    /// One kept by the engine before only stands in.
    func testAnotherEnginesKeptDevelopIsDevelopedAtOnce() async throws {
        let (model, _, b, _) = try await opened()
        let key = try XCTUnwrap(model.renderKey(of: b)), image = try XCTUnwrap(model.renderArchive.render(key)).image
        try FileManager.default.removeItem(at: model.renderArchive.url(for: key))
        model.renderAhead.removeAll()
        model.renderAhead.prefetch([(key, { RenderAhead.Entry(image: image, photoSize: CGSize(width: 600, height: 400), current: false) })])
        model.renderAhead.settle()
        model.open(b)
        XCTAssertTrue(model.showsKeptRender)
        XCTAssertFalse(model.resting)
        try await until { model.previewCurrent }
    }

    func testTheKeptDevelopsHistogramIsTheSurfaces() throws {
        let side = 64
        var pixels = Data(count: side * side * 4)
        for i in 0..<side * side { pixels[i * 4] = UInt8(i % 256); pixels[i * 4 + 1] = UInt8(i / 16 % 256); pixels[i * 4 + 2] = 90; pixels[i * 4 + 3] = 255 }
        let surface = try EditorModel.previewSurface(pixels, width: side, height: side)
        let image = try XCTUnwrap(ThumbnailComposer.image(of: surface, maxPixels: side))
        let crop = CropSettings()
        for turn in 0..<4 { XCTAssertEqual(ImageScopes.of(image, crop: crop, rotation: turn), ImageScopes.of(surface, crop: crop, rotation: turn)) }
    }
}

final class PreviewRoomTests: XCTestCase {
    private let gigabyte = 1 << 30

    func testThePreviewsShareOfTheLimit() {
        XCTAssertEqual(PreviewStorage.rendersLimit(of: 2 * gigabyte), gigabyte, "Never more than half")
        XCTAssertEqual(PreviewStorage.rendersLimit(of: 5 * gigabyte), 2 * gigabyte)
        XCTAssertEqual(PreviewStorage.rendersLimit(of: 10 * gigabyte), 10 * gigabyte / 4)
        XCTAssertEqual(PreviewStorage.rendersLimit(of: 100 * gigabyte), 25 * gigabyte)
    }

    /// The proxies already there aren't emptied for previews still to be built.
    func testProxiesGiveWayOnlyToPreviewsThatAreThere() {
        XCTAssertEqual(PreviewStorage.proxiesKept(of: 10 * gigabyte, renders: gigabyte / 2), 10 * gigabyte - gigabyte / 2)
        XCTAssertEqual(PreviewStorage.proxiesKept(of: 10 * gigabyte, renders: 9 * gigabyte), 10 * gigabyte - 10 * gigabyte / 4)
    }

    /// A folder larger than the room has its nearest photographs' previews built, no more than pruning leaves.
    func testALargeFolderIsBuiltAroundTheOpenPhotograph() {
        let room = PreviewBuilder.room(limit: 10 * gigabyte / 4)
        XCTAssertEqual(room, 960)
        XCTAssertLessThanOrEqual(room * PreviewBuilder.typicalSize, 10 * gigabyte / 4 * 3 / 4)
        let items = (0..<100).map { URL(fileURLWithPath: "/tmp/p\($0).dng") }
        let near = PreviewBuilder.near(items, open: 50, direction: 1, room: 9)
        XCTAssertEqual(near.count, 9)
        XCTAssertEqual(Set(near), Set((48...56).map { items[$0] }))
        XCTAssertEqual(PreviewBuilder.near(Array(items.prefix(5)), open: 0, direction: nil, room: 9).count, 5)
    }
}
