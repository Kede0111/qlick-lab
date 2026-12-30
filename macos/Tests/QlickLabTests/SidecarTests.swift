import AppKit
import CryptoKit
import XCTest
@testable import QlickLab

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
private let data = root.appendingPathComponent("data")

private func folder() throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-sidecars-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func json(_ text: String) throws -> JSONValue { try JSONDecoder().decode(JSONValue.self, from: Data(text.utf8)) }

/// The session the next launch reads: the photograph's edits written to its
/// sidecar, then read back with the session, as `SessionStore.read` does.
@MainActor func relaunchSession(of model: EditorModel, store: SidecarStore, data: URL) async -> EditorSession? {
    guard var session = model.session else { return nil }
    await model.flushSidecars()
    session.sidecar = SidecarRestore.read(photo: session.source, store: store, data: data)
    return session
}

/// The format itself: diffs, the frozen tables, unknown keys, writes.
final class SidecarFormatTests: XCTestCase {
    private var table: SidecarDefaults { get throws { try SidecarDefaults.load(version: 1, data: data) } }

    /// Every released table, by hash. A changed default is a new table; an
    /// old one never changes, or photos saved against it would change.
    func testDefaultsTablesAreFrozen() throws {
        let frozen = [1: "d1db8208a62b2b340884911d669ddb453ac7fae8ed59d4ddfec24c70bf81380d"]
        let files = try FileManager.default.contentsOfDirectory(atPath: data.appendingPathComponent("sidecar-defaults").path).filter { $0.hasSuffix(".json") }
        XCTAssertEqual(files.count, SidecarDefaults.latest, "one table per version, and the newest is `SidecarDefaults.latest`")
        for version in 1...SidecarDefaults.latest {
            let bytes = try Data(contentsOf: SidecarDefaults.url(version: version, data: data))
            let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
            XCTAssertEqual(hash, frozen[version], "data/sidecar-defaults/v\(version).json changed. Released tables are frozen: write the next version with scripts/sidecar_defaults.py instead.")
            XCTAssertEqual(try SidecarDefaults.load(version: version, data: data).version, version)
        }
    }

