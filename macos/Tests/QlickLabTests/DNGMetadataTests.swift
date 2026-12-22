import Foundation
import XCTest
@testable import QlickLab

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-dng-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

/// A small little-endian DNG: a first directory with DNGVersion, one strip
/// of "image" bytes and, when given, an XMP packet.
private func makeDNG(at url: URL, xmp: Data? = nil) throws -> (strip: Range<Int>, bytes: Data) {
    var data = Data()
    func u16(_ v: Int) { data.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff)]) }
    func u32(_ v: Int) { data.append(contentsOf: [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24 & 0xff)]) }
    let image = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
    let entries = xmp == nil ? 4 : 5
    let ifdSize = 2 + entries * 12 + 4
    let stripAt = 8 + ifdSize
    let xmpAt = stripAt + image.count
    data.append(contentsOf: [0x49, 0x49, 0x2A, 0x00]); u32(8)
    u16(entries)
    u16(256); u16(4); u32(1); u32(64)                  // ImageWidth
    u16(273); u16(4); u32(1); u32(stripAt)             // StripOffsets
    u16(279); u16(4); u32(1); u32(image.count)         // StripByteCounts
    if let xmp { u16(700); u16(1); u32(xmp.count); u32(xmpAt) }
    u16(0xC612); u16(1); u32(4); data.append(contentsOf: [1, 4, 0, 0])  // DNGVersion
    u32(0)
    data.append(image)
    if let xmp { data.append(xmp) }
    try data.write(to: url)
    return (stripAt..<stripAt + image.count, data)
}

/// Another app's packet: its own properties, a rating and padding to grow into.
private func foreignPacket(rating: String? = nil, padding: Int = 4096) -> Data {
    let rated = rating.map { " xmp:Rating=\"\($0)\"" } ?? ""
    let body = """
    <?xpacket begin="\u{FEFF}" id="W5M0MpCehiHzreSzNTczkc9d"?>
    <x:xmpmeta xmlns:x="adobe:ns:meta/" x:xmptk="Test">
     <rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">
      <rdf:Description rdf:about="Camera"
        xmlns:xmp="http://ns.adobe.com/xap/1.0/"
        xmlns:crs="http://ns.adobe.com/camera-raw-settings/1.0/"
        xmlns:dc="http://purl.org/dc/elements/1.1/"\(rated)
        crs:Temperature="5880" crs:Exposure2012="-0.05">
       <dc:subject><rdf:Bag><rdf:li>street</rdf:li><rdf:li>night &amp; rain</rdf:li></rdf:Bag></dc:subject>
      </rdf:Description>
     </rdf:RDF>
    </x:xmpmeta>

    """
    return DNGMetadata.padded(Data(body.utf8), to: body.utf8.count + padding + 20)!
}

private func dates(_ url: URL) throws -> (Date, Date) {
    // A new URL: one keeps what it read of its file.
    let values = try URL(fileURLWithPath: url.path).resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
    return (values.creationDate!, values.contentModificationDate!)
}

private func setDates(_ url: URL) throws {
    try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSince1970: 1_700_000_000),
                                           .modificationDate: Date(timeIntervalSince1970: 1_700_000_100)], ofItemAtPath: url.path)
}

private let sidecar = """
{"qlick":1,"defaultsVersion":1,"app":"test","variants":[{"id":"v1","rating":4,"flag":"pick",
 "edits":{"film":"kodak_portra_400","paper":"kodak_portra_endura","params":{"prep":{"exposure_ev":1.33},
 "io":{"raw_white_balance":{"mode":"custom","temperature":4800,"tint":3}}}}},{"id":"v2","rating":1}]}
"""

final class DNGMetadataTests: XCTestCase {
    func testFirstWriteAddsAnXMPEntryAndKeepsTheImage() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("A.DNG")
        let (strip, before) = try makeDNG(at: photo)
        try setDates(photo)
        let raw = try json(sidecar)

