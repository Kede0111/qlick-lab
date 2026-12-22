import XCTest
@testable import QlickLab

/// Opening a folder from what the lab already knows (the catalogue's index): on a network share each sidecar read is
/// a round trip, so a folder whose sidecars haven't changed opens without reading them.
@MainActor final class FolderOpeningTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-opening-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func library(store: SidecarStore = SidecarStore()) throws -> PhotoLibrary {
        let suite = TestDefaults.name("qlick-opening-tests")
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        addTeardownBlock { TestDefaults.remove(suite) }
        return PhotoLibrary(store: store, defaults: defaults)
    }

    private func waitUntil(_ message: String = "", seconds: TimeInterval = 20, _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while !predicate() && Date() < deadline { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(predicate(), message)
    }

    private func sidecar(rating: Int, flag: String? = nil, film: String? = nil) -> String {
        let flag = flag.map { #", "flag": "\#($0)""# } ?? ""
        let edits = film.map { #", "edits": {"film": "\#($0)", "paper": "x"}"# } ?? ""
        return #"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "v1", "rating": \#(rating)\#(flag)\#(edits)}]}"#
    }

    /// Opens `dir` in `library` until its summaries are in; the sidecar files opened meanwhile.
    private func open(_ dir: URL, in library: PhotoLibrary, seconds: TimeInterval = 20) async throws -> Int {
        let before = SidecarStore.opened.withLock { $0 }
        let watching = Task { await library.watch(dir) }
        try await waitUntil(seconds: seconds) { library.summariesLoaded && !library.loading }
        watching.cancel()
        await watching.value
        return SidecarStore.opened.withLock { $0 } - before
    }

    /// The catalogue's index of `dir`, read now, as the lab holds it; the library opens from it.
    private func index(of dir: URL, store: SidecarStore, for library: PhotoLibrary) throws -> CatalogIndex {
        let built = try XCTUnwrap(CatalogIndex.build(folders: [dir], old: [:], store: store))
        let index = CatalogIndex()
        for path in built.order { index.insert(try XCTUnwrap(built.photos[path])) }
        library.knownSidecar = { photo, sidecar in index.reads(for: photo, sidecar: sidecar) }
        return index
    }

    func testAFolderOpensFromTheIndexWithoutReadingItsSidecars() async throws {
        let dir = try folder()
        let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg"), c = dir.appendingPathComponent("c.jpg")
        for photo in [a, b, c] { try Data("x".utf8).write(to: photo) }
        try Data(sidecar(rating: 4, flag: "pick").utf8).write(to: PhotoSidecar.url(for: a))
        try Data(#"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "v1", "rating": 1}, {"id": "v2", "rating": 3, "edits": {"film": "kodak_gold_200", "paper": "x"}}]}"#.utf8)
            .write(to: PhotoSidecar.url(for: b))
        let store = SidecarStore()
        let library = try library(store: store)
        let index = try index(of: dir, store: store, for: library)
        // What only the index says shows: the sidecar wasn't read again.
        var known = try XCTUnwrap(index.photos[a.labStandardized.path])
        known.variants?[0].title = "from the index"
        index.insert(known)

        let opened = try await open(dir, in: library)
        XCTAssertEqual(opened, 0, "nothing read: every sidecar is as the index read it, c has none")
        XCTAssertEqual(library.summary(for: a).words.title, "from the index")
        XCTAssertEqual(library.summary(for: a).flag, .pick)
        XCTAssertEqual(library.items.map(\.name), ["a.jpg", "b.jpg", "b.jpg (2)", "c.jpg"], "a duplicate comes from the index too")
        XCTAssertEqual(library.summary(for: b.variant("v2")), LibrarySummary(rating: 3, edited: true))
        XCTAssertNotNil(library.looks[b.variant("v2")], "its look, so its thumbnail shows its edits")
        XCTAssertEqual(library.looks[b.variant("v2")], try store.read(photo: b)?.items(of: b).last?.look)
        XCTAssertEqual(library.summary(for: c), LibrarySummary())
    }

    func testASidecarChangedSinceTheIndexIsReadAgain() async throws {
        let dir = try folder()
        let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg")
        for photo in [a, b] { try Data("x".utf8).write(to: photo) }
        for photo in [a, b] { try Data(sidecar(rating: 2).utf8).write(to: PhotoSidecar.url(for: photo)) }
        let store = SidecarStore()
        let library = try library(store: store)
        _ = try index(of: dir, store: store, for: library)
        // Another Mac rates b after the index read it.
        try Data(sidecar(rating: 5, flag: "reject").utf8).write(to: PhotoSidecar.url(for: b))
        let opened = try await open(dir, in: library)
        XCTAssertEqual(opened, 1, "only the changed sidecar is read")
        XCTAssertEqual(library.summary(for: a).rating, 2)
        XCTAssertEqual(library.summary(for: b), LibrarySummary(rating: 5, flag: .reject))
    }

    func testChangesWaitingToBeWrittenWinOverTheIndex() async throws {
        let dir = try folder()
        let a = dir.appendingPathComponent("a.jpg"), b = dir.appendingPathComponent("b.jpg")
        for photo in [a, b] { try Data("x".utf8).write(to: photo) }
        try Data(sidecar(rating: 2).utf8).write(to: PhotoSidecar.url(for: a))
        let store = SidecarStore()
        let library = try library(store: store)
        _ = try index(of: dir, store: store, for: library)
        // Given in the lab, not written yet: a has a sidecar the index knows, b none.
        store.enqueue(SidecarPatch(variant: "v1", primary: true, rating: 5, defaultsVersion: 1, app: "test"), for: a)
        store.enqueue(SidecarPatch(variant: "n1", primary: true, flag: .some(.pick), defaultsVersion: 1, app: "test"), for: b)
        _ = try await open(dir, in: library)
        XCTAssertEqual(library.summary(for: a).rating, 5)
        XCTAssertEqual(library.summary(for: b).flag, .pick)
    }

    func testAPhotographWithoutASidecarIsNeverRead() async throws {
        let dir = try folder()
        for name in ["a.jpg", "b.tif", "c.png"] { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
        let library = try library()
        let opened = try await open(dir, in: library)
        XCTAssertEqual(opened, 0, "the listing shows they have none, even without the index")
        XCTAssertEqual(library.files.count, 3)
        XCTAssertTrue(library.summaries.values.allSatisfy { $0 == LibrarySummary() })
    }

    func testAnUnreadableSidecarIsReadByTheStripWhichSaysWhy() async throws {
        let dir = try folder()
        let a = dir.appendingPathComponent("a.jpg")
        try Data("x".utf8).write(to: a)
        try Data(#"{"qlick": 9}"#.utf8).write(to: PhotoSidecar.url(for: a))
        let store = SidecarStore()
        let library = try library(store: store)
        let index = try index(of: dir, store: store, for: library)
        XCTAssertNil(index.photos[a.labStandardized.path]?.variants, "not known to the index")
        _ = try await open(dir, in: library)
        XCTAssertNotNil(library.summary(for: a).problem)
    }

    // MARK: Shapes and counts

    func testShapesComeFromTheIndexWhileTheFileIsUnchanged() throws {
        let dir = try folder()
        let a = dir.appendingPathComponent("a.jpg")
        try Data("x".utf8).write(to: a)
        let file = PhotoFile(url: a)
        var photo = IndexedPhoto(path: a.labStandardized.path)
        photo.size = file.size; photo.modified = file.modified; photo.width = 4000; photo.height = 6000
        let index = CatalogIndex()
        index.insert(photo)
        let aspects = PhotoAspects()
        aspects.known = { index.ratio(of: $0) }
        aspects.read([file], around: nil)
        XCTAssertEqual(aspects.ratios[a] ?? 0, 4000.0 / 6000.0, accuracy: 0.001, "a portrait, without reading its header")
        try Data("xx".utf8).write(to: a)
        XCTAssertNil(index.ratio(of: PhotoFile(url: URL(fileURLWithPath: a.path))), "the file changed: its header is read again")
    }

    func testFolderCountsFromTheIndexMatchTheDisk() throws {
        let dir = try folder()
        let sub = dir.appendingPathComponent("2026-09-19", isDirectory: true)
        try FileManager.default.createDirectory(at: sub, withIntermediateDirectories: true)
        let photos = [dir.appendingPathComponent("a.jpg"), dir.appendingPathComponent("b.jpg"), sub.appendingPathComponent("c.jpg"), sub.appendingPathComponent("d.jpg")]
        for photo in photos { try Data("x".utf8).write(to: photo) }
        try Data(sidecar(rating: 3, flag: "pick", film: "kodak_portra_400").utf8).write(to: PhotoSidecar.url(for: photos[0]))
        try Data(sidecar(rating: 1, flag: "reject").utf8).write(to: PhotoSidecar.url(for: photos[2]))
        try Data(#"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "v1", "keywords": ["usa", "road"], "edits": {"film": "kodak_gold_200", "paper": "x"}}, {"id": "v2", "edits": {"film": "kodak_portra_400", "paper": "x"}}]}"#.utf8)
            .write(to: PhotoSidecar.url(for: photos[3]))
        let store = SidecarStore()
        let built = try XCTUnwrap(CatalogIndex.build(folders: [dir, sub], old: [:], store: store))
        let folder = dir.labStandardized.path
        let fromIndex = CatalogIndex.stats(of: [folder, folder + "/elsewhere"], photos: built.photos, order: built.order, listed: built.listed)
        let fromDisk = ProjectStore.stats(of: dir, store: store)
        XCTAssertEqual(fromIndex[folder], fromDisk)
        XCTAssertEqual(fromDisk.names, ["a.jpg", "b.jpg", "2026-09-19/c.jpg", "2026-09-19/d.jpg"])
        XCTAssertEqual(fromDisk.films, ["kodak_portra_400": 2, "kodak_gold_200": 1])
        XCTAssertNil(fromIndex[folder + "/elsewhere"], "a folder the index hasn't listed is counted from the disk")
    }

    func testReadingOneFolderAgainKeepsTheOthers() throws {
        let one = try folder(), two = try folder()
        for name in ["a.jpg", "b.jpg"] { try Data("x".utf8).write(to: one.appendingPathComponent(name)) }
        try Data("x".utf8).write(to: two.appendingPathComponent("c.jpg"))
        let all = try XCTUnwrap(CatalogIndex.build(folders: [one, two], old: [:], store: nil))
        try FileManager.default.removeItem(at: one.appendingPathComponent("a.jpg"))
        try Data("x".utf8).write(to: one.appendingPathComponent("e.jpg"))
        let again = try XCTUnwrap(CatalogIndex.build(folders: [one], old: all.photos, store: nil))
        let merged = CatalogIndex.merge(again, into: all, folders: [one.labStandardized.path])
        XCTAssertEqual(merged.order.map { ($0 as NSString).lastPathComponent }, ["b.jpg", "e.jpg", "c.jpg"])
        XCTAssertEqual(Set(merged.photos.keys), Set(merged.order))
        XCTAssertEqual(merged.listed, all.listed)
    }

    /// 300 photographs, a third with sidecars, opened twice: how many sidecar files are opened, and how long it takes.
    func testOpeningAFolderOfThreeHundredTwice() async throws {
        let dir = try folder()
        for index in 0..<300 {
            let photo = dir.appendingPathComponent(String(format: "L%04d.jpg", index))
            try Data("x".utf8).write(to: photo)
            if index % 3 == 0 { try Data(sidecar(rating: index % 5 + 1).utf8).write(to: PhotoSidecar.url(for: photo)) }
        }
        var opened: [Int] = [], times: [Double] = []
        for _ in 0..<2 {
            let library = try library()
            let start = Date()
            opened.append(try await open(dir, in: library))
            times.append(Date().timeIntervalSince(start))
            XCTAssertEqual(library.summary(for: dir.appendingPathComponent("L0003.jpg")).rating, 4)
        }
        print("Opening 300 photographs twice, no index: \(opened) sidecar files opened, \(times.map { String(format: "%.0f ms", $0 * 1000) })")
        XCTAssertEqual(opened, [100, 100], "only the sidecars there are")

        // With the catalogue's index read once (in the background, as the lab does): nothing read at all.
        opened = []; times = []
        let store = SidecarStore()
        let built = try XCTUnwrap(CatalogIndex.build(folders: [dir], old: [:], store: store))
        let index = CatalogIndex()
        for path in built.order { index.insert(try XCTUnwrap(built.photos[path])) }
        for _ in 0..<2 {
            let library = try library(store: store)
            library.knownSidecar = { index.reads(for: $0, sidecar: $1) }
            let start = Date()
            opened.append(try await open(dir, in: library))
            times.append(Date().timeIntervalSince(start))
            XCTAssertEqual(library.summary(for: dir.appendingPathComponent("L0003.jpg")).rating, 4)
        }
        print("Opening 300 photographs twice, with the index: \(opened) sidecar files opened, \(times.map { String(format: "%.0f ms", $0 * 1000) })")
        XCTAssertEqual(opened, [0, 0])
    }

    /// A real folder (a network share's, say), named by `QLICK_MEASURE_FOLDER`, opened twice. Only reads: the store
    /// writes nothing.
    func testOpeningARealFolder() async throws {
        guard let path = ProcessInfo.processInfo.environment["QLICK_MEASURE_FOLDER"] else { throw XCTSkip("QLICK_MEASURE_FOLDER not set") }
        let dir = URL(fileURLWithPath: path, isDirectory: true)
        let store = SidecarStore(writes: false)
        // `QLICK_MEASURE_INDEX`: the catalogue's index read first (in the lab, once, in the background), as a cache
        // file would bring it back at launch.
        var index: CatalogIndex?
        if ProcessInfo.processInfo.environment["QLICK_MEASURE_INDEX"] != nil {
            let start = Date()
            let built = try XCTUnwrap(CatalogIndex.build(folders: [dir], old: [:], store: store))
            let made = CatalogIndex()
            for path in built.order { made.insert(try XCTUnwrap(built.photos[path])) }
            index = made
            print("Index read: \(built.order.count) photographs, \(String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000))")
        }
        for round in 1...2 {
            let library = try library(store: store)
            if let index { library.knownSidecar = { index.reads(for: $0, sidecar: $1) } }
            let start = Date()
            let opened = try await open(dir, in: library, seconds: 300)
            print("Round \(round): \(library.files.count) photographs, \(opened) sidecar files opened, \(String(format: "%.0f ms", Date().timeIntervalSince(start) * 1000))")
        }
    }

    /// A catalogue's cache too long to read in a moment is taken in when it's read: the window doesn't wait for it, and
    /// what was asked meanwhile follows.
    func testALongCacheIsTakenInOnceRead() async throws {
        let dir = try folder(), catalog = try folder()
        let cache = CatalogIndex.cacheFile(forCatalog: catalog)
        defer { try? FileManager.default.removeItem(at: cache) }
        for name in ["a.jpg", "b.jpg"] { try Data("x".utf8).write(to: dir.appendingPathComponent(name)) }
        let first = CatalogIndex()
        first.inputs = { CatalogIndex.Inputs(folders: [dir], store: nil, imported: [:]) }
        first.open(catalog: catalog)
        XCTAssertFalse(first.ready, "no cache yet")
        first.refreshNow()
        try await waitUntil { FileManager.default.fileExists(atPath: cache.path) }

        let atOnce = CatalogIndex()
        atOnce.open(catalog: catalog, patience: 10)
        XCTAssertEqual(atOnce.order.count, 2, "read in time: there at once")

        let later = CatalogIndex()
        var told = 0
        later.changed = { told += 1 }
        later.open(catalog: catalog, patience: 0)
        let generation = later.generation
        if !later.ready {
            try await waitUntil { later.ready }
            XCTAssertGreaterThan(later.generation, generation)
            XCTAssertEqual(told, 1)
        }
        XCTAssertEqual(later.order, atOnce.order)
        // Another catalogue opened before the cache is read: it's never taken in.
        later.open(catalog: catalog, patience: 0)
        later.open(catalog: catalog, cache: false)
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(later.order.isEmpty)
    }
}
