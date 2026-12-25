import XCTest
@testable import QlickLab

/// 0.4's R3: Remove from Qlick Lab is the catalogue's alone (an exclusion list, out of every Box, undoable and
/// reversible); the files never move. The dialog offers the safest first; Delete from Disk is asked again in red words.
@MainActor final class RemoveTests: XCTestCase {
    private var root: URL!

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-remove-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    override func tearDown() async throws {
        PhotoFolder.excluded = []
        try? FileManager.default.removeItem(at: root)
    }

    private var catalogue: URL { root.appendingPathComponent("catalogue.qlicklab", isDirectory: true) }

    private func photos(_ folder: String, _ names: [String]) throws -> URL {
        let url = root.appendingPathComponent("photos/\(folder)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        for name in names { try Data("photograph \(name)".utf8).write(to: url.appendingPathComponent(name)) }
        return url
    }

    /// Every file under the photographs, with its bytes and dates: what must not change.
    private func disk() throws -> [String: String] {
        let base = root.appendingPathComponent("photos")
        var files: [String: String] = [:]
        for case let path as String in FileManager.default.enumerator(atPath: base.path) ?? NSEnumerator() {
            let url = base.appendingPathComponent(path)
            let values = try url.resourceValues(forKeys: [.contentModificationDateKey, .isDirectoryKey])
            guard values.isDirectory != true else { continue }
            files[path] = "\(try Data(contentsOf: url).base64EncodedString()) \(values.contentModificationDate?.timeIntervalSince1970 ?? 0)"
        }
        return files
    }

    private func listed(_ folder: URL) throws -> [String] { try PhotoFolder.listing(in: folder).photos.map(\.name) }

    func testRemoveFromQlickLabIsTheCatalogueAloneAndComesBack() throws {
        let a = try photos("A", ["A1.jpg", "A2.jpg", "A3.jpg"])
        let deeper = try photos("A/day 2", ["B1.jpg"])
        let before = try disk()
        let store = CatalogStore(directory: catalogue)
        let made = store.create(named: "Leica")
        store.addFolders([a], to: made.id)
        let archive = try XCTUnwrap(store.archive(made.id))
        let a1 = a.appendingPathComponent("A1.jpg"), a2 = a.appendingPathComponent("A2.jpg"), b1 = deeper.appendingPathComponent("B1.jpg")
        let spain = try XCTUnwrap(store.createBox(named: "Spain", frames: [a1, a2]))
        let madrid = try XCTUnwrap(store.createBox(named: "Madrid", in: spain.id, frames: [a1]))
        let day = try XCTUnwrap(store.createRoll(named: "Day 1", in: madrid.id, frames: [a1, b1]))

        // A duplicate stands for its photograph.
        XCTAssertTrue(store.removeFromLab([a1.variant("x2"), b1]))
        XCTAssertEqual(store.removed, Set([a1, b1].map(\.standardizedFileURL.path)))
        XCTAssertEqual(try listed(a), ["A2.jpg", "A3.jpg"], "out of the listing")
        XCTAssertEqual(try listed(deeper), [])
        XCTAssertEqual(CatalogStore.stats(of: a, store: nil).total, 2, "and of the counts")
        XCTAssertEqual(FolderTrees.read(a)?.total, 2)
        XCTAssertEqual(store.frames(of: .box(spain.id)).map { ($0 as NSString).lastPathComponent }, ["A2.jpg"], "out of every Box")
        XCTAssertEqual(store.frames(of: .roll(day.id, box: madrid.id)), [])
        XCTAssertEqual(store.removed(in: archive).count, 2)
        XCTAssertEqual(try disk(), before, "nothing on the disk changed")

        // Kept in the catalogue.
        let again = CatalogStore(directory: catalogue)
        XCTAssertEqual(again.removed, store.removed)
        XCTAssertNotNil(RemovedFile.read(inCatalog: catalogue))

        // Restore from the Archive: back in the listing (Boxes are put back by Undo, below).
        store.replaceRemoved(store.removed.subtracting(store.removed(in: archive)))
        XCTAssertEqual(try listed(a), ["A1.jpg", "A2.jpg", "A3.jpg"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: RemovedFile.url(inCatalog: catalogue).path), "an empty list leaves no file")
        XCTAssertEqual(try disk(), before)
    }

    func testUndoPutsTheBoxesAndTheListingBack() throws {
        let a = try photos("A", ["A1.jpg", "A2.jpg"])
        let store = CatalogStore(directory: catalogue)
        let a1 = a.appendingPathComponent("A1.jpg")
        let box = try XCTUnwrap(store.createBox(named: "Rue", frames: [a1]))
        let snapshot = store.snapshot
        var told = 0
        store.removedChanged = { told += 1; XCTAssertEqual($0, [a1.standardizedFileURL.path]) }
        store.removeFromLab([a1])
        XCTAssertEqual(told, 1)
        XCTAssertNotEqual(store.snapshot, snapshot)
        XCTAssertEqual(try listed(a), ["A2.jpg"])
        store.restore(snapshot)
        XCTAssertEqual(told, 2)
        XCTAssertEqual(try listed(a), ["A1.jpg", "A2.jpg"])
        XCTAssertEqual(store.frames(of: .box(box.id)), [a1.standardizedFileURL.path])
        XCTAssertTrue(store.removed.isEmpty)
    }

    /// Undo takes back one gesture, not the whole catalogue as it was before it: an import made since (a Folder added
    /// to the Archive, photographs kept out by Leave in Place, filed in a Box, stacked) stays. ⌘Z in the Lab, once the
    /// photograph's own steps were spent, used to make an imported Folder vanish from its Archive this way.
    func testUndoingAGestureKeepsWhatAnImportBroughtSince() throws {
        let a = try photos("A", ["A1.jpg", "A2.jpg"]), b = try photos("B", ["B1.jpg", "B2.jpg", "B3.jpg"])
        let a1 = a.appendingPathComponent("A1.jpg"), a2 = a.appendingPathComponent("A2.jpg")
        let b1 = b.appendingPathComponent("B1.jpg"), b2 = b.appendingPathComponent("B2.jpg"), b3 = b.appendingPathComponent("B3.jpg")
        let store = CatalogStore(directory: catalogue)
        let made = store.create(named: "Leica")
        store.addFolders([a], to: made.id)
        let box = try XCTUnwrap(store.createBox(named: "Rue", frames: [a1]))

        // The gesture: the Archive renamed, a photograph removed, another put in the Box, two stacked.
        let before = store.snapshot
        store.rename(made.id, to: "M11")
        store.removeFromLab([a2])
        store.addFrames([b3], to: .box(box.id))
        store.makeStack([b2, b3])
        let after = store.snapshot

        // Then an import: a Folder joins the Archive, a photograph left unchecked is kept out, one is filed in the
        // Box, a Roll is made, a burst is stacked.
        store.addFolders([b], to: made.id)
        store.replaceRemoved(store.removed.union([b1.standardizedFileURL.path]))
        store.addFrames([b1], to: .box(box.id))
        let roll = try XCTUnwrap(store.createRoll(named: "Day 1", in: box.id, frames: [b1]))
        store.makeStack([a1, b1])
        let imported = store.snapshot

        store.revert(from: after, to: before)
        let archive = try XCTUnwrap(store.archive(made.id))
        XCTAssertEqual(archive.name, "Leica", "the gesture is undone")
        XCTAssertEqual(archive.folders.map(\.folder), [a, b].map(\.standardizedFileURL.path), "the imported Folder stays")
        XCTAssertEqual(store.removed, [b1.standardizedFileURL.path], "the photograph removed comes back, the one kept out stays out")
        XCTAssertEqual(store.frames(of: .box(box.id)).filter { !$0.hasSuffix("B1.jpg") }, [a1.standardizedFileURL.path])
        XCTAssertNotNil(store.roll(roll.id, in: box.id), "the Roll made since stays")
        XCTAssertEqual(store.stacks.map(\.frames.count), [2], "the gesture's stack goes, the burst stays")
        XCTAssertNotNil(store.stack(holding: a1.standardizedFileURL.path))
        // Kept in the catalogue as undone.
        XCTAssertEqual(CatalogStore(directory: catalogue).archive(made.id)?.folders.count, 2)

        // Redo does the gesture again, the import still there.
        store.revert(from: before, to: after)
        XCTAssertEqual(store.archive(made.id)?.name, "M11")
        XCTAssertEqual(store.archive(made.id)?.folders.count, 2)
        XCTAssertEqual(store.removed, Set([a2, b1].map(\.standardizedFileURL.path)))
        XCTAssertEqual(store.stacks.count, 2)
        XCTAssertEqual(store.snapshot, imported, "Redo gives back the catalogue as the import left it")
    }

    /// With nothing in between, Undo is what it always was: the catalogue as it was before the gesture.
    func testUndoingTheLastChangeGivesTheCatalogueBefore() throws {
        let a = try photos("A", ["A1.jpg", "A2.jpg"]), b = try photos("B", ["B1.jpg"])
        let store = CatalogStore(directory: catalogue)
        let made = store.create(named: "Leica"), other = store.create(named: "Spain")
        store.addFolders([a, b], to: made.id)
        let folder = try XCTUnwrap(store.archive(made.id)?.folders.last)
        let before = store.snapshot
        store.moveFolder(folder.id, from: made.id, to: other.id)
        store.reorderArchives([other.id, made.id])
        let box = try XCTUnwrap(store.createBox(named: "Rue", frames: [a.appendingPathComponent("A1.jpg")]))
        let after = store.snapshot
        store.revert(from: after, to: before)
        XCTAssertEqual(store.snapshot.archives.map(\.id), before.archives.map(\.id))
        XCTAssertEqual(store.archive(made.id)?.folders, before.archives.first { $0.id == made.id }?.folders)
        XCTAssertEqual(store.archive(other.id)?.folders, [])
        XCTAssertNil(store.box(box.id))
        XCTAssertEqual(store.snapshot.boxes, before.boxes)
    }

    func testANewerRemovedFileIsLeftAlone() throws {
        try FileManager.default.createDirectory(at: catalogue, withIntermediateDirectories: true)
        let newer = #"{"qlick": {"schema": 9, "photos": ["/x.jpg"]}}"#
        try Data(newer.utf8).write(to: RemovedFile.url(inCatalog: catalogue))
        let store = CatalogStore(directory: catalogue)
        XCTAssertTrue(store.removed.isEmpty)
        var said: [String] = []
        store.problem = { said.append($0) }
        XCTAssertEqual(said.count, 1, "said as the catalogue opened")
        store.replaceRemoved(["/y.jpg"])
        XCTAssertEqual(said.count, 2)
        XCTAssertEqual(try String(contentsOf: RemovedFile.url(inCatalog: catalogue), encoding: .utf8), newer)
        XCTAssertTrue(store.removed.isEmpty, "not written, so not taken")
    }

    func testTheDialogOffersTheSafestFirst() {
        let plain = RemoveQuestion(photographs: 12, name: nil, holder: nil)
        XCTAssertEqual(plain.alert.title, "Remove 12 photographs?")
        XCTAssertEqual(plain.alert.buttons.map(\.title), ["Remove from Qlick Lab", "Delete from Disk…", "Cancel"])
        XCTAssertEqual(plain.choices, [.lab, .disk, .cancel])
        XCTAssertEqual(plain.alert.defaultIndex, 0)
        XCTAssertEqual(plain.alert.cancelIndex, 2)
        XCTAssertEqual(plain.alert.buttons[1].role, .destructive)
        XCTAssertTrue(plain.alert.choosing)

        let inBox = RemoveQuestion(photographs: 1, name: "L1004394.DNG", holder: ("Madrid", true), rejected: true)
        XCTAssertEqual(inBox.alert.title, "Remove the rejected photograph “L1004394.DNG”?")
        XCTAssertEqual(inBox.choices, [.holder, .lab, .disk, .cancel])
        XCTAssertEqual(inBox.alert.buttons[0].title, "Remove from “Madrid”")
        XCTAssertEqual(inBox.alert.buttons[0].detail, "Out of this Roll only. It stays in its Archive and in other Boxes.")
        XCTAssertEqual(inBox.choice(0), .holder)
        XCTAssertEqual(inBox.choice(9), .cancel)

        let copies = RemoveQuestion(photographs: 2, name: nil, duplicatesOnly: 2, holder: ("Rue", false))
        XCTAssertEqual(copies.choices, [.duplicates, .cancel], "a duplicate never takes its photograph with it")

        let confirm = RemoveQuestion.diskConfirmation(files: 12, duplicates: 0, following: 1, name: nil)
        XCTAssertEqual(confirm.title, "Delete 12 photographs from the disk?")
        XCTAssertEqual(confirm.warning, "This deletes 12 photographs from the disk. They go to the Trash.")
        XCTAssertEqual(confirm.buttons.map(\.title), ["Cancel", "Delete from Disk"])
        XCTAssertEqual(confirm.defaultIndex, 0, "Return is Cancel")
        XCTAssertEqual(confirm.cancelIndex, 0)
        XCTAssertFalse(confirm.choosing)
    }
}