        XCTAssertTrue(try DNGMetadata.write(raw, to: photo))
        let after = try Data(contentsOf: photo)
        XCTAssertEqual(after[strip], before[strip], "the image data is the same")
        XCTAssertEqual(after.prefix(4), before.prefix(4))
        XCTAssertEqual(after[8..<before.count], before[8...], "nothing before the end moved but the header's pointer")
        XCTAssertEqual(try DNGMetadata.sidecar(of: photo), raw)
        XCTAssertEqual(try dates(photo).0, Date(timeIntervalSince1970: 1_700_000_000), "created when it was")
        XCTAssertEqual(try dates(photo).1.timeIntervalSinceNow, 0, accuracy: 30, "changed now, so a backup copies it")
        XCTAssertFalse(FileManager.default.fileExists(atPath: DNGMetadata.temporaryURL(for: photo).path))

        // The second write fits in the room the first left: same size, same image.
        var changed = raw
        changed["variants"] = .array([try json(#"{"id":"v1","rating":2,"flag":"reject"}"#)])
        XCTAssertTrue(try DNGMetadata.write(changed, to: photo))
        let again = try Data(contentsOf: photo)
        XCTAssertEqual(again.count, after.count)
        XCTAssertEqual(again[strip], before[strip])
        XCTAssertEqual(try DNGMetadata.sidecar(of: photo), changed)
        XCTAssertFalse(try DNGMetadata.write(changed, to: photo), "nothing to change, the file isn't touched")
    }

    func testAnotherAppsXMPIsKeptAndItsRatingRead() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("B.dng")
        let (strip, before) = try makeDNG(at: photo, xmp: foreignPacket(rating: "3"))

        // Rated elsewhere, never by the lab: the rating shows.
        let read = try XCTUnwrap(try DNGMetadata.sidecar(of: photo))
        XCTAssertEqual(read["variants"].array.first?["rating"], .number(3))
        XCTAssertEqual(try PhotoSidecar(raw: read).summary.rating, 3)

        let raw = try json(sidecar)
        XCTAssertTrue(try DNGMetadata.write(raw, to: photo))
        let after = try Data(contentsOf: photo)
        XCTAssertEqual(after.count, before.count, "the packet is rewritten in its own room")
        XCTAssertEqual(after[strip], before[strip])
        let text = String(decoding: after, as: UTF8.self)
        for kept in ["crs:Temperature=\"5880\"", "crs:Exposure2012=\"-0.05\"", "night &amp; rain", "<qlick:Film>kodak_portra_400</qlick:Film>",
                     "<qlick:Temperature>4800</qlick:Temperature>", "<qlick:Exposure>1.33</qlick:Exposure>", "<xmp:Rating>4</xmp:Rating>",
                     "<xmpDM:pick>1</xmpDM:pick>"] {
            XCTAssertTrue(text.contains(kept), kept)
        }
        XCTAssertFalse(text.contains("xmp:Rating=\"3\""), "one rating, the lab's")
        XCTAssertEqual(try DNGMetadata.sidecar(of: photo), raw)
    }

    /// A share's file numbers use all 64 bits: a file's signature takes them as they are.
    func testAShareFileNumberWithItsHighBitSetIsRead() {
        var info = stat()
        info.st_ino = UInt64.max
        info.st_size = 72_236_164
        let signature = DNGMetadata.signature(info)
        XCTAssertEqual(signature[1], -1)
        info.st_ino = UInt64.max - 1
        XCTAssertNotEqual(DNGMetadata.signature(info), signature)
    }

    func testRatingsChangedElsewhereWinOverTheStoredOnes() throws {
        let raw = try json(sidecar)
        var managed = DNGMetadata.Managed(sidecar: raw, rating: 4, pick: 1)
        XCTAssertEqual(try DNGMetadata.sidecar(from: managed), raw)
        managed.rating = -1; managed.pick = 0
        let rejected = try XCTUnwrap(try DNGMetadata.sidecar(from: managed))
        XCTAssertEqual(rejected["variants"].array.first?["flag"], .string("reject"))
        XCTAssertEqual(rejected["variants"].array.first?["rating"], .number(4), "the stars stay under a reject")
        XCTAssertEqual(rejected["variants"].array.count, 2)
        managed.rating = 5; managed.pick = 0
        let rated = try XCTUnwrap(try DNGMetadata.sidecar(from: managed))
        XCTAssertEqual(rated["variants"].array.first?["rating"], .number(5))
        XCTAssertEqual(rated["variants"].array.first?["flag"], .null)
        XCTAssertNil(try DNGMetadata.sidecar(from: DNGMetadata.Managed(rating: 0, pick: 0)))
    }

    func testRemovingEverythingLeavesTheRatingAtZero() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("C.DNG")
        _ = try makeDNG(at: photo, xmp: foreignPacket(rating: "2"))
        XCTAssertTrue(try DNGMetadata.write(nil, to: photo))
        XCTAssertNil(try DNGMetadata.sidecar(of: photo))
        let text = String(decoding: try Data(contentsOf: photo), as: UTF8.self)
        XCTAssertFalse(text.contains("qlick:Sidecar"))
        XCTAssertTrue(text.contains("crs:Temperature=\"5880\""))
    }

