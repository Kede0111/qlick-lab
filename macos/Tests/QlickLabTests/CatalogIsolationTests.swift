import AppKit
import XCTest
@testable import QlickLab

/// One catalogue at a time: opening another, or closing it (File › Catalog › Close), leaves nothing of the one before
/// on screen or in memory; removing an Archive closes what was open of it; a photograph is reopened at launch only in
/// the catalogue it was open in.
@MainActor final class CatalogIsolationTests: XCTestCase {
    private var root: URL!
    private var savedDefaults: [String: Any?] = [:]
    private let keys = ["qlick.catalog", "qlick.recentCatalogs"]

    override func setUp() async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-catalogs-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        for key in keys { savedDefaults[key] = UserDefaults.standard.object(forKey: key) }
    }

    override func tearDown() async throws {
        for key in keys {
            if let value = savedDefaults[key] ?? nil { UserDefaults.standard.set(value, forKey: key) } else { UserDefaults.standard.removeObject(forKey: key) }
        }
        PhotoFolder.excluded = []
        EditorSession.unnamedNeedCatalog = false
        EditorModel.forceListingLater = nil
        try? FileManager.default.removeItem(at: root)
    }

    private func waitUntil(_ message: String = "", _ predicate: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while !predicate() && Date() < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(predicate(), message)
    }

    private func catalogue(_ name: String) -> URL { root.appendingPathComponent("\(name).qlicklab", isDirectory: true) }

    private func photos(_ folder: String, count: Int) throws -> [URL] {
        let url = root.appendingPathComponent("photos/\(folder)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return try (1...count).map { index in
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 12, pixelsHigh: 8, bitsPerSample: 8, samplesPerPixel: 3,
                                                        hasAlpha: false, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 36, bitsPerPixel: 24))
            let file = url.appendingPathComponent(String(format: "F%04d.png", index))
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
            return file
        }
    }

    func testTheStoreForgetsTheCatalogueBefore() throws {
        let frames = try photos("A", count: 3)
        let store = ProjectStore(directory: catalogue("One"))
        let archive = store.create(named: "Leica")
        store.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)
        _ = try XCTUnwrap(store.createBox(named: "Spain", frames: [frames[0]]))
        store.removeFromLab([frames[2]])
        XCTAssertTrue(store.holds(frames[0]))
        XCTAssertFalse(store.holds(frames[2]), "removed from the lab: not its own")

        store.open(directory: catalogue("Two"))
        XCTAssertTrue(store.projects.isEmpty)
        XCTAssertTrue(store.boxes.isEmpty)
        XCTAssertTrue(store.removed.isEmpty)
        XCTAssertTrue(PhotoFolder.excluded.isEmpty, "the other catalogue's removed photographs aren't left out here")
        XCTAssertFalse(store.holds(frames[0]))

        store.close()
        XCTAssertFalse(store.isOpen)
        XCTAssertEqual(store.directory, ProjectStore.noCatalogDirectory)
        XCTAssertFalse(store.holds(frames[0]))

        store.open(directory: catalogue("One"))
        XCTAssertTrue(store.isOpen)
        XCTAssertEqual(store.projects.map(\.name), ["Leica"], "back as it was: nothing of it was lost")
        XCTAssertEqual(store.boxes.map(\.name), ["Spain"])
        XCTAssertTrue(store.holds(frames[0]))
    }

    func testOpeningAnotherCatalogueClosesEverythingOfTheFirst() throws {
        let frames = try photos("A", count: 3)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        lab.projects.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)
        lab.open(.all)
        let list = try XCTUnwrap(model.libraryRoot)
        XCTAssertTrue(PhotoFolder.isList(list))
        XCTAssertEqual(model.source?.lastPathComponent, "F0001.png")
        lab.loupe = frames[1]
        lab.copiedPhotos = [frames[2]]
        XCTAssertTrue(lab.places.count > 0)

        lab.openCatalog(catalogue("Two"))
        XCTAssertEqual(lab.catalogName, "Two")
        XCTAssertTrue(lab.projects.projects.isEmpty)
        XCTAssertNil(model.source, "the first catalogue's photograph closed")
        XCTAssertNil(model.libraryRoot, "and its contact sheet")
        XCTAssertTrue(model.library.files.isEmpty)
        XCTAssertFalse(PhotoFolder.isList(list), "its lists forgotten")
        XCTAssertNil(lab.loupe)
        XCTAssertTrue(lab.copiedPhotos.isEmpty)
        XCTAssertFalse(lab.canGoBack, "Back can't lead into the other catalogue")
        XCTAssertEqual(lab.workspace, .library)

        // Its All Photographs is its own: empty, it doesn't open.
        lab.open(.all)
        XCTAssertNil(model.source)

        // Back in the first, everything is there again.
        lab.openCatalog(catalogue("One"))
        XCTAssertEqual(lab.projects.projects.map(\.name), ["Leica"])
    }

    func testClosingTheCatalogueLeavesTheLabEmpty() throws {
        let frames = try photos("A", count: 2)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        lab.projects.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)
        lab.open(.archive(archive.id))
        XCTAssertNotNil(model.source)

        lab.closeCatalog()
        XCTAssertFalse(lab.projects.isOpen)
        XCTAssertEqual(lab.catalogName, "No Catalog")
        XCTAssertNil(model.source)
        XCTAssertNil(model.libraryRoot)
        XCTAssertTrue(lab.projects.projects.isEmpty)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "qlick.catalog"), catalogue("One").labStandardized.path,
                       "the next launch opens the last catalogue open")

        lab.openCatalog(catalogue("One"))
        XCTAssertTrue(lab.projects.isOpen)
        XCTAssertEqual(lab.projects.projects.map(\.name), ["Leica"])
    }

    func testRemovingTheLastArchiveClosesAllPhotographs() throws {
        let frames = try photos("A", count: 3)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        lab.projects.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)
        lab.open(.all)
        XCTAssertNotNil(model.libraryRoot)

        let project = try XCTUnwrap(lab.projects.archive(archive.id))
        lab.projects.remove(archive.id)
        lab.closeWhatLeftTheCatalog(gone: project.rolls.map { URL(fileURLWithPath: $0.folder, isDirectory: true) })
        XCTAssertNil(model.libraryRoot, "All Photographs holds nothing now: it closes")
        XCTAssertNil(model.source)
    }

    func testRemovingAnArchiveClosesItsFolderButNotAFolderOpenedFromTheDisk() throws {
        let frames = try photos("A", count: 2)
        let other = try photos("Elsewhere", count: 2)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        let folder = frames[0].deletingLastPathComponent()
        lab.projects.addRolls([folder], to: archive.id)

        lab.open(folder: other[0].deletingLastPathComponent())
        XCTAssertNotNil(model.source)
        let project = try XCTUnwrap(lab.projects.archive(archive.id))
        lab.projects.remove(archive.id)
        lab.closeWhatLeftTheCatalog(gone: project.rolls.map { URL(fileURLWithPath: $0.folder, isDirectory: true) })
        XCTAssertEqual(model.source?.lastPathComponent, "F0001.png", "a folder opened by hand, not the Archive's, stays")

        let again = lab.projects.create(named: "Leica")
        lab.projects.addRolls([folder], to: again.id)
        lab.open(folder: folder)
        XCTAssertEqual(model.source?.deletingLastPathComponent().labStandardized.path, folder.labStandardized.path)
        let removed = try XCTUnwrap(lab.projects.archive(again.id))
        lab.projects.remove(again.id)
        lab.closeWhatLeftTheCatalog(gone: removed.rolls.map { URL(fileURLWithPath: $0.folder, isDirectory: true) })
        XCTAssertNil(model.source, "the removed Archive's folder closes")
    }

    func testRemovingAFolderFromItsArchiveTakesItOffTheContactSheet() async throws {
        let first = try photos("A", count: 2)
        let second = try photos("B", count: 3)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        let folderA = first[0].deletingLastPathComponent(), folderB = second[0].deletingLastPathComponent()
        lab.projects.addRolls([folderA, folderB], to: archive.id)

        // The Archive's sheet: listed again without the Folder.
        lab.open(.archive(archive.id))
        let list = try XCTUnwrap(model.libraryRoot ?? model.library.directory)
        let watching = Task { await model.library.watch(list) }
        defer { watching.cancel() }
        try await waitUntil { model.library.files.count == 5 }
        let rollA = try XCTUnwrap(lab.projects.archive(archive.id)?.rolls.first { $0.folder == folderA.labStandardized.path })
        lab.removeRoll(rollA, from: archive.id)
        try await waitUntil("the removed Folder's photographs leave the Archive's sheet") { model.library.files.count == 3 }
        XCTAssertFalse(model.library.files.contains { $0.url.deletingLastPathComponent().labStandardized.path == folderA.labStandardized.path })

        // The Folder's own sheet: it closes.
        lab.open(folder: folderB)
        XCTAssertNotNil(model.libraryRoot ?? model.library.directory)
        let rollB = try XCTUnwrap(lab.projects.archive(archive.id)?.rolls.first { $0.folder == folderB.labStandardized.path })
        lab.removeRoll(rollB, from: archive.id)
        XCTAssertNil(model.libraryRoot ?? model.library.directory, "the removed Folder's sheet closes")
        XCTAssertNil(model.source)
    }

    func testAnArchiveOnAShareOpensAtOnceAndItsFirstPhotographFollows() async throws {
        let frames = try photos("A", count: 3)
        let other = try photos("Elsewhere", count: 1)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        lab.projects.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)

        // On the Mac's own disk, as always: listed at once, the first photograph open.
        lab.open(.archive(archive.id))
        XCTAssertEqual(model.source?.lastPathComponent, "F0001.png")
        model.forgetPhotograph()

        EditorModel.forceListingLater = true
        lab.open(.archive(archive.id))
        let list = try XCTUnwrap(model.libraryRoot)
        XCTAssertEqual(model.mode, .grid, "the contact sheet shows at once")
        XCTAssertNil(model.source, "nothing is read on the main actor")
        try await waitUntil("the first photograph opens once it's found") { model.source != nil }
        XCTAssertEqual(model.source?.lastPathComponent, "F0001.png")
        XCTAssertEqual(model.libraryRoot, list)
        XCTAssertEqual(model.mode, .grid)

        // A photograph opened meanwhile stays.
        model.forgetPhotograph()
        lab.open(.archive(archive.id))
        model.open(other[0])
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(model.source?.lastPathComponent, other[0].lastPathComponent)
        XCTAssertEqual(model.source?.deletingLastPathComponent().lastPathComponent, "Elsewhere")
    }

    func testAFolderRemovedFromItsArchiveLeavesItsBoxesAndUndoBringsItBack() throws {
        let frames = try photos("A", count: 4)
        let kept = try photos("B", count: 2)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        let folder = frames[0].deletingLastPathComponent()
        lab.projects.addRolls([folder, kept[0].deletingLastPathComponent()], to: archive.id)
        let box = try XCTUnwrap(lab.projects.createBox(named: "California", frames: frames + [kept[0]]))
        let roll = try XCTUnwrap(lab.projects.createRoll(named: "Day 1", in: box.id, frames: [frames[1], kept[1]]))
        let entry = try XCTUnwrap(lab.projects.archive(archive.id)?.rolls.first { $0.folder == folder.labStandardized.path })
        let gone = try photos("A", count: 5).last!
        lab.projects.replaceRemoved([gone.labStandardized.path])
        let card = ImportFile(url: URL(fileURLWithPath: "/card/\(frames[2].lastPathComponent)"), size: 100, modified: nil)
        let ledger = lab.importer.ledger
        ledger.record(card, captured: nil, hash: nil, destination: frames[2])

        undo.beginUndoGrouping(); lab.removeRoll(entry, from: archive.id); undo.endUndoGrouping()
        XCTAssertTrue(lab.projects.removed.isEmpty, "what was removed from the lab there is forgotten with the Folder")
        XCTAssertNil(ledger.imported(card, captured: nil), "an import takes the Folder's photographs again")
        XCTAssertEqual(lab.projects.frames(of: .box(box.id)).count, 2, "the sidebar counts what's left: the other Folder's")
        XCTAssertEqual(lab.projects.frames(of: .roll(roll.id, box: box.id)).count, 1)
        XCTAssertEqual(lab.projects.ownFrames(of: .box(box.id)).count, 1, "the Box's sheet lists the same")

        undo.undo()
        XCTAssertEqual(lab.projects.archive(archive.id)?.rolls.count, 2, "the Folder is back in its Archive")
        XCTAssertEqual(lab.projects.frames(of: .box(box.id)).count, 6, "and its photographs in their Boxes")
        XCTAssertEqual(lab.projects.removed, [gone.labStandardized.path])
        XCTAssertNotNil(ledger.imported(card, captured: nil), "the import remembers them again")
        undo.redo()
        XCTAssertNil(ledger.imported(card, captured: nil))
        undo.undo()
        XCTAssertNotNil(ledger.imported(card, captured: nil))
    }

    func testABoxSheetFollowsAFolderRemovedFromItsArchive() async throws {
        let frames = try photos("A", count: 3)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        lab.projects.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)
        let box = try XCTUnwrap(lab.projects.createBox(named: "California", frames: frames))
        let entry = try XCTUnwrap(lab.projects.archive(archive.id)?.rolls.first)
        lab.open(.box(box.id))
        let list = try XCTUnwrap(model.libraryRoot ?? model.library.directory)
        let watching = Task { await model.library.watch(list) }
        defer { watching.cancel() }
        try await waitUntil("listed") { model.library.files.count == 3 }
        lab.removeRoll(entry, from: archive.id)
        try await waitUntil("the sheet shows what the sidebar counts") { model.library.files.isEmpty }
    }

    func testARemovedArchiveLeavesItsBoxesAndUndoBringsItBack() throws {
        let frames = try photos("A", count: 3)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        lab.projects.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)
        let box = try XCTUnwrap(lab.projects.createBox(named: "California", frames: frames))
        let project = try XCTUnwrap(lab.projects.archive(archive.id))

        undo.beginUndoGrouping(); lab.dropArchiveForTests(project); undo.endUndoGrouping()
        XCTAssertNil(lab.projects.archive(archive.id))
        XCTAssertEqual(lab.projects.frames(of: .box(box.id)), [], "out of its Boxes, as Remove from Qlick Lab does")
        XCTAssertNotNil(lab.projects.box(box.id), "the Box itself stays")
        XCTAssertTrue(frames.allSatisfy { FileManager.default.fileExists(atPath: $0.path) }, "nothing leaves the disk")

        undo.undo()
        XCTAssertNotNil(lab.projects.archive(archive.id), "Undo brings the Archive back")
        XCTAssertEqual(lab.projects.frames(of: .box(box.id)).count, 3, "in its Box too")
        XCTAssertTrue(FileManager.default.fileExists(atPath: catalogue("One").appendingPathComponent("\(archive.id.uuidString).json").path))
        XCTAssertEqual(ProjectStore(directory: catalogue("One")).projects.map(\.id), [archive.id], "written again")

        undo.redo()
        XCTAssertNil(lab.projects.archive(archive.id))
        XCTAssertEqual(lab.projects.frames(of: .box(box.id)), [])
    }

    func testAPhotographDeletedFromTheDiskLeavesItsBoxesUntilUndo() async throws {
        let frames = try photos("A", count: 3)
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        model.trash = PhotoTrash(available: { _ in true }, trash: { file in
            let landed = bin.appendingPathComponent(file.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: landed)
            return landed
        }, remove: { _ in XCTFail("never deleted outright") })
        let undo = UndoManager()
        undo.groupsByEvent = false
        model.undoManager = undo
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        lab.projects.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)
        let box = try XCTUnwrap(lab.projects.createBox(named: "California", frames: frames))

        undo.beginUndoGrouping(); model.delete(model.deletePlan([frames[1]])); undo.endUndoGrouping()
        try await waitUntil("a file sent to the Trash leaves its Box") { lab.projects.frames(of: .box(box.id)).count == 2 }
        XCTAssertFalse(FileManager.default.fileExists(atPath: frames[1].path))
        undo.undo()
        try await waitUntil("Undo puts it back in its Box") { lab.projects.frames(of: .box(box.id)).count == 3 }
        try await waitUntil("out of the Trash") { FileManager.default.fileExists(atPath: frames[1].path) }

        // One that can't be deleted keeps its place, and its Box.
        let trash = model.trash
        model.trash = PhotoTrash(available: { _ in true }, trash: { file in
            if file.lastPathComponent == frames[0].lastPathComponent { throw EngineError(message: "Locked.") }
            return try trash.trash(file)
        }, remove: { _ in })
        undo.beginUndoGrouping(); model.delete(model.deletePlan([frames[0], frames[2]])); undo.endUndoGrouping()
        try await waitUntil("only the one that went") { lab.projects.frames(of: .box(box.id)).count == 2 }
        XCTAssertEqual(lab.projects.frames(of: .box(box.id)).map { ($0 as NSString).lastPathComponent }, [frames[0], frames[1]].map(\.lastPathComponent))
        XCTAssertTrue(FileManager.default.fileExists(atPath: frames[0].path))
        XCTAssertNotNil(model.error)
    }

    // MARK: Saving and replacing a catalogue

    /// A catalogue open with an Archive and a Box, and a Trash of its own.
    private func openCatalogue(_ name: String) throws -> (model: EditorModel, bin: URL) {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let model = EditorModel(sidecars: nil)
        model.trash = PhotoTrash(available: { _ in true }, trash: { file in
            let landed = bin.appendingPathComponent(file.lastPathComponent)
            try FileManager.default.moveItem(at: file, to: landed)
            return landed
        }, remove: { _ in XCTFail("never deleted outright") })
        model.lab.openCatalog(catalogue(name))
        model.lab.projects.create(named: "Leica")
        model.lab.projects.createBox(named: "Spain")
        return (model, bin)
    }

    private func names(_ name: String) -> [String] {
        let store = ProjectStore(directory: catalogue(name))
        return store.projects.map(\.name) + store.boxes.map(\.name)
    }

    func testSaveCatalogAsOverItselfLosesNothing() throws {
        let (model, bin) = try openCatalogue("One")
        defer { model.shutdown() }
        // The same place by another spelling: a link to its folder.
        let link = root.appendingPathComponent("link", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root)
        for url in [catalogue("One"), link.appendingPathComponent("One.qlicklab", isDirectory: true)] {
            model.lab.saveCatalog(as: url)
            XCTAssertNil(model.error)
            XCTAssertEqual(names("One"), ["Leica", "Spain"])
            XCTAssertEqual(model.lab.projects.projects.map(\.name), ["Leica"], "still open")
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: bin.path), [])
        // Nor inside itself.
        model.lab.saveCatalog(as: catalogue("One").appendingPathComponent("Two.qlicklab", isDirectory: true))
        XCTAssertNotNil(model.error)
        XCTAssertEqual(names("One"), ["Leica", "Spain"])
    }

    func testSaveCatalogAsOverAnotherPutsItInTheTrashOnceTheCopyIsMade() throws {
        let other = ProjectStore(directory: catalogue("Two"))
        other.create(named: "Nikon")
        let (model, bin) = try openCatalogue("One")
        defer { model.shutdown() }
        // The copy can't be made: the other stays as it was.
        let locked = catalogue("One").appendingPathComponent("locked.json")
        try Data("{}".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        model.lab.saveCatalog(as: catalogue("Two"))
        XCTAssertNotNil(model.error)
        XCTAssertEqual(names("Two"), ["Nikon"])
        XCTAssertEqual(model.lab.projects.directory.lastPathComponent, "One.qlicklab")
        try FileManager.default.removeItem(at: locked)
        model.error = nil

        model.lab.saveCatalog(as: catalogue("Two"))
        XCTAssertNil(model.error)
        XCTAssertEqual(names("Two"), ["Leica", "Spain"])
        XCTAssertEqual(names("One"), ["Leica", "Spain"], "the first is left as it was")
        XCTAssertEqual(model.lab.projects.directory.lastPathComponent, "Two.qlicklab", "the copy stays open")
        XCTAssertEqual(ProjectStore(directory: bin.appendingPathComponent("Two.qlicklab", isDirectory: true)).projects.map(\.name), ["Nikon"])
    }

    func testANewCatalogueInPlaceOfAnotherPutsItInTheTrash() throws {
        let (model, bin) = try openCatalogue("One")
        defer { model.shutdown() }
        // It can't go to the Trash: it stays, open as before.
        let trash = model.trash
        model.trash = PhotoTrash(available: { _ in true }, trash: { _ in throw EngineError(message: "Locked.") }, remove: { _ in })
        model.lab.newCatalog(at: catalogue("One"))
        XCTAssertNotNil(model.error)
        XCTAssertEqual(names("One"), ["Leica", "Spain"])
        XCTAssertEqual(model.lab.projects.projects.map(\.name), ["Leica"])
        model.trash = trash; model.error = nil

        model.lab.newCatalog(at: catalogue("One"))
        XCTAssertNil(model.error)
        XCTAssertTrue(model.lab.projects.isOpen)
        XCTAssertEqual(model.lab.projects.projects.map(\.name), [], "empty")
        XCTAssertEqual(names("One"), [])
        XCTAssertEqual(ProjectStore(directory: bin.appendingPathComponent("One.qlicklab", isDirectory: true)).projects.map(\.name), ["Leica"])
    }

    // MARK: Changes that can't be written

    func testAChangeThatCantBeWrittenIsSaidOnceKeptAndWrittenLater() async throws {
        let (model, _) = try openCatalogue("One")
        defer { model.shutdown() }
        let lab = model.lab, folder = catalogue("One")
        lab.projects.retryDelays = [.milliseconds(50)]
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }

        lab.projects.create(named: "Nikon")
        XCTAssertTrue(try XCTUnwrap(model.error).contains("One"))
        model.error = nil
        lab.projects.createBox(named: "Italy")
        XCTAssertNil(model.error, "said once")
        XCTAssertEqual(lab.projects.unwritten.count, 2)
        XCTAssertEqual(lab.projects.projects.map(\.name), ["Leica", "Nikon"], "the lab keeps it")

        // Leaving it asks first; Cancel stays.
        lab.closeCatalog()
        try await waitUntil("asked") { model.alerts.shown != nil }
        XCTAssertTrue(lab.projects.isOpen)
        let question = try XCTUnwrap(model.alerts.shown?.alert)
        XCTAssertEqual(question.buttons[question.defaultIndex].role, .cancel, "Return is the safe answer")
        model.confirmAlert()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(lab.projects.isOpen)

        // Save Catalog As has everything.
        lab.saveCatalog(as: catalogue("Copy"))
        XCTAssertEqual(Set(names("Copy")), ["Leica", "Nikon", "Spain", "Italy"])
        XCTAssertEqual(lab.projects.directory.lastPathComponent, "Copy.qlicklab")
        XCTAssertEqual(names("One"), ["Leica", "Spain"])
    }

    func testAChangeIsWrittenOnceTheDiskTakesItAgain() async throws {
        let (model, _) = try openCatalogue("One")
        defer { model.shutdown() }
        let projects = model.lab.projects, folder = catalogue("One")
        projects.retryDelays = [.milliseconds(50)]
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        let leica = try XCTUnwrap(projects.projects.first)
        projects.rename(leica.id, to: "M11")
        projects.createBox(named: "Italy")
        XCTAssertEqual(names("One"), ["Leica", "Spain"])
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try await waitUntil("tried again by itself") { projects.unwritten.isEmpty }
        XCTAssertEqual(names("One"), ["M11", "Spain", "Italy"])
        // Closing asks nothing then.
        model.lab.closeCatalog()
        XCTAssertFalse(projects.isOpen)
    }

    func testChangesThatCantBeWrittenCanBeLetGo() async throws {
        let store = ProjectStore(directory: catalogue("One"))
        store.create(named: "Leica")
        let folder = catalogue("One")
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        model.lab.openCatalog(folder)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder.path)
        model.lab.projects.create(named: "Nikon")
        model.lab.closeCatalog()
        try await waitUntil("asked") { model.alerts.shown != nil }
        model.alerts.answer(1)
        try await waitUntil("closed") { !model.lab.projects.isOpen }
        XCTAssertEqual(names("One"), ["Leica"])
    }

    func testAFileThatCantBeReadIsSaidAndNeverWrittenOver() throws {
        let store = ProjectStore(directory: catalogue("One"))
        store.create(named: "Leica")
        store.createBox(named: "Spain")
        let boxes = BoxesFile.url(inCatalog: catalogue("One")), damaged = Data("{ damaged".utf8)
        try damaged.write(to: boxes)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        model.lab.openCatalog(catalogue("One"))
        XCTAssertTrue(try XCTUnwrap(model.error).contains("boxes.json"))
        XCTAssertEqual(model.lab.projects.projects.map(\.name), ["Leica"])
        model.lab.projects.createBox(named: "Italy")
        model.lab.saveCatalog()
        XCTAssertEqual(try Data(contentsOf: boxes), damaged)
        model.lab.projects.forgetUnwritten()
    }

    func testOpeningACatalogueTakesOutOfItsBoxesWhatNoArchiveHolds() throws {
        let held = try photos("A", count: 2), left = try photos("B", count: 2)
        let store = ProjectStore(directory: catalogue("One"))
        let archive = store.create(named: "Leica")
        store.addRolls([held[0].deletingLastPathComponent()], to: archive.id)
        let box = try XCTUnwrap(store.createBox(named: "California", frames: held + left))
        _ = try XCTUnwrap(store.createRoll(named: "Day 1", in: box.id, frames: [left[0], held[1]]))

        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        model.lab.openCatalog(catalogue("One"))
        XCTAssertEqual(model.lab.projects.box(box.id)?.frames, held.map { $0.labStandardized.path }, "a Folder removed before left them there")
        XCTAssertEqual(model.lab.projects.box(box.id)?.rolls.first?.frames, [held[1].labStandardized.path])

        // An Archive the lab can't read keeps every Box as it is.
        let other = ProjectStore(directory: catalogue("Two"))
        let leica = other.create(named: "Leica")
        other.addRolls([held[0].deletingLastPathComponent()], to: leica.id)
        let kept = try XCTUnwrap(other.createBox(named: "Kept", frames: left))
        try Data("{".utf8).write(to: catalogue("Two").appendingPathComponent("\(UUID().uuidString).json"))
        model.lab.openCatalog(catalogue("Two"))
        XCTAssertEqual(model.lab.projects.box(kept.id)?.frames.count, 2)
    }

    func testTheLastPhotographIsReopenedOnlyInItsCatalogue() throws {
        let frames = try photos("A", count: 1)
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let archive = lab.projects.create(named: "Leica")
        lab.projects.addRolls([frames[0].deletingLastPathComponent()], to: archive.id)

        var session = EditorSession(source: frames[0])
        session.catalog = catalogue("One").labStandardized.path
        XCTAssertTrue(model.restores(session))
        session.catalog = catalogue("Two").labStandardized.path
        XCTAssertFalse(model.restores(session), "saved in another catalogue")

        // Saved before sessions named their catalogue: only one of this catalogue's photographs.
        EditorSession.unnamedNeedCatalog = true
        session.catalog = nil
        XCTAssertTrue(model.restores(session))
        let stranger = try photos("B", count: 1)[0]
        XCTAssertFalse(model.restores(EditorSession(source: stranger)))

        lab.closeCatalog()
        session.catalog = catalogue("One").labStandardized.path
        XCTAssertFalse(model.restores(session), "no catalogue open, nothing reopens")

        // The catalogue's name goes with the session, and back.
        let data = try JSONEncoder().encode(session)
        XCTAssertEqual(try JSONDecoder().decode(EditorSession.self, from: data).catalog, session.catalog)
    }

    /// An import that's over, its account still on screen, doesn't hold the catalogue: another opens, and the account goes.
    func testAFinishedImportLetsTheCatalogueChange() throws {
        let model = EditorModel(sidecars: nil)
        defer { model.shutdown() }
        let lab = model.lab
        lab.openCatalog(catalogue("One"))
        let run = ImportRun(adding: [root.appendingPathComponent("a.dng")], sourceName: "Card")
        lab.importer.run = run
        XCTAssertTrue(lab.importer.isBusy)
        XCTAssertFalse(lab.leaveCatalog(), "an import under way holds it")
        model.error = nil

        run.finish(stopped: false)
        XCTAssertFalse(lab.importer.isBusy)
        XCTAssertNotNil(lab.importer.run, "its account stays until Done")
        lab.openCatalog(catalogue("Two"))
        XCTAssertNil(model.error)
        XCTAssertEqual(lab.projects.directory.labStandardized.path, catalogue("Two").labStandardized.path)
        XCTAssertNil(lab.importer.run)
    }
}
