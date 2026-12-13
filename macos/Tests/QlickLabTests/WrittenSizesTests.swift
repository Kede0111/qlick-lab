import CoreGraphics
import Foundation
import XCTest
@testable import QlickLab

/// A small DNG whose first directory has no XMP: the lab's first write puts its packet at the end, so the file
/// grows, as a DNG fresh from a camera that left no room in its XMP.
private func makeDNG(at url: URL) throws {
    var data = Data()
    func u16(_ v: Int) { data.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
    func u32(_ v: Int) { data.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24 & 0xff)]) }
    let image = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    let stripAt = 8 + 2 + 4 * 12 + 4
    data.append(contentsOf: [0x49, 0x49, 0x2A, 0x00]); u32(8)
    u16(4)
    u16(256); u16(4); u32(1); u32(64)
    u16(273); u16(4); u32(1); u32(stripAt)
    u16(279); u16(4); u32(1); u32(image.count)
    u16(0xC612); u16(1); u32(4); data.append(contentsOf: [1, 4, 0, 0])
    u32(0)
    data.append(image)
    try data.write(to: url)
    try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000),
                                           .modificationDate: Date(timeIntervalSince1970: 1_700_000_100.25)], ofItemAtPath: url.path)
}

/// The file as a listing finds it now: a new URL, as a URL keeps what it read of its file.
private func listed(_ url: URL) -> PhotoFile { PhotoFile(url: URL(fileURLWithPath: url.path)) }

private func picture() -> CGImage {
    let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                            bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue)!
    context.setFillColor(red: 0.8, green: 0.2, blue: 0.1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
    return context.makeImage()!
}