    func testOnlyDNGsAreWritten() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let raw = dir.appendingPathComponent("D.CR3")
        try Data(repeating: 1, count: 64).write(to: raw)
        XCTAssertThrowsError(try DNGMetadata.write(try json(sidecar), to: raw))
        let tiff = dir.appendingPathComponent("E.dng")
        try Data([0x49, 0x49, 0x2A, 0x00, 8, 0, 0, 0, 1, 0, 0, 1, 4, 0, 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0]).write(to: tiff)
        XCTAssertThrowsError(try DNGMetadata.write(try json(sidecar), to: tiff), "a TIFF without DNGVersion isn't written")
        XCTAssertEqual(try Data(contentsOf: raw), Data(repeating: 1, count: 64))
    }

    func testTheStoreWritesIntoTheDNGAndMovesAnyQlickFileIntoIt() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("F.DNG")
        let (strip, before) = try makeDNG(at: photo, xmp: foreignPacket())
        try Data(sidecar.utf8).write(to: PhotoSidecar.url(for: photo))
        let store = SidecarStore(storage: { .insideDNG })

        XCTAssertEqual(try store.read(photo: photo)?.summary.rating, 4, "the .qlick file is read while it's there")
        store.enqueue(SidecarPatch(variant: "v1", rating: 5, defaultsVersion: 1, app: "test"), for: photo)
        let failures = await store.flush()
        XCTAssertEqual(failures, [:])
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path), "moved into the DNG")
        XCTAssertEqual(try store.read(photo: photo)?.summary.rating, 5)
        XCTAssertEqual(try store.read(photo: photo)?.variants.count, 2)
        XCTAssertEqual(try Data(contentsOf: photo)[strip], before[strip])

        // Unrated and unmarked, with no edits: nothing of the lab's stays.
        store.enqueue(SidecarPatch(variant: "v1", replacement: .some(nil), defaultsVersion: 1, app: "test"), for: photo)
        _ = await store.flush()
        XCTAssertNil(try store.read(photo: photo))
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path))
    }

    func testWithQlickFilesADNGIsLeftAlone() async throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("G.DNG")
        _ = try makeDNG(at: photo)
        try DNGMetadata.write(try json(sidecar), to: photo)
        let inside = try Data(contentsOf: photo)
        let store = SidecarStore(storage: { .qlickFiles })

        XCTAssertEqual(try store.read(photo: photo)?.summary.rating, 4, "edits inside the DNG are still read")
        store.enqueue(SidecarPatch(variant: "v1", replacement: .some(nil), defaultsVersion: 1, app: "test"), for: photo)
        _ = await store.flush()
        XCTAssertEqual(try Data(contentsOf: photo), inside)
        XCTAssertTrue(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path), "an empty .qlick file stands over them")
        XCTAssertEqual(try store.read(photo: photo)?.summary, LibrarySummary())
    }

    func testListingReadsADNGAsItsOwnSidecar() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        _ = try makeDNG(at: dir.appendingPathComponent("H.DNG"))
        try Data([0xFF, 0xD8]).write(to: dir.appendingPathComponent("I.jpg"))
        let listing = try PhotoFolder.listing(in: dir)
        XCTAssertEqual(listing.sidecars.count, 1)
        XCTAssertEqual(listing.sidecars[dir.appendingPathComponent("H.DNG").path]?.name, "H.DNG")
    }

    /// On a copy of a real DNG (`QLICK_TEST_DNG`): only its XMP changes, and
    /// every other XMP property is still there.
    func testARealDNG() throws {
        guard let path = ProcessInfo.processInfo.environment["QLICK_TEST_DNG"] else { throw XCTSkip("QLICK_TEST_DNG not set") }
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("real.DNG")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: photo)
        let before = try Data(contentsOf: photo)
        let fd = open(photo.path, O_RDONLY); defer { close(fd) }
        let layout = try DNGMetadata.layout(fd)
        let xmp = try XCTUnwrap(layout.xmp)
        let raw = try json(sidecar)
        XCTAssertTrue(try DNGMetadata.write(raw, to: photo))
        let after = try Data(contentsOf: photo)
        XCTAssertEqual(after.count, before.count)
        let start = Int(xmp.value), end = start + Int(xmp.count)
        XCTAssertEqual(after[..<start], before[..<start])
        XCTAssertEqual(after[end...], before[end...])
        XCTAssertEqual(try DNGMetadata.sidecar(of: photo), raw)
    }
}