    /// What a new photograph starts with besides the engine's parameters is
    /// the newest table's; the engine's own are checked with the helper
    /// (`SidecarModelTests`).
    @MainActor func testLatestTableMatchesTheAppsOwnDefaults() throws {
        let table = try SidecarDefaults.load(version: SidecarDefaults.latest, data: data)
        XCTAssertEqual(table.film, EditState().film)
        XCTAssertEqual(table.paper, EditState().paper)
        XCTAssertEqual(table.border, try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(BorderSettings())))
        XCTAssertEqual(table.crop, try JSONDecoder().decode(JSONValue.self, from: JSONEncoder().encode(CropSettings())))
        XCTAssertEqual(table.params[EditorModel.lensCorrectionPath], .bool(true))
    }

    func testChangesKeepOnlyWhatDiffersAndReadBackExactly() throws {
        let base = try json(#"{"a": {"x": 0.10000000149011612, "y": [1, 2, 3], "z": null}, "b": true, "c": "auto"}"#)
        XCTAssertNil(base.changes(from: base))
        var edited = base
        edited["a.x"] = .number(0.1)            // the slider's decimal beside a widened f32 default: kept
        edited["a.y"] = .array([.number(1), .number(2), .number(4)])
        edited["a.z"] = .array([.number(0.5)])
        edited["d"] = .number(7)                // a key the base lacks: kept
        let changes = try XCTUnwrap(edited.changes(from: base))
        XCTAssertEqual(changes, try json(#"{"a": {"x": 0.1, "y": [1, 2, 4], "z": [0.5]}, "d": 7}"#))
        XCTAssertEqual(base.overlaid(with: changes), edited)
        // A null set over a value is a change, and reads back as null.
        var cleared = base; cleared["c"] = .null
        XCTAssertEqual(base.overlaid(with: try XCTUnwrap(cleared.changes(from: base))), cleared)
    }

    func testEditsRoundTripThroughTheStoredForm() throws {
        let table = try table
        var state = EditState()
        state.film = "kodak_portra_400"
        state.params = table.params
        state.params["prep.highlights"] = .number(-40)
        state.params["io.rotate_cw"] = .number(3)
        state.params["film_render.grain.rms_granularity"] = .array([.number(12), .number(13), .number(12)])
        state.crop.rect = CGRect(x: 0.1, y: 0.2, width: 0.7, height: 0.6)
        state.crop.angle = 2.5
        state.crop.aspect = .threeTwo
        state.border = BorderSettings(enabled: true, style: .keyline, export: false)
        state.brightnessMatch = BrightnessMatch(ev: 0.42, inputs: .object([:]), highlightLimited: true)
        let stored = PhotoSidecar.encodeEdits(state, matchSolved: true, table: table)
        XCTAssertEqual(stored["params"], try json(#"{"prep": {"highlights": -40}, "io": {"rotate_cw": 3}, "film_render": {"grain": {"rms_granularity": [12, 13, 12]}}}"#))
        XCTAssertEqual(stored["brightnessMatch"], try json(#"{"ev": 0.42, "highlightLimited": true}"#), "the match's inputs are the edits; they aren't stored")
        XCTAssertEqual(stored["crop"]["angle"], .number(2.5))
        XCTAssertNil(stored.object?["crop"]?.object?["custom"], "only what differs from the table")
        let read = try PhotoSidecar.decodeEdits(stored, table: table)
        var expected = state; expected.brightnessMatch?.inputs = nil
        XCTAssertEqual(read.state, expected)
        XCTAssertTrue(read.matchSolved)
        // A match still waiting for its solve is solved again on opening.
        let stale = PhotoSidecar.encodeEdits(state, matchSolved: false, table: table)
        XCTAssertEqual(stale["brightnessMatch"]["solved"], .bool(false))
        XCTAssertFalse(try PhotoSidecar.decodeEdits(stale, table: table).matchSolved)
        // A new photograph's edits store only the film and paper.
        var plain = EditState(); plain.params = table.params
        XCTAssertEqual(PhotoSidecar.encodeEdits(plain, matchSolved: false, table: table), try json(#"{"film": "kodak_gold_200", "paper": "kodak_portra_endura"}"#))
    }

    func testDamagedNewerAndOversizedSidecarsAreRefused() throws {
        XCTAssertThrowsError(try PhotoSidecar(data: Data("not json".utf8)))
        XCTAssertThrowsError(try PhotoSidecar(data: Data(#"{"qlick": 2, "defaultsVersion": 1, "variants": []}"#.utf8))) { XCTAssertEqual($0 as? PhotoSidecar.Problem, .newer) }
        XCTAssertThrowsError(try PhotoSidecar(data: Data(#"{"qlick": 1, "defaultsVersion": 99, "variants": []}"#.utf8))) { XCTAssertEqual($0 as? PhotoSidecar.Problem, .newer) }
        XCTAssertThrowsError(try PhotoSidecar(data: Data(#"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "a", "rating": 9}]}"#.utf8)))
        XCTAssertThrowsError(try PhotoSidecar(data: Data(#"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "a"}, {"id": "a"}]}"#.utf8)))
        XCTAssertThrowsError(try PhotoSidecar(data: Data(#"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "a", "flag": "maybe"}]}"#.utf8)))
        XCTAssertThrowsError(try PhotoSidecar(data: Data(count: PhotoSidecar.maximumSize + 1))) { XCTAssertEqual($0 as? PhotoSidecar.Problem, .tooLarge) }
        let table = try table
        XCTAssertThrowsError(try PhotoSidecar.decodeEdits(try json(#"{"crop": {"rect": [[0.5, 0], [0.9, 1]]}}"#), table: table), "a crop outside the photograph")
        XCTAssertThrowsError(try PhotoSidecar.decodeEdits(try json(#"{"params": {"io": {"rotate_cw": 1.5}}}"#), table: table))
        XCTAssertThrowsError(try PhotoSidecar.decodeEdits(try json(#"{"film": 3}"#), table: table))
    }

    /// The fixtures in macos/Tests/Fixtures/sidecars, which the Windows and Linux
    /// readers are checked against too.
    func testFixtures() throws {
        let fixtures = root.appendingPathComponent("macos/Tests/Fixtures/sidecars")
        func read(_ name: String) throws -> PhotoSidecar { try PhotoSidecar(data: Data(contentsOf: fixtures.appendingPathComponent(name))) }
        let table = try table

        let minimal = try read("minimal.qlick")
        XCTAssertEqual(minimal.variants.map(\.id), ["3f9c2a1b"])
        XCTAssertEqual(minimal.variants[0].rating, 0)
        XCTAssertNil(minimal.variants[0].flag)
        let plain = try PhotoSidecar.decodeEdits(try XCTUnwrap(minimal.variants[0].edits), table: table)
        XCTAssertEqual(plain.state.film, "kodak_portra_400")
        XCTAssertEqual(plain.state.params, table.params)
        XCTAssertEqual(plain.state.crop, CropSettings())
        XCTAssertNil(plain.state.brightnessMatch)

        let edited = try read("edited.qlick")
        XCTAssertEqual(edited.variants[0].rating, 3)
        XCTAssertEqual(edited.variants[0].flag, .pick)
        let saved = try PhotoSidecar.decodeEdits(try XCTUnwrap(edited.variants[0].edits), table: table).state
        XCTAssertEqual(saved.params["prep.highlights"], .number(-40))
        XCTAssertEqual(saved.params["prep.exposure_ev"], .number(0.65))
        XCTAssertEqual(saved.params["prep.shadows"], table.params["prep.shadows"])
        XCTAssertEqual(saved.params["io.rotate_cw"], .number(1))
        XCTAssertEqual(ImageSize.target(of: saved.params), 4000)
        XCTAssertEqual(saved.crop.rect, CGRect(x: 0.1, y: 0.05, width: 0.8, height: 0.9))
        XCTAssertEqual(saved.crop.aspect, .freeform)
        XCTAssertEqual(saved.border.style, .keyline)
        XCTAssertTrue(saved.border.enabled)
        XCTAssertEqual(saved.border.color.hex, "#f4efe6")
        XCTAssertEqual(saved.border.width, BorderSettings.defaultWidth)
        XCTAssertEqual(saved.brightnessMatch, BrightnessMatch(ev: 0.45, inputs: nil, highlightLimited: false))

        let reject = try read("rated-reject.qlick")
        XCTAssertEqual(reject.variants[0].rating, 4)
        XCTAssertEqual(reject.variants[0].flag, .reject)
        XCTAssertNil(reject.variants[0].edits)

        let two = try read("two-variants.qlick")
        XCTAssertEqual(two.variants.map(\.id), ["a1", "b7"])
        XCTAssertEqual(two.variants.map(\.rating), [2, 5])
        XCTAssertEqual(two.variants.map(\.flag), [nil, .pick])
        let copy = try PhotoSidecar.decodeEdits(try XCTUnwrap(two.variants[1].edits), table: table)
        XCTAssertEqual(copy.state.film, "kodak_trix")
        XCTAssertFalse(copy.matchSolved)
        XCTAssertEqual(copy.state.brightnessMatch?.highlightLimited, true)

        let unknown = try read("unknown-keys.qlick")
        let future = try PhotoSidecar.decodeEdits(try XCTUnwrap(unknown.variants[0].edits), table: table).state
        XCTAssertEqual(future.params["prep.highlights"], .number(-20))
        XCTAssertEqual(future.crop.rect.height, 0.8)

        XCTAssertThrowsError(try read("newer-schema.qlick")) { XCTAssertEqual($0 as? PhotoSidecar.Problem, .newer) }
        XCTAssertThrowsError(try read("newer-defaults.qlick")) { XCTAssertEqual($0 as? PhotoSidecar.Problem, .newer) }
    }

    /// Writing this version's edits keeps everything it doesn't know, and
    /// what another app or Mac set meanwhile.
    func testAWriteKeepsUnknownKeysAndOtherFields() throws {
        let table = try table
        let file = try Data(contentsOf: root.appendingPathComponent("macos/Tests/Fixtures/sidecars/unknown-keys.qlick"))
        var raw = try PhotoSidecar(data: file).raw
        raw["variants"] = .array([raw["variants"].array[0].overlaid(with: try json(#"{"rating": 4, "flag": "reject"}"#))])
        var state = EditState(); state.film = "kodak_gold_200"; state.params = table.params
        state.params["prep.shadows"] = .number(15)
        let patch = SidecarPatch(variant: "e5", edits: PhotoSidecar.encodeEdits(state, matchSolved: false, table: table),
                                 known: ["params": [table.params], "crop": [table.crop], "border": [table.border]],
                                 defaultsVersion: 1, app: "0.15.0")
        let written = try XCTUnwrap(try patch.applied(to: raw))
        XCTAssertEqual(written["sync.device"], .string("Studio iMac"))
        XCTAssertEqual(written["app"], .string("0.15.0"))
        let variant = written["variants"].array[0]
        XCTAssertEqual(variant["label"], .string("red"))
        XCTAssertEqual(variant["tags"], .array([.string("street"), .string("night")]))
        XCTAssertEqual(variant["rating"], .number(4))
        XCTAssertEqual(variant["flag"], .string("reject"))
        let edits = variant["edits"]
        XCTAssertEqual(edits["futureGroup.amount"], .number(1))
        XCTAssertEqual(edits["params.future_stage.strength"], .number(2))
        XCTAssertEqual(edits["params.prep.future_knob"], .number(3))
        XCTAssertEqual(edits["crop.futureField"], .bool(true))
        // What this version knows is its own: the old highlights and crop are gone.
        XCTAssertEqual(edits["params.prep.highlights"], .null)
        XCTAssertEqual(edits["params.prep.shadows"], .number(15))
        XCTAssertEqual(edits["crop.rect"], .null)
        XCTAssertEqual(edits["film"], .string("kodak_gold_200"))
        // A newer file is never written over.
        var newer = raw; newer["qlick"] = .number(2)
        XCTAssertThrowsError(try patch.applied(to: newer))
    }

    /// A recipe forgotten (Reset Edits, Recipe › None) leaves the variant naming none: its name and QLab's
    /// reference both go. A new name also drops the reference, which named the recipe before.
    func testForgettingARecipeDropsItsNameAndReference() throws {
        let raw = try json(#"{"qsidecar": 1, "defaultsVersion": 1, "app": "QLab 1.4", "variants": [{"id": "v", "rating": 3, "recipe": "Portra", "recipeRef": {"id": "ID-PORTRA"}}]}"#)
        let forgotten = try XCTUnwrap(try SidecarPatch(variant: "v", primary: true, recipe: .some(nil), defaultsVersion: 1, app: "test").applied(to: raw))
        XCTAssertEqual(forgotten["variants"].array[0]["recipe"], .null)
        XCTAssertEqual(forgotten["variants"].array[0]["recipeRef"], .null)
        XCTAssertEqual(forgotten["variants"].array[0]["rating"], .number(3), "the rest stays")
        let renamed = try XCTUnwrap(try SidecarPatch(variant: "v", primary: true, recipe: .some("Gold"), defaultsVersion: 1, app: "test").applied(to: raw))
        XCTAssertEqual(renamed["variants"].array[0]["recipe"], .string("Gold"))
        XCTAssertEqual(renamed["variants"].array[0]["recipeRef"], .null)
        let untouched = try XCTUnwrap(try SidecarPatch(variant: "v", primary: true, rating: 4, defaultsVersion: 1, app: "test").applied(to: raw))
        XCTAssertEqual(untouched["variants"].array[0]["recipeRef"]["id"], .string("ID-PORTRA"), "a change without a recipe leaves the reference")
    }

    func testStoreWritesAtomicallyQueuesReadsAndRemovesEmptySidecars() async throws {
        let table = try table
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("IMG_0412.CR3")
        try Data("raw".utf8).write(to: photo)
        let store = SidecarStore()
        XCTAssertNil(try store.read(photo: photo))
        var state = EditState(); state.params = table.params; state.params["prep.contrast"] = .number(20)
        let known: [String: [JSONValue]] = ["params": [table.params], "crop": [table.crop], "border": [table.border]]
        let patch = SidecarPatch(variant: "v1", edits: PhotoSidecar.encodeEdits(state, matchSolved: false, table: table),
                                 known: known, defaultsVersion: 1, app: "test")
        store.enqueue(patch, for: photo)
        // Queued, not yet written: reads already see it.
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path))
        XCTAssertEqual(try store.read(photo: photo)?.variants.first?.edits?["params.prep.contrast"], .number(20))
        let failures = await store.flush()
        XCTAssertEqual(failures, [:])
        XCTAssertEqual(PhotoSidecar.url(for: photo).lastPathComponent, "IMG_0412.CR3.qsidecar")
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted()
        XCTAssertEqual(names, ["IMG_0412.CR3", "IMG_0412.CR3.qsidecar"], "no temporary file left behind")
        let written = try XCTUnwrap(try store.read(photo: photo))
        XCTAssertEqual(written.defaultsVersion, 1)
        XCTAssertEqual(written.raw["qsidecar"], .number(1))
        XCTAssertEqual(written.variants.map(\.id), ["v1"])
        // The same content gives the same bytes.
        let bytes = try Data(contentsOf: PhotoSidecar.url(for: photo))
        XCTAssertEqual(try PhotoSidecar.encode(written.raw), bytes)
        // Removing the only variant's edits leaves nothing: the file goes.
        store.enqueue(SidecarPatch(variant: "v1", edits: .some(nil), known: known, defaultsVersion: 1, app: "test"), for: photo)
        await store.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path))
        XCTAssertNil(try store.read(photo: photo))
    }

    /// A photograph retouched at length keeps its edits: a sidecar of several megabytes is written and read back; one
    /// the lab couldn't read again is never written, and the one there stays.
    func testLongEditsAreReadBackAndNoneIsWrittenThatCouldntBe() async throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = dir.appendingPathComponent("IMG_0001.JPG")
        try Data("jpeg".utf8).write(to: photo)
        let store = SidecarStore()
        func patch(points: Int) -> SidecarPatch {
            let strokes = JSONValue.array((0..<points).map { .array([.number(Double($0) / 1_000_003), .number(Double($0) / 999_983)]) })
            return SidecarPatch(variant: "v1", replacement: .some(.object(["qsidecar": .number(1), "defaultsVersion": .number(1), "app": .string("test"), "variants": .array([
                .object(["id": .string("v1"), "rating": .number(3), "strokes": strokes])])])), defaultsVersion: 1, app: "test")
        }
        store.enqueue(patch(points: 60_000), for: photo)
        var failures = await store.flush()
        XCTAssertEqual(failures, [:])
        let written = try Data(contentsOf: PhotoSidecar.url(for: photo))
        XCTAssertGreaterThan(written.count, 1_048_576)
        XCTAssertEqual(try store.read(photo: photo)?.summary.rating, 3)

        store.enqueue(patch(points: 600_000), for: photo)
        failures = await store.flush()
        XCTAssertEqual(failures.count, 1)
        XCTAssertEqual(try Data(contentsOf: PhotoSidecar.url(for: photo)), written, "the one there stays")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: dir.path).sorted(), ["IMG_0001.JPG", "IMG_0001.JPG.qsidecar"])
    }

    func testOnlyPassingErrorsAreTriedAgain() {
        let tooMany = NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileWriteUnknown.rawValue,
                              userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EMFILE))])
        XCTAssertTrue(FileLimit.isTransient(tooMany), "too many files open, under a Cocoa error")
        XCTAssertTrue(FileLimit.isTransient(POSIXError(.ETIMEDOUT)))
        XCTAssertFalse(FileLimit.isTransient(POSIXError(.EACCES)), "a read-only folder stays refused")
        XCTAssertFalse(FileLimit.isTransient(CocoaError(.fileWriteNoPermission)))
    }

    func testTheLabAsksForMoreThanTheDefaultOpenFiles() {
        FileLimit.raise()
        XCTAssertGreaterThan(FileLimit.current, 256)
    }

    func testUnwritableAndNewerSidecarsFailWithoutChangingAnything() async throws {
        let table = try table
        let dir = try folder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)
            try? FileManager.default.removeItem(at: dir)
        }
        let photo = dir.appendingPathComponent("a.jpg"), newer = dir.appendingPathComponent("b.jpg")
        try Data().write(to: photo); try Data().write(to: newer)
        let future = Data(#"{"qlick": 2, "defaultsVersion": 1, "variants": [{"id": "x"}]}"#.utf8)
        try future.write(to: PhotoSidecar.url(for: newer))
        let store = SidecarStore()
        let known: [String: [JSONValue]] = ["params": [table.params], "crop": [table.crop], "border": [table.border]]
        let edits = PhotoSidecar.encodeEdits(EditState(), matchSolved: false, table: table)
        store.enqueue(SidecarPatch(variant: "x", edits: edits, known: known, defaultsVersion: 1, app: "test"), for: newer)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
        store.enqueue(SidecarPatch(variant: "v", edits: edits, known: known, defaultsVersion: 1, app: "test"), for: photo)
        let failures = await store.flush()
        XCTAssertEqual(Set(failures.keys), [photo.standardizedFileURL, newer.standardizedFileURL])
        XCTAssertEqual(try Data(contentsOf: PhotoSidecar.url(for: newer)), future)
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path))
        XCTAssertNil(try store.read(photo: photo), "failed changes are dropped")
    }
}

/// The app with sidecars: per-photograph edits, migration, launch.
@MainActor final class SidecarModelTests: XCTestCase {
    private var paths: EnginePaths {
        EnginePaths(helper: root.appendingPathComponent("target/release/spektrafilm-native"),
                    exporter: root.appendingPathComponent("target/release/spektrafilm-f64"), data: data)
    }

    private func fixture(in dir: URL, _ name: String) throws -> URL {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 96, pixelsHigh: 64, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 96 * 3, bitsPerPixel: 24)!
        for i in 0..<(96 * 64 * 3) { bitmap.bitmapData![i] = UInt8(i % 251) }
        let url = dir.appendingPathComponent(name)
        try bitmap.representation(using: .png, properties: [:])!.write(to: url)
        return url
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(30)
        while !predicate() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(predicate())
    }

    /// Settings this suite changes, restored afterwards.
    private func preferences(match: Bool) {
        let defaults = UserDefaults.standard
        let stocks = [EditorModel.newPhotoFilmKey, EditorModel.newPhotoPaperKey]
        let saved = (["autoPlaceNewImages", "sidecars"] + stocks).map { ($0, defaults.object(forKey: $0)) }
        addTeardownBlock { for (key, value) in saved { defaults.set(value, forKey: key) } }
        defaults.set(match, forKey: "autoPlaceNewImages")
        defaults.set(true, forKey: "sidecars")
        // New photographs start with the defaults table's film and paper.
        for key in stocks { defaults.removeObject(forKey: key) }
    }

    private func model(store: SidecarStore) async -> EditorModel {
        let model = EditorModel(sidecars: store)
        addTeardownBlock { @MainActor in model.shutdown() }
        await model.start(paths: paths, restoration: Task { nil })
        return model
    }

    func testTheEnginesDefaultsAreTheNewestTable() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        let client = try EngineClient(paths: paths)
        defer { client.stop() }
        var defaults = try await client.request(["command": .string("catalog")]).1["defaults"]
        defaults[EditorModel.lensCorrectionPath] = .bool(true)
        // Qlick Lab's effects aren't in the table: a sidecar keeps them as stored values, which NEgs passes over.
        if case .object(var object) = defaults { object["effects"] = nil; defaults = .object(object) }
        // Nor are colourless grain, no film and the halation's highlights: kept as stored values the same way, so
        // earlier versions still read the sidecars.
        // Nor is the exposure as shot (`io.as_shot_exposure`): stored with every new edit, and false for those before.
        // Nor is the colour mixer: its lanes are zero, no change, so the engine's defaults stand in for them.
        // Nor are the curves on the scene and on the print: straight lines, no change.
        // Nor are the Frontier's keys on the print (`post.keys`): at 0, no change.
        // Nor are the film's headroom for Auto Exposure (stored with every new edit, false for those before) and Tone
        // on the print (its defaults are the scene's tone, as before it).
        // Nor are the spots and the dodges and burns: empty lists, kept with the edit as stored values.
        // Nor is the lab scanner (`lab_scan`): it acts only with its paper, which no earlier edit names, and its
        // settings are kept with the edit as stored values.
        // Nor are a finished scan's settings (`reprint`): written only for a photograph declared one.
        for path in ["reprint", "post.keys", "spotting", "dodge_burn", "lab_scan", "film_render.grain.luminance_only", "io.no_film", "film_render.halation.highlights_only", "io.as_shot_exposure",
                     "camera.auto_exposure_headroom", "print_render.tone",
                     "film_render.halation.threshold_ev", "film_render.halation.softness_ev", "film_render.halation.gain_ev",
                     "prep.mixer_hue", "prep.mixer_saturation", "prep.mixer_luminance"] + CurvePlace.film {
            defaults = defaults.removing(path)
        }
        let table = try SidecarDefaults.load(version: SidecarDefaults.latest, data: data)
        XCTAssertEqual(defaults, table.params, "The engine's defaults changed. Write the next table with scripts/sidecar_defaults.py and raise SidecarDefaults.latest; old photographs keep theirs.")
    }

    /// A photograph without edits develops as shot: no meter, no match (with Match camera brightness never chosen),
    /// nothing marked as changed. Edits saved before the exposure as shot keep the meter they had and the brightness
    /// they were made with; a new edit saves both choices, which read back the same.
    func testNewPhotographsDevelopAsShotAndOldEditsKeepTheirs() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        UserDefaults.standard.removeObject(forKey: "autoPlaceNewImages")
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let fresh = try fixture(in: dir, "fresh.png"), old = try fixture(in: dir, "old.png")
        // Saved by an earlier version against table 1: only its contrast, so the table's meter (on).
        let saved = #"{"qsidecar": 1, "defaultsVersion": 1, "variants": [{"id": "a", "edits": {"film": "kodak_gold_200", "paper": "kodak_portra_endura", "params": {"prep": {"contrast": 20}}}}]}"#
        try Data(saved.utf8).write(to: PhotoSidecar.url(for: old))
        let store = SidecarStore()
        let model = await model(store: store)
        XCTAssertFalse(model.autoPlaceNewImages, "Match camera brightness is off until chosen")

        model.open(fresh)
        XCTAssertEqual(model.value(EditorModel.autoExposurePath), .bool(false))
        XCTAssertEqual(model.value(EditorModel.asShotExposurePath), .bool(true))
        XCTAssertFalse(model.matchesBrightness)
        XCTAssertFalse(model.isModified(EditorModel.autoExposurePath))
        XCTAssertFalse(model.isModified(EditorModel.asShotExposurePath))
        XCTAssertEqual(InspectorEdits.brightnessCount(model), 0, "a new photograph shows no brightness edit")

        model.open(old)
        XCTAssertEqual(model.value("prep.contrast"), .number(20))
        XCTAssertEqual(model.value(EditorModel.autoExposurePath), .bool(true), "the meter it was saved with")
        XCTAssertEqual(model.value(EditorModel.asShotExposurePath), .bool(false), "the brightness it was made with")
        await model.flushSidecars()
        XCTAssertEqual(try Data(contentsOf: PhotoSidecar.url(for: old)), Data(saved.utf8), "opening isn't editing")

        // A new edit stores how the photograph is exposed, which table 1 doesn't say.
        model.open(fresh)
        model.set("prep.contrast", .number(10))
        model.open(old)
        await store.flush()
        let edits = try XCTUnwrap(try store.read(photo: fresh)?.variants.first?.edits)
        XCTAssertEqual(edits["params.camera.auto_exposure"], .bool(false))
        XCTAssertEqual(edits["params.io.as_shot_exposure"], .bool(true))
        model.open(fresh)
        XCTAssertEqual(model.value(EditorModel.autoExposurePath), .bool(false))
        XCTAssertEqual(model.value(EditorModel.asShotExposurePath), .bool(true))
        try await waitUntil { model.previewCurrent || model.error != nil }
        XCTAssertNil(model.error)
    }

    /// Apply Auto Exposure on several photographs: the scene meter on each, from its exposure as shot, Exposure
    /// at 0 and the match off, as one undo step; Exposure as Shot takes it back to the camera's own.
    func testApplyAutoExposureOnSeveralIsOneUndoStep() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: true)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let open = try fixture(in: dir, "open.png"), first = try fixture(in: dir, "first.png"), second = try fixture(in: dir, "second.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(open)
        try await waitUntil { model.previewCurrent || model.error != nil }
        let undo = UndoManager(); undo.groupsByEvent = false; model.undoManager = undo

        undo.beginUndoGrouping()
        model.labAuto(whiteBalance: false, exposure: .auto, to: [first, second])
        try await waitUntil { model.libraryNote?.text == LabExposure.auto.action && model.backgroundWork == nil }
        undo.endUndoGrouping()
        await store.flush()
        for photo in [first, second] {
            let edits = try XCTUnwrap(try store.read(photo: photo)?.variants.first?.edits, photo.lastPathComponent)
            let state = try PhotoSidecar.decodeEdits(edits, table: SidecarDefaults.load(version: 1, data: data)).state
            XCTAssertEqual(state.params[EditorModel.autoExposurePath], .bool(true))
            XCTAssertEqual(state.params[EditorModel.meteringPath], .string(EditorModel.autoMetering))
            XCTAssertEqual(state.params[EditorModel.asShotExposurePath], .bool(true))
            XCTAssertEqual(state.params["prep.exposure_ev"].double, 0)
            XCTAssertNil(state.brightnessMatch, "the match is off")
        }
        XCTAssertEqual(undo.undoActionName, "Apply Auto Exposure")
        undo.undo()
        await store.flush()
        XCTAssertNil(try store.read(photo: first)?.variants.first?.edits, "one step takes back every photograph")
        XCTAssertNil(try store.read(photo: second)?.variants.first?.edits)
        model.undoManager = nil
    }

    /// Apply Auto Exposure on the open photograph alone: an edit of its own; then Exposure as Shot takes it back.
    func testApplyAutoExposureOnTheOpenPhotograph() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: true)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let open = try fixture(in: dir, "open.png")
        let model = await model(store: SidecarStore())
        model.open(open)
        try await waitUntil { model.previewCurrent || model.error != nil }
        XCTAssertTrue(model.matchesBrightness, "Match camera brightness chosen in Settings")
        model.labAuto(whiteBalance: false, exposure: .auto, to: [open])
        try await waitUntil { model.value(EditorModel.autoExposurePath) == .bool(true) }
        XCTAssertEqual(model.value(EditorModel.meteringPath), .string(EditorModel.autoMetering))
        XCTAssertFalse(model.matchesBrightness)
        model.labAuto(whiteBalance: false, exposure: .asShot, to: [open])
        try await waitUntil { model.value(EditorModel.autoExposurePath) == .bool(false) }
        XCTAssertEqual(model.value(EditorModel.asShotExposurePath), .bool(true))
        XCTAssertEqual(model.value("prep.exposure_ev").double, 0)
    }

    /// A change to several photographs (a recipe from the contact sheet) while one of them is opened in Develop
    /// before its turn: the open photograph shows the change, rather than the edits it opened with over a sidecar
    /// changed under it, and keeps it once left and opened again.
    func testAPhotographOpenedWhileSeveralChangeShowsTheChange() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try fixture(in: dir, "first.png"), second = try fixture(in: dir, "second.png"), third = try fixture(in: dir, "third.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(first)
        let film = try XCTUnwrap(model.films.first { $0.id != model.film }?.id)
        // The third is opened once the batch has read the sidecars, before its own turn: as a photograph opened in
        // Develop while the recipe is still being written.
        _ = await model.changeEditsInBatches([second, third], title: nil) { item, base in
            if item == second { model.open(third) }
            var next = base; next.film = film; return next
        }
        XCTAssertEqual(model.sourceItem, third)
        XCTAssertEqual(model.film, film, "the open photograph shows the change")
        model.open(first)
        await store.flush()
        for photo in [second, third] {
            XCTAssertEqual(try store.read(photo: photo)?.variants.first?.edits?["film"], .string(film), photo.lastPathComponent)
        }
        model.open(third)
        XCTAssertEqual(model.film, film)
    }

    /// Two changes asked for one after the other on the same photographs, the second while the first runs: each one gets
    /// both. The one being cropped gets them once that's done, and the others don't wait for it.
    func testChangesAskedForTogetherAllReachEveryPhotograph() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let open = try fixture(in: dir, "open.png")
        let others = try (0..<70).map { try fixture(in: dir, "\($0).png") }
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(open)
        try await waitUntil { model.previewCurrent || model.error != nil }
        model.beginCrop()
        XCTAssertTrue(model.cropping)
        for path in ["prep.contrast", "prep.shadows"] {
            model.inTurn { [weak model] in
                _ = await model?.changeEditsInBatches([open] + others, title: nil) { _, base in
                    var next = base; next.params[path] = .number(12); return next
                }
            }
        }
        func value(_ photo: URL, _ path: String) -> Double? { ((try? store.read(photo: photo)) ?? nil)?.variants.first?.edits?["params"][path].double }
        try await waitUntil { others.dropLast(7).allSatisfy { value($0, "prep.contrast") == 12 } }
        XCTAssertEqual(model.value("prep.contrast").double, 0, "still being cropped")
        model.endCrop(apply: false)
        await model.applyTask?.value
        await store.flush()
        for photo in others {
            XCTAssertEqual(value(photo, "prep.contrast"), 12, photo.lastPathComponent)
            XCTAssertEqual(value(photo, "prep.shadows"), 12, photo.lastPathComponent)
        }
        XCTAssertEqual(model.value("prep.contrast").double, 12); XCTAssertEqual(model.value("prep.shadows").double, 12)

        // Stop ends them all.
        var ran = 0
        for _ in 0..<3 { model.inTurn { ran += 1; try? await Task.sleep(for: .seconds(5)) } }
        try await waitUntil { ran == 1 }
        model.stopApplying()
        await model.applyTask?.value
        XCTAssertEqual(ran, 1)
    }

    /// A photograph changed by hand between the batch's read and its turn keeps both changes.
    func testAChangeMadeSinceTheBatchReadIsKept() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try fixture(in: dir, "first.png"), second = try fixture(in: dir, "second.png"), third = try fixture(in: dir, "third.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(first)
        _ = await model.changeEditsInBatches([second, third], title: nil) { item, base in
            if item == second { model.open(third); model.set("prep.shadows", .number(30)); model.open(first) }
            var next = base; next.params["prep.contrast"] = .number(12); return next
        }
        await store.flush()
        let edits = try XCTUnwrap(store.read(photo: third)?.variants.first?.edits)
        XCTAssertEqual(edits["params"]["prep.shadows"].double, 30)
        XCTAssertEqual(edits["params"]["prep.contrast"].double, 12)
    }

    /// A photograph the change leaves as it is isn't written: on a share, that held up the ones it does change. The
    /// progress is there from the click, and gone with the last change asked for.
    func testNothingIsWrittenWhereNothingChanges() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let open = try fixture(in: dir, "open.png"), first = try fixture(in: dir, "first.png"), second = try fixture(in: dir, "second.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(open)
        _ = await model.changeEditsInBatches([first], title: nil) { _, base in var next = base; next.params["prep.contrast"] = .number(12); return next }
        await store.flush()
        let stamp = store.stamp(of: first)
        let changes = await model.changeEditsInBatches([first, second], title: nil) { _, base in var next = base; next.params["prep.contrast"] = .number(12); return next }
        XCTAssertEqual(store.stamp(of: first), stamp)
        XCTAssertEqual(Set(changes.keys), [second])
        model.showWork("Applying", 2)
        for _ in 0..<2 { model.inTurn { try? await Task.sleep(for: .milliseconds(50)) } }
        XCTAssertEqual(model.backgroundWork?.total, 2)
        await model.applyTask?.value
        XCTAssertNil(model.backgroundWork)
        XCTAssertNil(model.applyTask)
    }

    /// A photograph opened while Apply is still to come to it goes before the others, and is developed once it has it all.
    /// What's changed by hand meanwhile stays; what's asked for after that changes it again.
    func testAPhotographOpenedGoesFirst() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try fixture(in: dir, "first.png"), others = try (0..<6).map { try fixture(in: dir, "\($0).png") }, last = try fixture(in: dir, "last.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(first)
        try await waitUntil { model.previewCurrent || model.error != nil }
        let all = [first] + others + [last]
        func edits(_ contrast: Double) -> BatchEdits {
            var edits = BatchEdits()
            edits.scanPresets = [.scanColor: SectionPreset(name: "Mine", values: ["reprint.contrast": .number(contrast), "reprint.shadows": .number(contrast)])]
            edits.straighten = true
            return edits
        }
        func value(_ photo: URL, _ path: String) -> Double { model.labEdits(for: photo).state.params[path].double }
        var goes = false
        model.inTurn { while !goes, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) } }
        // Treat As, then Apply, both behind something long: they reach it in that order.
        model.declareScan(.color, of: all)
        model.labApply(edits(12), to: all)
        model.open(last)
        XCTAssertNotNil(model.applyHold, "not developed before it has them")
        goes = true
        try await waitUntil { model.applyHold == nil }
        XCTAssertTrue(model.isScan)
        XCTAssertEqual(model.value("reprint.contrast").double, 12)
        await model.applyTask?.value
        for photo in all { XCTAssertEqual(value(photo, "reprint.contrast"), 12, photo.lastPathComponent) }

        // Apply alone behind something long: the one opened doesn't wait for that.
        goes = false
        model.inTurn { while !goes, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(20)) } }
        model.labApply(edits(20), to: all)
        model.open(first)
        XCTAssertNotNil(model.applyHold)
        try await waitUntil { model.applyHold == nil }
        XCTAssertEqual(model.value("reprint.contrast").double, 20)
        XCTAssertEqual(value(others[3], "reprint.contrast"), 12, "the others are still to come")
        try await waitUntil { model.previewCurrent || model.error != nil }

        // By hand before it's reached: kept, there and once it's left, and shown at once.
        model.open(others[5])
        model.set("reprint.contrast", .number(-7))
        XCTAssertNil(model.applyHold)
        model.open(others[4])
        goes = true
        await model.applyTask?.value
        XCTAssertEqual(value(others[5], "reprint.contrast"), -7)
        XCTAssertEqual(value(others[5], "reprint.shadows"), 20)
        for photo in others.dropLast() + [first, last] { XCTAssertEqual(value(photo, "reprint.contrast"), 20, photo.lastPathComponent) }
        XCTAssertTrue(model.applyRuns.isEmpty && model.handEdits.isEmpty && model.turnItems.isEmpty)

        // Asked for since: it changes it.
        model.labApply(edits(30), to: all)
        await model.applyTask?.value
        XCTAssertEqual(value(others[5], "reprint.contrast"), 30)
        await store.flush()
    }

    /// What was changed by hand since something was asked for stays; put back as it was, it doesn't count.
    func testWhatWasChangedByHandIsKept() {
        var base = EditState()
        base.params["reprint.contrast"] = .number(1); base.params["reprint.shadows"] = .number(1)
        var hand = base, marks = HandEdits(), applied = base
        hand.params["reprint.contrast"] = .number(5); hand.film = "mine"
        marks.note(from: base, to: hand, turn: 3)
        applied = hand
        applied.params["reprint.contrast"] = .number(9); applied.params["reprint.shadows"] = .number(9); applied.film = "theirs"
        let kept = marks.kept(from: hand, in: applied, since: 3)
        XCTAssertEqual(kept.params["reprint.contrast"].double, 5); XCTAssertEqual(kept.params["reprint.shadows"].double, 9); XCTAssertEqual(kept.film, "mine")
        XCTAssertEqual(marks.kept(from: hand, in: applied, since: 4), applied, "asked for after")
        marks.note(from: hand, to: base, turn: 3)
        XCTAssertEqual(marks.kept(from: base, in: applied, since: 3), applied, "undone")
    }

    /// Reset while a change is still under way: that change leaves the photograph alone from then on. One asked for after
    /// the reset reaches it.
    func testAResetEndsWhatWasAskedForBefore() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let open = try fixture(in: dir, "open.png"), other = try fixture(in: dir, "other.png"), kept = try fixture(in: dir, "kept.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(open)
        try await waitUntil { model.previewCurrent || model.error != nil }
        func ask(_ path: String) {
            model.inTurn { [weak model] in
                try? await Task.sleep(for: .milliseconds(100))
                _ = await model?.changeEditsInBatches([other, kept], title: nil) { _, base in var next = base; next.params[path] = .number(12); return next }
            }
        }
        ask("prep.contrast")
        model.resetEdits(of: [other])
        ask("prep.shadows")
        await model.applyTask?.value
        XCTAssertEqual(model.labEdits(for: other).state.params["prep.contrast"].double, 0)
        XCTAssertEqual(model.labEdits(for: other).state.params["prep.shadows"].double, 12)
        XCTAssertEqual(model.labEdits(for: kept).state.params["prep.contrast"].double, 12)
        XCTAssertTrue(model.resets.isEmpty)
        await store.flush()
    }

    /// Scans in a Box whose sidecars aren't all read yet are known for scans before Apply opens.
    func testApplyKnowsTheScansNotReadYet() async throws {
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let scan = try fixture(in: dir, "scan.png"), photo = try fixture(in: dir, "photo.png")
        let store = SidecarStore()
        let model = await model(store: store)
        _ = await model.changeEditsInBatches([scan], title: nil, declaring: true) { _, base in base.declared(.color, defaults: model.defaults) }
        await store.flush()
        let library = PhotoLibrary(store: SidecarStore())
        XCTAssertFalse(library.knows(scan))
        library.learn(await PhotoLibrary.read([scan, photo], store: store))
        XCTAssertEqual(library.summary(for: scan).scan, .color)
        XCTAssertTrue(library.knows(photo)); XCTAssertEqual(library.summary(for: photo).scan, .off)
        // What's learnt since stays.
        library.set(LibrarySummary(), for: scan)
        library.learn(await PhotoLibrary.read([scan], store: store))
        XCTAssertEqual(library.summary(for: scan).scan, .off)
    }

    /// Undoing a change made to several photographs takes back that change alone: what was edited on one of them since
    /// stays, whether it's the one open or not, and so does a photograph the change wasn't for.
    func testUndoingAChangeToSeveralKeepsWhatWasEditedSince() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try fixture(in: dir, "first.png"), second = try fixture(in: dir, "second.png"), third = try fixture(in: dir, "third.png")
        let store = SidecarStore()
        let model = await model(store: store)
        let undo = UndoManager(); undo.groupsByEvent = false; model.undoManager = undo
        // A slider's change, a step of its own.
        func edit(_ path: String, _ value: Double) { undo.beginUndoGrouping(); model.set(path, .number(value)); undo.endUndoGrouping() }
        model.open(first)
        edit("prep.contrast", 12)
        model.open(second)
        undo.removeAllActions()
        let changes = await model.changeEditsInBatches([first, second, third], title: nil) { item, base in
            if item == third { return nil }
            var next = base; next.params["prep.exposure_ev"] = .number(1); return next
        }
        XCTAssertEqual(Set(changes.keys), [first, second], "nothing is written beside a photograph left alone")
        undo.beginUndoGrouping(); model.registerSidecarUndo(changes, action: "Apply"); undo.endUndoGrouping()
        XCTAssertEqual(model.value("prep.exposure_ev").double, 1)
        // Edited since: the open one, not written yet, and one left.
        model.open(first)
        edit("prep.shadows", 20)
        model.open(second)
        edit("prep.shadows", 30)
        undo.removeAllActions(withTarget: model)
        undo.undo()
        XCTAssertEqual(model.value("prep.exposure_ev").double, 0)
        XCTAssertEqual(model.value("prep.shadows").double, 30, "the open photograph's own edits stay")
        // It had no edits before: it's developed as a new photograph, not with what a missing setting falls back to.
        var expected = model.plainState.params; expected["prep.shadows"] = .number(30)
        XCTAssertEqual(model.state.params, expected)
        model.open(first)
        XCTAssertEqual(model.value("prep.exposure_ev").double, 0)
        XCTAssertEqual(model.value("prep.shadows").double, 20)
        XCTAssertEqual(model.value("prep.contrast").double, 12)
        undo.removeAllActions(withTarget: model)
        undo.redo()
        XCTAssertEqual(model.value("prep.exposure_ev").double, 1)
        XCTAssertEqual(model.value("prep.shadows").double, 20)
        await store.flush()
        XCTAssertNil(try store.read(photo: third))
        model.undoManager = nil
    }

    /// A change taken out of a sidecar written to since.
    func testASidecarChangeUndone() {
        func file(_ edits: [String: JSONValue]?, _ more: [String: JSONValue] = [:], id: String = "a") -> JSONValue {
            var fields = more; fields["id"] = .string(id); fields["edits"] = edits.map(JSONValue.object)
            return .object(PhotoSidecar.newTop().merging(["variants": .array([.object(fields)])]) { $1 })
        }
        func points(_ more: [String: JSONValue] = [:]) -> [String: JSONValue] {
            ["film": .string("f"), "paper": .string("p"), "params": .object(["reprint": .object(more)])]
        }
        let black: JSONValue = .array([.number(0.1), .number(0.1), .number(0.1)])
        let edited = file(points(["warmth": .number(5)])), applied = file(points(["warmth": .number(5), "black_point": black]))
        let change = SidecarChange(before: edited, after: applied)
        XCTAssertEqual(change.undone(in: applied), edited)
        // Warmer since, and rated.
        XCTAssertEqual(change.undone(in: file(points(["warmth": .number(9), "tint": .number(2), "black_point": black]), ["rating": .number(3)])),
                       file(points(["warmth": .number(9), "tint": .number(2)]), ["rating": .number(3)]))
        // What it set, set again since: the later one stays.
        let later = file(points(["warmth": .number(5), "black_point": .array([.number(0.2)])]))
        XCTAssertEqual(change.undone(in: later), later)
        // On a photograph that had no sidecar.
        let made = SidecarChange(before: nil, after: file(points(["black_point": black])))
        XCTAssertNil(made.undone(in: made.after))
        // Edited since: its own edits, over what it was developed with before it had any.
        let plain = JSONValue.object(points(["level": .number(1)]))
        let full = SidecarChange(before: nil, after: file(points(["level": .number(1), "black_point": black])))
        XCTAssertEqual(full.undone(in: file(points(["level": .number(1), "warmth": .number(9), "black_point": black])), plain: plain),
                       file(points(["level": .number(1), "warmth": .number(9)])))
        // Reset, and edited since: what it was before comes back, but for the new edits.
        let reset = SidecarChange(before: edited, after: file(nil))
        XCTAssertEqual(reset.undone(in: file(points(["level": .number(1), "tint": .number(2)])), plain: plain), file(points(["warmth": .number(5), "tint": .number(2)])))
        // A version made, edited since, goes; the photograph's own stays with its edits.
        func both(_ first: JSONValue, _ second: JSONValue) -> JSONValue {
            var top = first; top["variants"] = .array(first["variants"].array + second["variants"].array); return top
        }
        let version = SidecarChange(before: edited, after: both(edited, file(points(), id: "b")))
        XCTAssertEqual(version.undone(in: both(applied, file(points(["tint": .number(1)]), id: "b"))), applied)
        // Two changes with an edit in between: only they are taken back.
        var changes: SidecarChanges = [:]
        let photo = URL(fileURLWithPath: "/a.tiff"), between = file(points(["warmth": .number(7), "black_point": black]))
        let white = file(points(["warmth": .number(7), "black_point": black, "white_point": black]))
        changes.note(photo, before: edited, after: applied)
        changes.note(photo, before: between, after: white)
        XCTAssertEqual(changes[photo]?.count, 2)
        XCTAssertEqual(changes[photo]?.reversed().reduce(white) { $1.undone(in: $0) }, file(points(["warmth": .number(7)])))
    }

    /// A recipe on several photographs names itself only on those it changed: one in a folder the lab can't write
    /// keeps its edits, and the film card shows no recipe on it.
    func testARecipeOnSeveralNamesOnlyThePhotographsItChanged() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder(), locked = try folder(), recipes = try folder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            for folder in [dir, locked, recipes] { try? FileManager.default.removeItem(at: folder) }
        }
        let open = try fixture(in: dir, "open.png"), other = try fixture(in: dir, "other.png"), kept = try fixture(in: locked, "kept.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let store = SidecarStore()
        let model = EditorModel(presetLibrary: PresetLibrary(folder: recipes), sidecars: store)
        addTeardownBlock { @MainActor in model.shutdown() }
        await model.start(paths: paths, restoration: Task { nil })
        model.open(open)
        let film = try XCTUnwrap(model.films.first { $0.id != model.film }?.id)
        model.chooseFilm(film)
        model.newPreset(named: "Batch")
        try await waitUntil { model.presets.contains { $0.name == "Batch" } }
        let recipe = try XCTUnwrap(model.presets.first { $0.name == "Batch" })
        model.chooseFilm(try XCTUnwrap(model.films.first { $0.id != film }?.id))

        model.labApply(recipe, to: [open, other, kept])
        try await waitUntil { model.libraryNote?.text == "Applied “Batch”" }
        await store.flush()
        XCTAssertEqual(model.film, film)
        XCTAssertEqual(model.appliedPresets[open], recipe.url)
        XCTAssertEqual(try store.read(photo: other)?.variants.first?.edits?["film"], .string(film))
        XCTAssertEqual(model.appliedPresets[other], recipe.url)
        XCTAssertNil(try store.read(photo: kept), "its folder can't be written")
        XCTAssertNil(model.appliedPresets[kept], "the film card names no recipe the photograph doesn't have")
        XCTAssertEqual(model.libraryNote?.count, 2)
    }

    /// The note counts the photographs a film or a grain changed, not those asked for: one in a folder the lab can't
    /// write keeps its edits.
    func testAFilmOrAGrainOnSeveralCountsThePhotographsItChanged() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder(), locked = try folder()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path)
            for folder in [dir, locked] { try? FileManager.default.removeItem(at: folder) }
        }
        let open = try fixture(in: dir, "open.png"), other = try fixture(in: dir, "other.png"), kept = try fixture(in: locked, "kept.png")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: locked.path)
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(open)
        let film = try XCTUnwrap(model.films.first { $0.id != model.film })
        model.labApplyFilm(film.id, to: [open, other, kept])
        try await waitUntil { model.libraryNote?.text == "Loaded “\(film.name)”" }
        XCTAssertEqual(model.libraryNote?.count, 2)

        let path = try XCTUnwrap(PresetSection.grain.paths.first)
        let grain = SectionPreset(name: "Mine", values: [path: model.value(path)])
        model.labApplySection(grain, .grain, to: [open, other, kept])
        try await waitUntil { model.libraryNote?.text == "Applied “Mine”" }
        XCTAssertEqual(model.libraryNote?.count, 2)

        model.labAuto(whiteBalance: false, exposure: .auto, to: [open, other, kept])
        try await waitUntil { model.libraryNote?.text == LabExposure.auto.action }
        XCTAssertEqual(model.libraryNote?.count, 2)
        await store.flush()
        XCTAssertNil(try store.read(photo: kept))
    }

    /// Edits whose Dodge & Burn holds a point cut short open and develop, without it.
    func testAPhotographWithADamagedStrokeOpensAndDevelops() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try fixture(in: dir, "a.png")
        try Data("""
        {"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "v1", "edits": {"film": "kodak_gold_200", "paper": "kodak_portra_endura", "params": {"dodge_burn": {"masks": [
        {"kind": "hand", "stops": 1, "radius": 0.05, "strokes": [[[0.2, 0.2], [0.6], [0.7, 0.7]]]}]}}}}]}
        """.utf8).write(to: PhotoSidecar.url(for: photo))
        let model = await model(store: SidecarStore())
        model.open(photo)
        XCTAssertEqual(model.masks.first?.strokes, [[[0.2, 0.2], [0.7, 0.7]]])
        try await waitUntil { model.previewCurrent || model.error != nil }
        XCTAssertNil(model.error)
    }

    /// A photograph on a disk slow to answer: the window never waits for its edits, and it opens with them once
    /// they're read. The disk this copy of the lab is on plays the slow one.
    func testAPhotographOnASlowDiskOpensWithItsEditsWithoutHoldingTheWindow() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        guard let volume = VolumeReach.volume(of: root.path) else { throw XCTSkip("Not on a disk under /Volumes") }
        preferences(match: false)
        let dir = root.appendingPathComponent("target/slow-disk-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fast = try folder()
        defer { for folder in [dir, fast] { try? FileManager.default.removeItem(at: folder) } }
        let first = try fixture(in: fast, "first.png"), photo = try fixture(in: dir, "a.png")
        try Data(#"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "v1", "edits": {"film": "kodak_portra_400", "paper": "kodak_portra_endura"}}]}"#.utf8)
            .write(to: PhotoSidecar.url(for: photo))
        let model = await model(store: SidecarStore())
        model.open(first)
        setenv("QLICK_SLOW_VOLUME", volume, 1); setenv("QLICK_SLOW_SECONDS", "2", 1)
        defer { unsetenv("QLICK_SLOW_VOLUME"); unsetenv("QLICK_SLOW_SECONDS") }
        let start = Date()
        model.open(photo)
        XCTAssertLessThan(Date().timeIntervalSince(start), 1.9, "the window waits a moment at most")
        XCTAssertEqual(model.sourceItem, first, "the one open stays meanwhile")
        XCTAssertEqual(model.opening?.item, photo)
        try await waitUntil { model.sourceItem == photo }
        XCTAssertEqual(model.film, "kodak_portra_400", "never opened without its edits")
        XCTAssertNil(model.opening)
    }

    func testEachPhotographKeepsItsOwnEdits() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try fixture(in: dir, "first.png"), second = try fixture(in: dir, "second.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(first)
        model.chooseFilm("kodak_portra_400")
        model.set("prep.highlights", .number(-80))
        model.set("io.rotate_cw", .number(1))
        model.border(\.enabled).wrappedValue = true
        // Switching photographs writes the first one's edits.
        model.open(second)
        await store.flush()
        let saved = try XCTUnwrap(try store.read(photo: first))
        XCTAssertEqual(saved.variants.count, 1)
        XCTAssertEqual(saved.variants[0].edits?["film"], .string("kodak_portra_400"))
        XCTAssertEqual(saved.variants[0].edits?["params.prep.highlights"], .number(-80))
        XCTAssertEqual(saved.variants[0].edits?["border.enabled"], .bool(true))
        // A photograph without a sidecar has the default film, not the last one or its edits.
        XCTAssertEqual(model.film, "kodak_gold_200")
        XCTAssertEqual(model.value("prep.highlights"), model.defaultValue("prep.highlights"))
        XCTAssertEqual(model.imageRotation, 0)
        XCTAssertFalse(model.border.enabled)
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: second).path), "opening isn't editing")
        // Its own edits, then back to the first: each has its own.
        model.chooseFilm("kodak_gold_200")
        model.set("prep.shadows", .number(30))
        model.open(first)
        XCTAssertEqual(model.film, "kodak_portra_400")
        XCTAssertEqual(model.value("prep.highlights"), .number(-80))
        XCTAssertEqual(model.value("prep.shadows"), model.defaultValue("prep.shadows"))
        XCTAssertEqual(model.imageRotation, 1)
        XCTAssertTrue(model.border.enabled)
        model.open(second)
        XCTAssertEqual(model.film, "kodak_gold_200")
        XCTAssertEqual(model.value("prep.shadows"), .number(30))
        try await waitUntil { model.previewCurrent || model.error != nil }
        XCTAssertNil(model.error)
    }

    /// Settings › New photographs: a photograph without edits opens with the
    /// default film and paper, not the last photograph's, and the open one
    /// follows a new default until it's edited. An edited photograph keeps its
    /// film and paper whatever the default becomes, even one it shared with
    /// the old default: its sidecar always names them.
    func testNewPhotographsOpenWithTheDefaultFilmAndPaper() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let first = try fixture(in: dir, "first.png"), second = try fixture(in: dir, "second.png"), third = try fixture(in: dir, "third.png")
        let store = SidecarStore()
        let model = await model(store: store)
        let table = try SidecarDefaults.load(version: SidecarDefaults.latest, data: data)
        XCTAssertEqual([model.newPhotoFilm, model.newPhotoPaper], [table.film, table.paper])

        // first: edited, on the default film.
        model.open(first)
        XCTAssertEqual([model.film, model.paper], [table.film, table.paper])
        model.set("prep.contrast", .number(20))
        // second: edited, on another film.
        model.open(second)
        model.chooseFilm("kodak_ektar_100")
        model.set("prep.contrast", .number(10))
        // third: never edited. Not the last photograph's film.
        model.open(third)
        XCTAssertEqual([model.film, model.paper], [table.film, table.paper])

        // A new default reaches the open, unedited photograph, as no edit.
        let undo = UndoManager(); undo.groupsByEvent = false; model.undoManager = undo
        undo.beginUndoGrouping()
        model.setNewPhotoPaper("kodak_supra_endura")
        model.setNewPhotoFilm("kodak_portra_400")
        undo.endUndoGrouping()
        XCTAssertEqual([model.newPhotoFilm, model.newPhotoPaper], ["kodak_portra_400", "kodak_portra_endura"], "the film brings its own paper")
        XCTAssertEqual(UserDefaults.standard.string(forKey: EditorModel.newPhotoFilmKey), "kodak_portra_400")
        XCTAssertEqual([model.film, model.paper], ["kodak_portra_400", "kodak_portra_endura"])
        if undo.canUndo { undo.undo() }
        XCTAssertEqual(model.film, "kodak_portra_400", "not an undo step")
        model.undoManager = nil
        model.setNewPhotoPaper("kodak_supra_endura")
        XCTAssertEqual([model.film, model.paper], ["kodak_portra_400", "kodak_supra_endura"])
        await model.flushSidecars()
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: third).path), "following the default isn't editing")

        // Edited photographs keep theirs, open or not.
        model.open(first)
        XCTAssertEqual([model.film, model.paper], [table.film, table.paper])
        XCTAssertEqual(model.value("prep.contrast"), .number(20))
        model.setNewPhotoFilm("kodak_gold_200")
        model.setNewPhotoFilm("kodak_portra_400")
        XCTAssertEqual(model.film, table.film, "an edited photograph doesn't follow")
        model.open(second)
        XCTAssertEqual(model.film, "kodak_ektar_100")
        await store.flush()
        XCTAssertEqual(try store.read(photo: first)?.variants.first?.edits?["film"], .string(table.film))
        XCTAssertEqual(try store.read(photo: first)?.variants.first?.edits?["paper"], .string(table.paper))

        // Reset Edits: as never edited, with the default.
        model.resetEdits(of: [second])
        XCTAssertEqual([model.film, model.paper], ["kodak_portra_400", "kodak_portra_endura"])
        // A default this version lacks falls back to the table's.
        UserDefaults.standard.set("dyeworks_imaginary", forKey: EditorModel.newPhotoFilmKey)
        let other = await self.model(store: SidecarStore())
        try await waitUntil { !other.films.isEmpty }
        XCTAssertEqual(other.newPhotoFilm, table.film)
    }

    func testEditsAreWrittenASecondAfterTheLastOneAndRemovedWhenUndone() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try fixture(in: dir, "photo.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(photo)
        let undo = UndoManager(); undo.groupsByEvent = false; model.undoManager = undo
        undo.beginUndoGrouping()
        model.set("prep.contrast", .number(25))
        undo.endUndoGrouping()
        let file = PhotoSidecar.url(for: photo)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "not before a second has passed")
        try await waitUntil { FileManager.default.fileExists(atPath: file.path) }
        XCTAssertEqual(try store.read(photo: photo)?.variants.first?.edits?["params.prep.contrast"], .number(25))
        undo.undo()
        try await waitUntil { !FileManager.default.fileExists(atPath: file.path) }
        model.undoManager = nil
    }

    /// The film card's recipe can be taken off: Recipe › None develops the photograph as a new one (its framing
    /// kept), Reset Edits forgets the recipe with the edits, and undo brings the recipe back each time.
    func testRemovingOrResettingARecipeForgetsItAndUndoBringsItBack() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try fixture(in: dir, "photo.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(photo)
        let undo = UndoManager(); undo.groupsByEvent = false; model.undoManager = undo
        defer { model.undoManager = nil }
        let recipe = dir.appendingPathComponent("Portra.qrecipe")
        func step(_ change: () -> Void) { undo.beginUndoGrouping(); change(); undo.endUndoGrouping() }
        func expectStoredRecipe(_ expected: JSONValue, line: UInt = #line) async throws {
            await store.flush()
            let stored = try XCTUnwrap(store.read(photo: photo)).raw["variants"].array.first?["recipe"] ?? .null
            XCTAssertEqual(stored, expected, line: line)
        }

        // A recipe's look, noted as a recipe applied is, and a rotation of the photograph's own.
        step {
            model.chooseFilm("kodak_portra_400")
            model.set("prep.contrast", .number(25))
            model.set("io.rotate_cw", .number(1))
            model.notePresetApplied(recipe)
        }
        XCTAssertEqual(model.appliedPreset, recipe)
        await model.flushSidecars()
        try await expectStoredRecipe(.string("Portra"))

        // None: the lab's own development, the rotation kept, no recipe named.
        step { model.removeRecipe() }
        XCTAssertNil(model.appliedPreset)
        XCTAssertEqual(model.film, model.newPhotoFilm)
        XCTAssertEqual(model.value("prep.contrast"), model.defaultValue("prep.contrast"))
        XCTAssertEqual(model.value("io.rotate_cw"), .number(1))
        try await expectStoredRecipe(.null)
        undo.undo()
        XCTAssertEqual(model.appliedPreset, recipe)
        XCTAssertEqual(model.film, "kodak_portra_400")
        XCTAssertEqual(model.value("prep.contrast"), .number(25))
        try await expectStoredRecipe(.string("Portra"))

        // Reset Edits forgets it too; undo puts the file back as it was, recipe included.
        step { model.resetEdits(of: [photo]) }
        XCTAssertNil(model.appliedPreset)
        await model.flushSidecars()
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path), "as never edited")
        undo.undo()
        try await expectStoredRecipe(.string("Portra"))
        XCTAssertEqual(model.value("prep.contrast"), .number(25))
    }

    /// The automatic brightness match is no edit: opening a photograph and
    /// letting it solve writes nothing. Once the photograph has a sidecar,
    /// the solved exposure is stored, so opening it again doesn't solve.
    func testTheMatchAloneWritesNothingAndIsStoredOnceEdited() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: true)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try fixture(in: dir, "photo.png"), other = try fixture(in: dir, "other.png")
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(photo)
        try await waitUntil { model.error != nil || model.previewCurrent && !model.brightnessMatchPending && !model.matchingBrightness }
        XCTAssertNil(model.error)
        let ev = try XCTUnwrap(model.state.brightnessMatch?.ev)
        await model.flushSidecars()
        XCTAssertFalse(FileManager.default.fileExists(atPath: PhotoSidecar.url(for: photo).path))
        model.set("prep.saturation", .number(10))
        model.open(other)
        await store.flush()
        let stored = try XCTUnwrap(try store.read(photo: photo)?.variants.first?.edits)
        XCTAssertEqual(stored["brightnessMatch.ev"], .number(ev))
        XCTAssertNil(stored["brightnessMatch"].object?["solved"])
        model.open(photo)
        XCTAssertFalse(model.brightnessMatchPending, "a stored match isn't solved again")
        XCTAssertEqual(model.state.brightnessMatch?.ev, ev)
        XCTAssertEqual(model.value("prep.saturation"), .number(10))
    }

    func testAFilmThisVersionLacksFallsBackAndIsKept() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try fixture(in: dir, "photo.png"), other = try fixture(in: dir, "other.png")
        try Data(#"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "d1", "edits": {"film": "dyeworks_imaginary", "paper": "kodak_portra_endura", "params": {"prep": {"lift": 5}}}}]}"#.utf8)
            .write(to: PhotoSidecar.url(for: photo))
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(photo)
        XCTAssertNotNil(model.error)
        model.error = nil
        XCTAssertEqual(model.film, "kodak_gold_200")
        XCTAssertEqual(model.value("prep.lift"), .number(5))
        model.set("prep.lift", .number(6))
        model.open(other)
        await store.flush()
        let edits = try XCTUnwrap(try store.read(photo: photo)?.variants.first?.edits)
        XCTAssertEqual(edits["film"], .string("dyeworks_imaginary"), "the saved film stays until another is picked")
        XCTAssertEqual(edits["params.prep.lift"], .number(6))
    }

    /// Import › Recipe: without a recipe, the film chosen at import develops the photograph (its paper with it),
    /// and Auto Exposure applies the scene meter; nothing chosen, nothing is written. A recipe's film wins.
    func testTheImportDevelopsWithItsFilmOrTheRecipes() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = try fixture(in: dir, "plain.png"), filmed = try fixture(in: dir, "filmed.png"), recipe = try fixture(in: dir, "recipe.png")
        let store = SidecarStore()
        let model = await model(store: store)
        let table = try SidecarDefaults.load(version: 1, data: data)
        func state(_ photo: URL) throws -> EditState? {
            try store.read(photo: photo)?.variants.first?.edits.map { try PhotoSidecar.decodeEdits($0, table: table).state }
        }

        XCTAssertFalse(model.labImportDevelops(plain, recipe: nil, develop: ImportDevelop()), "nothing chosen: as shot, undeveloped")
        XCTAssertTrue(model.labWriteImported(plain, marks: ImportMarks(), recipe: nil, develop: nil))

        let develop = ImportDevelop(film: "kodak_portra_400", autoExposure: true)
        XCTAssertTrue(model.labImportDevelops(filmed, recipe: nil, develop: develop))
        XCTAssertTrue(model.labWriteImported(filmed, marks: ImportMarks(), recipe: nil, develop: develop))
        var given = model.plainState
        given.film = "kodak_ektar_100"
        XCTAssertTrue(model.labWriteImported(recipe, marks: ImportMarks(recipe: "Ektar"), recipe: given, develop: develop))
        await store.flush()

        // Read for a batch off the main thread, as the import does: the same answers as one at a time.
        let arrived = await model.labArrivedDeveloped([plain, filmed], develops: develop.any)
        XCTAssertEqual(arrived, [plain: false, filmed: true])
        XCTAssertEqual(model.labImportDevelops(filmed, recipe: nil, develop: develop, arrivedDeveloped: arrived[filmed]),
                       model.labImportDevelops(filmed, recipe: nil, develop: develop))
        let none = await model.labArrivedDeveloped([plain], develops: ImportDevelop().any)
        XCTAssertEqual(none, [:], "nothing chosen, nothing read")

        XCTAssertNil(try state(plain))
        let film = try XCTUnwrap(try state(filmed))
        XCTAssertEqual(film.film, "kodak_portra_400")
        XCTAssertEqual(film.paper, model.labImportState(film: "kodak_portra_400").paper)
        XCTAssertEqual(film.params[EditorModel.autoExposurePath], .bool(true))
        XCTAssertEqual(film.params[EditorModel.meteringPath], .string(EditorModel.autoMetering))
        XCTAssertEqual(film.params[EditorModel.asShotExposurePath], .bool(true))
        let recipes = try XCTUnwrap(try state(recipe))
        XCTAssertEqual(recipes.film, "kodak_ektar_100", "the recipe's film wins")
        XCTAssertEqual(recipes.params[EditorModel.autoExposurePath], .bool(true))
        // Developed already (QLab's development beside it): kept, unless a recipe is given.
        XCTAssertFalse(model.labImportDevelops(filmed, recipe: nil, develop: develop))
        XCTAssertTrue(model.labImportDevelops(filmed, recipe: given, develop: develop))
        // A film this version lacks: the film new photographs open with.
        XCTAssertEqual(model.labImportState(film: "no_such_film").film, model.newPhotoFilm)
    }

    func testANewerSidecarOpensWithTheDefaultsAndIsLeftAlone() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try fixture(in: dir, "photo.png"), other = try fixture(in: dir, "other.png")
        let future = try Data(contentsOf: root.appendingPathComponent("macos/Tests/Fixtures/sidecars/newer-schema.qlick"))
        try future.write(to: PhotoSidecar.url(for: photo))
        let store = SidecarStore()
        let model = await model(store: store)
        model.open(photo)
        XCTAssertNotNil(model.error)
        model.error = nil
        model.set("prep.lift", .number(6))
        model.open(other)
        await store.flush()
        XCTAssertEqual(try Data(contentsOf: PhotoSidecar.url(for: photo)), future)
    }

    func testSidecarsOffRememberNothing() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try fixture(in: dir, "photo.png"), other = try fixture(in: dir, "other.png")
        try Data(#"{"qlick": 1, "defaultsVersion": 1, "variants": [{"id": "d1", "edits": {"film": "kodak_portra_400", "paper": "kodak_portra_endura", "params": {"prep": {"lift": 5}}}}]}"#.utf8)
            .write(to: PhotoSidecar.url(for: photo))
        let store = SidecarStore()
        let model = await model(store: store)
        model.sidecarsEnabled = false
        model.open(photo)
        XCTAssertEqual(model.value("prep.lift"), model.defaultValue("prep.lift"))
        model.set("prep.lift", .number(9))
        model.open(other)
        await model.flushSidecars()
        XCTAssertEqual(try store.read(photo: photo)?.variants.first?.edits?["params.prep.lift"], .number(5), "existing sidecars stay untouched")
        // Back on, they are used again.
        model.sidecarsEnabled = true
        model.open(photo)
        XCTAssertEqual(model.value("prep.lift"), .number(5))
    }

    /// A session saved by an earlier version holds the last photograph's
    /// edits: they restore as before and move to its sidecar once launch is
    /// over; the session is saved without them from then on.
    func testASchema2SessionMovesItsEditsToTheSidecar() async throws {
        guard FileManager.default.isExecutableFile(atPath: paths.helper.path) else { throw XCTSkip("Build the release helper first") }
        preferences(match: false)
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let photo = try fixture(in: dir, "photo.png")
        let table = try SidecarDefaults.load(version: 1, data: data)
        var saved = EditState()
        saved.film = "kodak_portra_400"
        saved.params = table.params
        saved.params["prep.highlights"] = .number(-65)
        saved.crop.rect = CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8)
        let sessionFile = dir.appendingPathComponent("session.json")
        try JSONEncoder().encode(EditorSession(source: photo, state: saved, inspectorVisible: false)).write(to: sessionFile)
        let sessions = SessionStore(file: sessionFile)
        let store = SidecarStore()
        let model = EditorModel(sidecars: store)
        defer { model.shutdown() }
        let lookup = SidecarLookup(store: store, data: data)
        await model.start(paths: paths, restoration: Task { try await sessions.load(sidecars: lookup) })
        XCTAssertEqual(model.value("prep.highlights"), .number(-65))
        XCTAssertFalse(model.inspectorVisible)
        await store.flush()
        let edits = try XCTUnwrap(try store.read(photo: photo)?.variants.first?.edits)
        XCTAssertEqual(edits["film"], .string("kodak_portra_400"))
        XCTAssertEqual(edits["params.prep.highlights"], .number(-65))
        XCTAssertEqual(edits["crop.rect"], .array([.array([.number(0.1), .number(0.1)]), .array([.number(0.8), .number(0.8)])]))
        try await sessions.save(try XCTUnwrap(model.session))
        let text = try String(contentsOf: sessionFile, encoding: .utf8)
        XCTAssertFalse(text.contains("highlights"))
        // The next launch reads the edits from the sidecar, with the session.
        let next = try XCTUnwrap(try sessions.read(sidecars: lookup))
        XCTAssertEqual(next.schema, 3)
        XCTAssertNil(next.state)
        XCTAssertEqual(next.sidecar?.edits?.state.params["prep.highlights"], .number(-65))
        let relaunched = EditorModel(sidecars: store)
        defer { relaunched.shutdown() }
        await relaunched.start(paths: paths, restoration: Task { next })
        XCTAssertEqual(relaunched.source?.resolvingSymlinksInPath(), photo.resolvingSymlinksInPath())
        XCTAssertEqual(relaunched.value("prep.highlights"), .number(-65))
        XCTAssertEqual(relaunched.crop.rect, saved.crop.rect)
        XCTAssertFalse(relaunched.inspectorVisible)
    }
}

private extension JSONValue {
    /// The object without the value at `path` (dotted keys).
    func removing(_ path: String) -> JSONValue {
        let keys = path.split(separator: ".").map(String.init)
        guard case .object(var object) = self, let first = keys.first else { return self }
        if keys.count == 1 { object[first] = nil } else if let child = object[first] { object[first] = child.removing(keys.dropFirst().joined(separator: ".")) }
        return .object(object)
    }
}
