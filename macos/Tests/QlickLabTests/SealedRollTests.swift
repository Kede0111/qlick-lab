import XCTest
@testable import QlickLab

/// A sealed Roll keeps its photographs out of every listing until it's developed; the catalogue alone knows, nothing on
/// the disk changes, and no undo of an older gesture seals it again.
@MainActor final class SealedRollTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-sealed-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        PhotoFolder.excluded = []
        try? FileManager.default.removeItem(at: root)
    }

    private var catalogue: URL { root.appendingPathComponent("catalogue.qlicklab", isDirectory: true) }

    private func photos(_ names: [String]) throws -> URL {
        let url = root.appendingPathComponent("photos", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for name in names { try Data("photograph \(name)".utf8).write(to: url.appendingPathComponent(name)) }
        return url
    }

    private func listed(_ folder: URL) throws -> [String] { try PhotoFolder.listing(in: folder).photos.map(\.name) }

    private func sealed() throws -> (store: ProjectStore, folder: URL, box: LabBox, roll: BoxRoll) {
        let folder = try photos(["A1.jpg", "A2.jpg", "A3.jpg"])
        let store = ProjectStore(directory: catalogue)
        let archive = store.create(named: "Leica")
        store.addRolls([folder], to: archive.id)
        let box = try XCTUnwrap(store.createBox(named: "Spain"))
        let roll = try XCTUnwrap(store.createRoll(named: "Day 1", in: box.id, frames: ["A1.jpg", "A2.jpg"].map(folder.appendingPathComponent)))
        store.setSealed(true, roll: roll.id, in: box.id)
        return (store, folder, box, roll)
    }

    func testItsPhotographsAreListedNowhereUntilItIsDeveloped() throws {
        let (store, folder, box, roll) = try sealed()
        let a1 = folder.appendingPathComponent("A1.jpg"), holder = Holder.roll(roll.id, box: box.id)
        XCTAssertTrue(store.isSealed(holder))
        XCTAssertTrue(store.isSealed(a1))
        XCTAssertTrue(store.isSealed(a1.variant("x2")), "a duplicate stands for its photograph")
        XCTAssertFalse(store.holds(a1))
        XCTAssertEqual(try listed(folder), ["A3.jpg"])
        XCTAssertEqual(ProjectStore.stats(of: folder, store: nil).total, 1)
        XCTAssertEqual(FolderTrees.read(folder)?.total, 1)
        XCTAssertEqual(store.frames(of: holder).count, 2, "the Roll keeps them")
        XCTAssertEqual(store.leader(store.frames(of: holder)), [], "and never shows them")
        XCTAssertTrue(store.removed.isEmpty)

        // Kept in the catalogue.
        PhotoFolder.excluded = []
        let again = ProjectStore(directory: catalogue)
        XCTAssertEqual(again.sealed, store.sealed)
        XCTAssertEqual(try listed(folder), ["A3.jpg"])

        again.setDeveloped(roll: roll.id, in: box.id)
        XCTAssertFalse(again.isSealed(holder))
        XCTAssertNotNil(again.boxRoll(roll.id, in: box.id)?.roll.developedAt)
        XCTAssertEqual(try listed(folder), ["A1.jpg", "A2.jpg", "A3.jpg"])
        XCTAssertTrue(again.holds(a1))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).count, 3)
    }

    func testAPhotographInAnotherRollStaysHidden() throws {
        let (store, folder, box, _) = try sealed()
        let other = try XCTUnwrap(store.createRoll(named: "Best", in: box.id, frames: ["A1.jpg", "A3.jpg"].map(folder.appendingPathComponent)))
        let frames = store.frames(of: .roll(other.id, box: box.id))
        XCTAssertEqual(store.leader(frames).map { ($0 as NSString).lastPathComponent }, frames.map { ($0 as NSString).lastPathComponent }.filter { $0 != "A1.jpg" })
    }

    func testOpeningItWithoutDevelopingOrDeletingItShowsThemAgain() throws {
        let (store, folder, box, roll) = try sealed()
        store.setSealed(false, roll: roll.id, in: box.id)
        XCTAssertEqual(try listed(folder).count, 3)
        XCTAssertNil(store.boxRoll(roll.id, in: box.id)?.roll.developedAt)
        store.setSealed(true, roll: roll.id, in: box.id)
        XCTAssertEqual(try listed(folder).count, 1)
        store.deleteBox(box.id)
        XCTAssertTrue(store.sealed.isEmpty)
        XCTAssertEqual(try listed(folder).count, 3)
    }

    func testUndoingAnOlderGestureNeverSealsADevelopedRoll() {
        let sealed = BoxRoll(name: "Day 1", frames: ["/a"], sealedAt: Date(timeIntervalSince1970: 10))
        var added = sealed; added.frames = ["/a", "/b"]
        var developed = added; developed.sealedAt = nil; developed.developedAt = Date(timeIntervalSince1970: 20)
        func box(_ roll: BoxRoll) -> LabBox { LabBox(id: boxID, name: "Spain", rolls: [roll]) }
        let boxID = UUID()
        let undone = ProjectStore.Snapshot.reverting(boxes: [box(developed)], from: [box(added)], to: [box(sealed)])
        XCTAssertEqual(undone.first?.rolls.first?.frames, ["/a"], "the gesture is undone")
        XCTAssertEqual(undone.first?.rolls.first?.isSealed, false, "the development isn't")
        XCTAssertNotNil(undone.first?.rolls.first?.developedAt)
        // Sealing itself is undone as any gesture.
        var open = added; open.sealedAt = nil
        XCTAssertEqual(ProjectStore.Snapshot.reverting(boxes: [box(added)], from: [box(added)], to: [box(open)]).first?.rolls.first?.isSealed, false)
    }

    func testASmartRollIsNeverSealedAndOldCataloguesOpen() throws {
        var smart = BoxRoll(name: "Portra", rules: RuleGroup())
        smart.sealedAt = Date()
        XCTAssertFalse(smart.isSealed)
        let old = try JSONSerialization.jsonObject(with: JSONEncoder().encode(BoxRoll(name: "Old", frames: ["/a"]))) as? [String: Any]
        XCTAssertNil(old?["sealedAt"], "an ordinary Roll is written as before")
        let read = try JSONDecoder().decode(BoxRoll.self, from: JSONSerialization.data(withJSONObject: XCTUnwrap(old)))
        XCTAssertFalse(read.isSealed)
    }

    // MARK: The darkroom

    func testTheWholeRollFitsOnThePaper() {
        for room in [CGSize(width: 1060, height: 620), CGSize(width: 640, height: 420), CGSize(width: 2300, height: 1200)] {
            for count in [1, 2, 7, 24, 36, 37, 120, 700] {
                let sheet = DarkroomSheet(count: count, room: room)
                XCTAssertLessThanOrEqual(sheet.shown.height, room.height + 1, "\(count) in \(room)")
                XCTAssertLessThanOrEqual(sheet.shown.width, room.width + 1)
                XCTAssertGreaterThan(sheet.layout.frame.width, 0)
                XCTAssertLessThanOrEqual(sheet.layout.picture(count - 1).maxY, sheet.size.height)
            }
        }
        XCTAssertEqual(DarkroomSheet(count: 36, room: CGSize(width: 1060, height: 700)).layout.columns, 6)
    }

    func testFramesComeUpInTurnAndSoonerWhenAgitated() {
        XCTAssertLessThanOrEqual(Darkroom.spacing(36) * 36, 14.5)
        XCTAssertLessThanOrEqual(Darkroom.spacing(1000) * 1000, 14.5)
        let start = Date(timeIntervalSince1970: 100)
        var frame = Darkroom.Frame(photo: URL(fileURLWithPath: "/a.jpg"))
        XCTAssertEqual(Darkroom.progress(frame, at: start), 0)
        frame.since = start
        XCTAssertEqual(Darkroom.progress(frame, at: start.addingTimeInterval(Darkroom.rise / 2)), 0.5, accuracy: 0.001)
        frame.gained = Darkroom.rise / 4
        XCTAssertEqual(Darkroom.progress(frame, at: start.addingTimeInterval(Darkroom.rise / 2)), 0.75, accuracy: 0.001)
        XCTAssertEqual(Darkroom.progress(frame, at: start.addingTimeInterval(60)), 1)
    }

    func testTheSpeedIsReadInTheFilmsName() {
        XCTAssertEqual(FilmProcess.speed(in: "Kodak Portra 400"), 400)
        XCTAssertEqual(FilmProcess.speed(in: "Kodak Vision3 250D"), 250)
        XCTAssertNil(FilmProcess.speed(in: "Ilford HP5 Plus"))
    }
}