/// Writes made in the DNG itself, as on a share or a disk that can't clone: the same bytes as through a copy, the
/// old bytes kept on the Mac until the write is read back, and put back when it's cut short.
final class DNGInPlaceTests: XCTestCase {
    private var journal: URL!

    override func setUpWithError() throws {
        journal = try folder()
        DNGJournal.directory = journal
        DNGJournal.reset()
    }

    override func tearDown() {
        DNGMetadata.forceInPlace = nil
        DNGMetadata.failAfter = nil
        DNGMetadata.beforeJournalRemoved = nil
        try? FileManager.default.removeItem(at: journal)
        DNGJournal.reset()
    }

    /// Both ways on copies of the same file, the same changes in turn: the same bytes each time.
    private func compare(xmp: Data?) throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let cloned = dir.appendingPathComponent("clone.DNG"), placed = dir.appendingPathComponent("place.DNG")
        _ = try makeDNG(at: cloned, xmp: xmp)
        _ = try makeDNG(at: placed, xmp: xmp)
        try setDates(cloned); try setDates(placed)
        var second = try json(sidecar)
        second["variants"] = .array([try json(#"{"id":"v1","rating":2,"flag":"reject"}"#)])
        let now = Date(timeIntervalSince1970: 1_750_000_000)
        for (index, raw) in [try json(sidecar), second, nil].enumerated() {
            DNGMetadata.forceInPlace = false
            XCTAssertTrue(try DNGMetadata.write(raw, to: cloned, now: now))
            DNGMetadata.forceInPlace = true
            XCTAssertTrue(try DNGMetadata.write(raw, to: placed, now: now))
            XCTAssertEqual(try Data(contentsOf: placed), try Data(contentsOf: cloned))
            XCTAssertEqual(try dates(placed).0, Date(timeIntervalSince1970: 1_700_000_000))
            XCTAssertEqual(try dates(placed).1, now.addingTimeInterval(Double(index)), "each write in the same second is later than the one before")
            XCTAssertEqual(try dates(cloned).1, now.addingTimeInterval(Double(index)))
            XCTAssertEqual(try DNGMetadata.sidecar(of: placed), raw)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: DNGMetadata.temporaryURL(for: placed).path), "no copy made")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: journal.path), [], "nothing left in the journal")
    }

    func testInPlaceWritesTheSameBytesAsThroughACopy() throws {
        try compare(xmp: nil)
        try compare(xmp: foreignPacket(rating: "3"))
        try compare(xmp: foreignPacket(padding: 10))
    }

    func testAWriteThatFailsIsPutBackAtOnce() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("A.DNG")
        _ = try makeDNG(at: photo)
        try setDates(photo)
        let before = try Data(contentsOf: photo)
        DNGMetadata.forceInPlace = true
        // Packet at the end, then the header's pointer: cut after the packet.
        DNGMetadata.failAfter = (1, true)
        XCTAssertThrowsError(try DNGMetadata.write(try json(sidecar), to: photo))
        XCTAssertEqual(try Data(contentsOf: photo), before, "old size, old bytes")
        XCTAssertEqual(try dates(photo).1, Date(timeIntervalSince1970: 1_700_000_100))
        XCTAssertFalse(DNGJournal.pending(photo.resolvingSymlinksInPath().path))
    }

    func testAWriteCutShortIsPutBackFromTheJournal() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("B.DNG")
        _ = try makeDNG(at: photo, xmp: foreignPacket(rating: "3", padding: 10))
        try setDates(photo)
        let before = try Data(contentsOf: photo)
        DNGMetadata.forceInPlace = true
        // The packet doesn't fit: it goes at the end, then its entry changes. The disk goes between the two.
        DNGMetadata.failAfter = (1, false)
        XCTAssertThrowsError(try DNGMetadata.write(try json(sidecar), to: photo))
        XCTAssertNotEqual(try Data(contentsOf: photo), before, "left half written")
        let path = photo.resolvingSymlinksInPath().path
        XCTAssertTrue(DNGJournal.pending(path))

        // The next launch reads the journal from its folder, and puts the file back before reading it.
        DNGJournal.reset()
        DNGMetadata.failAfter = nil
        XCTAssertEqual(try DNGMetadata.sidecar(of: photo)?["variants"].array.first?["rating"], .number(3))
        XCTAssertEqual(try Data(contentsOf: photo), before)
        XCTAssertEqual(try dates(photo).1, Date(timeIntervalSince1970: 1_700_000_100))
        XCTAssertFalse(DNGJournal.pending(path))

        // And the write goes through after.
        XCTAssertTrue(try DNGMetadata.write(try json(sidecar), to: photo))
        XCTAssertEqual(try DNGMetadata.sidecar(of: photo), try json(sidecar))
    }

    /// A read of the DNG while the lab is writing into it (the library, a thumbnail, the open photograph's watcher)
    /// finds the write's journal entry: it waits for the write, and reads what was written, rather than putting the old
    /// bytes back as for a write cut short, which lost the edits (a recipe on several photographs left the open one
    /// as it was).
    func testAReadDuringAWriteWaitsForItAndKeepsWhatWasWritten() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("D.DNG")
        _ = try makeDNG(at: photo, xmp: foreignPacket(rating: "3", padding: 10))
        let path = photo.resolvingSymlinksInPath().path
        let raw = try json(sidecar)
        DNGMetadata.forceInPlace = true
        let midWrite = DispatchSemaphore(value: 0), readStarted = DispatchSemaphore(value: 0), written = DispatchSemaphore(value: 0)
        DNGMetadata.beforeJournalRemoved = {
            midWrite.signal()
            // The read comes while the entry is still there.
            _ = readStarted.wait(timeout: .now() + 2)
            Thread.sleep(forTimeInterval: 0.2)
        }
        nonisolated(unsafe) var wrote: Result<Bool, Error>?
        Thread.detachNewThread {
            wrote = Result { try DNGMetadata.write(raw, to: photo) }
            written.signal()
        }
        XCTAssertEqual(midWrite.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(DNGJournal.pending(path), "the write's entry, before it goes")
        readStarted.signal()
        XCTAssertEqual(try DNGMetadata.sidecar(of: photo), raw, "the read sees what was written")
        XCTAssertEqual(written.wait(timeout: .now() + 5), .success)
        XCTAssertEqual(try wrote?.get(), true)
        XCTAssertFalse(DNGJournal.pending(path))
        XCTAssertEqual(try DNGMetadata.sidecar(of: photo), raw, "the file keeps it")
    }

    func testRecoverAllPutsBackEveryFileWhoseDiskIsThere() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("C.DNG")
        _ = try makeDNG(at: photo)
        let before = try Data(contentsOf: photo)
        DNGMetadata.forceInPlace = true
        DNGMetadata.failAfter = (2, false)
        XCTAssertThrowsError(try DNGMetadata.write(try json(sidecar), to: photo))
        DNGMetadata.failAfter = nil
        DNGJournal.reset()
        DNGJournal.recoverAll()
        XCTAssertEqual(try Data(contentsOf: photo), before)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: journal.path), [])
    }

    /// A DNG that refuses the write (here, a share gone half way) keeps its edits in a sidecar beside it, made at
    /// once; they read back, and the DNG is as it was. `QLICK_NAS_BENCH_DIR` runs it in a folder on a share.
    func testADNGThatRefusesTheWriteKeepsItsEditsInASidecar() async throws {
        let base = ProcessInfo.processInfo.environment["QLICK_NAS_BENCH_DIR"].map { URL(fileURLWithPath: $0) }
        let dir = try base.map { url -> URL in
            let inside = url.appendingPathComponent("fallback-\(UUID().uuidString.prefix(8))")
            try FileManager.default.createDirectory(at: inside, withIntermediateDirectories: true)
            return inside
        } ?? folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("F.DNG")
        _ = try makeDNG(at: photo)
        let before = try Data(contentsOf: photo)
        DNGMetadata.forceInPlace = true
        DNGMetadata.failAfter = (0, true)
        let store = SidecarStore(storage: { .insideDNG })
        store.enqueue(SidecarPatch(variant: "v1", rating: 4, defaultsVersion: 1, app: "test"), for: photo)
        let failures = await store.flush()
        XCTAssertEqual(failures, [:], "nothing lost: the sidecar took the edits")
        XCTAssertTrue(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path))
        XCTAssertEqual(try store.read(photo: photo)?.summary.rating, 4)
        XCTAssertEqual(try Data(contentsOf: photo), before)
    }

    func testOnTheStartupDiskWritesGoThroughAClone() {
        XCTAssertFalse(DNGMetadata.writesInPlace(FileManager.default.temporaryDirectory))
    }

    /// The network's bytes in and out so far, on every interface.
    private func traffic() -> (in: UInt64, out: UInt64) {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return (0, 0) }
        defer { freeifaddrs(list) }
        var total: (in: UInt64, out: UInt64) = (0, 0)
        var item = list
        while let entry = item?.pointee {
            if entry.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = entry.ifa_data?.assumingMemoryBound(to: if_data.self).pointee,
               String(cString: entry.ifa_name).hasPrefix("en") {
                total.in += UInt64(data.ifi_ibytes); total.out += UInt64(data.ifi_obytes)
            }
            item = entry.ifa_next
        }
        return total
    }

    /// Bytes and time of a save into a real DNG (`QLICK_TEST_DNG`) copied into a scratch folder on a share
    /// (`QLICK_NAS_BENCH_DIR`), through a copy and in place. The copy is removed after.
    func testSaveOnAShareMeasured() throws {
        let environment = ProcessInfo.processInfo.environment
        guard let source = environment["QLICK_TEST_DNG"], let folder = environment["QLICK_NAS_BENCH_DIR"] else {
            throw XCTSkip("QLICK_TEST_DNG and QLICK_NAS_BENCH_DIR not set")
        }
        let photo = URL(fileURLWithPath: folder).appendingPathComponent("bench-\(UUID().uuidString.prefix(8)).DNG")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: source), to: photo)
        defer { try? FileManager.default.removeItem(at: photo) }
        var raw = try json(sidecar)
        var report = "DNG \((try FileManager.default.attributesOfItem(atPath: photo.path)[.size] as? Int ?? 0) / 1_000_000) MB\n"
        // A copy through a hidden name is refused by some shares: what it costs is measured with a name in view,
        // the copy and the check byte for byte, as a write through a copy makes them.
        for _ in 0..<2 {
            let copy = URL(fileURLWithPath: folder).appendingPathComponent("bench-copy-\(UUID().uuidString.prefix(8)).DNG")
            let before = traffic(), start = Date()
            let copied = copyfile(photo.path, copy.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE))
            if copied == 0 { try? DNGMetadata.verify(original: photo, copy: copy, unchanged: (try? Data(contentsOf: photo, options: .alwaysMapped).count) ?? 0, except: []) }
            let seconds = Date().timeIntervalSince(start), after = traffic()
            unlink(copy.path)
            report += "copy + check (as through a copy): \(String(format: "%.3f", seconds)) s, in \((after.in - before.in) / 1000) kB, out \((after.out - before.out) / 1000) kB\n"
        }
        DNGMetadata.forceInPlace = false
        let hidden = (try? DNGMetadata.write(raw, to: photo)) == nil
        report += "write through a hidden copy: \(hidden ? "refused by the share" : "made")\n"
        DNGMetadata.forceInPlace = true
        for index in 0..<4 {
            raw["variants"] = .array([try json(#"{"id":"v1","rating":\#(index + 1)}"#)])
            let before = traffic(), start = Date()
            XCTAssertTrue(try DNGMetadata.write(raw, to: photo))
            let seconds = Date().timeIntervalSince(start), after = traffic()
            report += "save in place: \(String(format: "%.3f", seconds)) s, in \((after.in - before.in) / 1000) kB, out \((after.out - before.out) / 1000) kB\n"
        }
        // A read of the XMP of a file the lab hasn't seen.
        let other = URL(fileURLWithPath: folder).appendingPathComponent("bench-read-\(UUID().uuidString.prefix(8)).DNG")
        try FileManager.default.copyItem(at: photo, to: other)
        defer { try? FileManager.default.removeItem(at: other) }
        let before = traffic(), start = Date()
        XCTAssertEqual(try DNGMetadata.sidecar(of: other), raw)
        let after = traffic()
        report += "read XMP: \(String(format: "%.3f", Date().timeIntervalSince(start))) s, in \((after.in - before.in) / 1000) kB\n"
        print(report)
        try report.write(toFile: (environment["QLICK_BENCH_REPORT"] ?? NSTemporaryDirectory() + "dng-save-bench.txt"), atomically: true, encoding: .utf8)
    }

    func testOneReadTakesTheHeadAndPacket() throws {
        let dir = try folder(); defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("D.DNG")
        _ = try makeDNG(at: photo, xmp: foreignPacket(rating: "3"))
        let fd = open(photo.path, O_RDONLY); defer { close(fd) }
        let head = try DNGMetadata.head(fd)
        let layout = try DNGMetadata.layout(fd, head: head)
        XCTAssertEqual(layout, try DNGMetadata.layout(fd))
        XCTAssertEqual(try DNGMetadata.packet(fd, layout, head: head), try DNGMetadata.packet(fd, layout))
    }
}
