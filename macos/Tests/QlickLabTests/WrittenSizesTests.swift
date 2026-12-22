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
            XCTAssertGreaterThan(try XCTUnwrap(after.modified), try XCTUnwrap(before.modified), "a backup sees it changed")
            XCTAssertEqual(try photo.resourceValues(forKeys: [.creationDateKey]).creationDate, Date(timeIntervalSince1970: 1_700_000_000), "taken when it was")
            XCTAssertTrue(WrittenSizes.shared.wrote(path: photo.labStandardized.path, size: after.size, modified: after.modified))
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

            // The next rating fits in the room the first left: the same size, another date.
            sidecars.enqueue(SidecarPatch(variant: "v1", rating: 5, defaultsVersion: 1, app: "test"), for: photo)
            _ = await sidecars.flush()
            XCTAssertEqual(listed(photo).size, after.size)
            XCTAssertGreaterThan(try XCTUnwrap(listed(photo).modified), try XCTUnwrap(after.modified), "written in the same second, still later")
            XCTAssertTrue(listed(photo).keepsSame(as: after))
            XCTAssertTrue(listed(photo).keepsSame(as: before))
            XCTAssertEqual(after.cacheModified, before.modified, "a listing one write behind still finds what's kept")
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
        let written = try XCTUnwrap(listed(photo).modified)
        XCTAssertEqual(store.key(for: listed(photo), look: "look"), key)

        // Same length, another date.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1_700_000_500)], ofItemAtPath: photo.path)
        XCTAssertNotEqual(store.key(for: listed(photo), look: "look"), key)
        // Another length, the lab's date.
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: photo.path)
        XCTAssertEqual(store.key(for: listed(photo), look: "look"), key)
        let handle = try FileHandle(forWritingTo: photo)
        try handle.seekToEnd(); try handle.write(contentsOf: Data([1, 2, 3, 4])); try handle.close()
        try FileManager.default.setAttributes([.modificationDate: written], ofItemAtPath: photo.path)
        XCTAssertNotEqual(store.key(for: listed(photo), look: "look"), key)
        XCTAssertFalse(listed(photo).keepsSame(as: before))
    }

    /// Written twice, a file is still named by its first size and date; they outlive the app, and entries from when a
    /// write kept the date are still read.
    func testTheFirstSizeAndDateStayAndAreKept() throws {
        let file = folder.appendingPathComponent("sizes.json")
        let sizes = WrittenSizes(file: file), first = Date(timeIntervalSince1970: 1_700_000_100.123456)
        func state(_ size: Int, _ after: TimeInterval) -> WrittenSizes.State { .init(size: size, modified: first.addingTimeInterval(after)) }
        func kept(_ sizes: WrittenSizes, _ size: Int, _ after: TimeInterval, path: String = "/a.dng") -> WrittenSizes.State {
            let kept = sizes.kept(path: path, size: size, modified: first.addingTimeInterval(after))
            return .init(size: kept.size!, modified: kept.modified!)
        }
        sizes.note(path: "/a.dng", from: state(100, 0), to: state(200, 60))
        sizes.note(path: "/a.dng", from: state(200, 60), to: state(200, 120))
        XCTAssertEqual(kept(sizes, 200, 120), state(100, 0))
        XCTAssertEqual(kept(sizes, 200, 120.0004), state(100, 0), "to the millisecond")
        XCTAssertEqual(kept(sizes, 200, 60), state(100, 0), "a listing one write behind")
        XCTAssertEqual(kept(sizes, 200, 121), state(200, 121))
        XCTAssertEqual(kept(sizes, 250, 120), state(250, 120))
        XCTAssertEqual(kept(sizes, 200, 120, path: "/b.dng"), state(200, 120))
        sizes.flush()
        XCTAssertEqual(kept(WrittenSizes(file: file), 200, 120), state(100, 0))
        XCTAssertFalse(WrittenSizes(file: file).wrote(path: "/a.dng", size: 200, modified: first.addingTimeInterval(120)), "written by the lab as it was open before")

        // Changed elsewhere, then written by the lab: named from there.
        sizes.note(path: "/a.dng", from: state(200, 500), to: state(200, 560))
        XCTAssertEqual(kept(sizes, 200, 560), state(200, 500))
        XCTAssertEqual(kept(sizes, 200, 120), state(200, 120))

        let old = folder.appendingPathComponent("old.json")
        try Data(#"{"/c.dng": {"size": 300, "modified": \#(first.timeIntervalSince1970), "original": 100, "noted": 1}}"#.utf8).write(to: old)
        XCTAssertEqual(kept(WrittenSizes(file: old), 300, 0, path: "/c.dng"), state(100, 0))
    }
}