final class WrittenSizesTests: XCTestCase {
    private var folder: URL!
    private var journal: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-written-\(UUID().uuidString)", isDirectory: true)
        journal = folder.appendingPathComponent("Journal", isDirectory: true)
        try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true)
        DNGJournal.directory = journal
        DNGJournal.reset()
    }

    override func tearDown() {
        DNGMetadata.forceInPlace = nil
        try? FileManager.default.removeItem(at: folder)
        DNGJournal.reset()
    }

    /// A rating that makes a DNG longer: its developed thumbnail and kept preview (and their links to the last
    /// engine's), the copy of its embedded picture and its brightness matches are found as they were, nothing is
    /// made again. Through a clone and in the file itself.
    func testARatingThatMakesADNGLongerKeepsWhatWasKeptOfIt() async throws {
        for inPlace in [false, true] {
            DNGMetadata.forceInPlace = inPlace
            let photo = folder.appendingPathComponent(inPlace ? "InPlace.DNG" : "Clone.DNG")
            try makeDNG(at: photo)
            let before = listed(photo), variant = listed(photo).duplicate("v2", number: 2)
            let store = EditedThumbnailStore(directory: folder.appendingPathComponent("Thumbnails-\(inPlace)", isDirectory: true))
            store.engineStamp = "engine"
            let key = try XCTUnwrap(store.key(for: before, look: "look")), variantKey = try XCTUnwrap(store.key(for: variant, look: "other"))
            try store.save(picture(), as: key, loose: store.looseKey(for: before, look: "look"), photo: store.photoKey(for: before))
            try store.save(picture(), as: variantKey, loose: store.looseKey(for: variant, look: "other"))
            EmbeddedThumbnails.store(picture(), for: before)
            let embedded = try XCTUnwrap(EmbeddedThumbnails.file(for: before))
            let match = BrightnessMatchCache.key(file: photo, request: EditState(), engine: "engine")

            let sidecars = SidecarStore(storage: { .insideDNG })
            sidecars.enqueue(SidecarPatch(variant: "v1", rating: 3, defaultsVersion: 1, app: "test"), for: photo)
            let failures = await sidecars.flush()
            XCTAssertEqual(failures, [:])

            let after = listed(photo), variantAfter = after.duplicate("v2", number: 2)
            XCTAssertNotEqual(after.size, before.size, "the packet went at the end")
            XCTAssertEqual(after.modified, before.modified, "the date was put back")
            XCTAssertEqual(try sidecars.read(photo: photo)?.summary.rating, 3)
            XCTAssertEqual(store.key(for: after, look: "look"), key)
            XCTAssertTrue(store.contains(key))
            XCTAssertNotNil(store.image(key, maxPixels: 8))
            XCTAssertEqual(store.key(for: variantAfter, look: "other"), variantKey, "a duplicate's too")
            store.engineStamp = "next engine"
            XCTAssertEqual(store.previousKey(for: after, look: "look"), key, "the last engine's stands in after an update")
            XCTAssertEqual(EmbeddedThumbnails.file(for: after), embedded)
            XCTAssertTrue(FileManager.default.fileExists(atPath: embedded.path))
            XCTAssertEqual(BrightnessMatchCache.key(file: photo, request: EditState(), engine: "engine"), match)
            XCTAssertTrue(after.keepsSame(as: before), "the thumbnails in memory are kept")

            // The next rating fits in the room the first left: nothing more to note.
            sidecars.enqueue(SidecarPatch(variant: "v1", rating: 5, defaultsVersion: 1, app: "test"), for: photo)
            _ = await sidecars.flush()
            XCTAssertEqual(listed(photo).size, after.size)
            store.engineStamp = "engine"
            XCTAssertEqual(store.key(for: listed(photo), look: "look"), key)
        }
    }

    /// A file changed by another app is a new photograph to the caches, even after the lab wrote into it.
    func testAFileChangedElsewhereFindsNothing() async throws {
        let photo = folder.appendingPathComponent("Changed.DNG")
        try makeDNG(at: photo)
        let before = listed(photo)
        let store = EditedThumbnailStore(directory: folder.appendingPathComponent("Thumbnails", isDirectory: true))
        store.engineStamp = "engine"
        let key = try XCTUnwrap(store.key(for: before, look: "look"))
        let sidecars = SidecarStore(storage: { .insideDNG })
        sidecars.enqueue(SidecarPatch(variant: "v1", rating: 2, defaultsVersion: 1, app: "test"), for: photo)
        _ = await sidecars.flush()
        XCTAssertEqual(store.key(for: listed(photo), look: "look"), key)

        // Same length, another date.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_500)], ofItemAtPath: photo.path)
        XCTAssertNotEqual(store.key(for: listed(photo), look: "look"), key)
        // Another length, the lab's date.
        try FileManager.default.setAttributes([.modificationDate: before.modified!], ofItemAtPath: photo.path)
        XCTAssertEqual(store.key(for: listed(photo), look: "look"), key)
        let handle = try FileHandle(forWritingTo: photo)
        try handle.seekToEnd(); try handle.write(contentsOf: Data([1, 2, 3, 4])); try handle.close()
        try FileManager.default.setAttributes([.modificationDate: before.modified!], ofItemAtPath: photo.path)
        XCTAssertNotEqual(store.key(for: listed(photo), look: "look"), key)
        XCTAssertFalse(listed(photo).keepsSame(as: before))
    }

    /// Grown twice, a file is still named by its first size; the sizes noted outlive the app.
    func testTheFirstSizeStaysAndIsKept() {
        let file = folder.appendingPathComponent("sizes.json")
        let sizes = WrittenSizes(file: file), date = Date(timeIntervalSince1970: 1_700_000_100.123456)
        sizes.grow(path: "/a.dng", from: 100, to: 200, modified: date)
        sizes.grow(path: "/a.dng", from: 200, to: 300, modified: date)
        XCTAssertEqual(sizes.cacheSize(path: "/a.dng", size: 300, modified: date), 100)
        XCTAssertEqual(sizes.cacheSize(path: "/a.dng", size: 300, modified: date.addingTimeInterval(0.0004)), 100, "to the millisecond")
        XCTAssertEqual(sizes.cacheSize(path: "/a.dng", size: 300, modified: date.addingTimeInterval(1)), 300)
        XCTAssertEqual(sizes.cacheSize(path: "/a.dng", size: 250, modified: date), 250)
        XCTAssertEqual(sizes.cacheSize(path: "/b.dng", size: 300, modified: date), 300)
        XCTAssertEqual(WrittenSizes(file: file).cacheSize(path: "/a.dng", size: 300, modified: date), 100)
        // Back to its first size: nothing left to note.
        sizes.grow(path: "/a.dng", from: 300, to: 100, modified: date)
        XCTAssertEqual(WrittenSizes(file: file).cacheSize(path: "/a.dng", size: 100, modified: date), 100)
    }
}
