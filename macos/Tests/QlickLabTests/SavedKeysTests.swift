// Qlick Lab — GPL-3.0-only.
import XCTest
@testable import QlickLab

/// The names kept in the files on disk (`docs/sidecar-format.md`): the code may call things otherwise, a file written by
/// one version is written the same by the next.
@MainActor final class SavedKeysTests: XCTestCase {
    private var root = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("saved-keys-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDown() { try? FileManager.default.removeItem(at: root) }

    func testACatalogIsWrittenBackWithTheSameKeys() throws {
        let archive = """
        {
          "archived" : false,
          "createdAt" : "2026-09-19T10:00:00Z",
          "id" : "11111111-1111-4111-8111-111111111111",
          "name" : "Coast",
          "notes" : "autumn",
          "order" : 2,
          "rolls" : [
            {
              "addedAt" : "2026-09-19T11:00:00Z",
              "camera" : "M11",
              "film" : "Portra 400",
              "folder" : "\\/gone\\/2026-09-19",
              "id" : "22222222-2222-4222-8222-222222222222",
              "name" : "First day",
              "notes" : "rain"
            }
          ],
          "schema" : 2
        }
        """
        let boxes = """
        {
          "qlick" : {
            "boxes" : [
              {
                "boxes" : [

                ],
                "createdAt" : "2026-09-20T10:00:00Z",
                "frames" : [
                  "\\/gone\\/2026-09-19\\/a.dng"
                ],
                "id" : "33333333-3333-4333-8333-333333333333",
                "name" : "Portfolio",
                "order" : [
                  "\\/gone\\/2026-09-19\\/a.dng"
                ],
                "rolls" : [
                  {
                    "createdAt" : "2026-09-20T11:00:00Z",
                    "frames" : [
                      "\\/gone\\/2026-09-19\\/a.dng"
                    ],
                    "id" : "44444444-4444-4444-8444-444444444444",
                    "look" : "film:kodak_portra_400",
                    "name" : "Edit"
                  }
                ]
              }
            ],
            "schema" : 1
          }
        }
        """
        let archiveFile = root.appendingPathComponent("11111111-1111-4111-8111-111111111111.json"), boxesFile = root.appendingPathComponent(BoxesFile.fileName)
        try Data(archive.utf8).write(to: archiveFile)
        try Data(boxes.utf8).write(to: boxesFile)
        let store = CatalogStore(directory: root)
        XCTAssertEqual(store.archives.first?.folders.first?.name, "First day")
        XCTAssertEqual(store.boxes.first?.rolls.first?.look, "film:kodak_portra_400")
        store.saveAll()
        XCTAssertEqual(String(decoding: try Data(contentsOf: archiveFile), as: UTF8.self), archive)
        XCTAssertEqual(String(decoding: try Data(contentsOf: boxesFile), as: UTF8.self), boxes)
    }

    func testImportSettingsKeepTheirKeys() throws {
        var options = ImportOptions()
        options.archive = "Coast"
        options.archiveID = UUID(); options.boxID = UUID(); options.rollID = UUID()
        options.film = "HP5"; options.camera = "M6"; options.notes = "rain"; options.stackBursts = true
        options.autoExposure = true; options.developFilm = "kodak_portra_400"
        options.secondCopy = URL(fileURLWithPath: "/gone")
        let written = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(options)) as? [String: Any])
        XCTAssertEqual(written.keys.sorted(), [
            "autoExposure", "balanceEach", "boxID", "boxRollID", "camera", "caption", "clockOffset", "copyright", "creator", "dayStart",
            "developFilm", "ejectAfter", "film", "folders", "job", "keywords", "mode", "notes", "pairs", "project", "projectID", "rename",
            "secondCopy", "sequenceStart", "skipDuplicates", "skipRejected", "stackBursts", "verify",
        ])
        XCTAssertEqual(written["project"] as? String, "Coast")
        XCTAssertEqual(try JSONDecoder().decode(ImportOptions.self, from: JSONEncoder().encode(options)), options)
    }

    func testTheInspectorsTabsKeepTheirStoredNames() {
        XCTAssertEqual(InspectorTab.allCases.map(\.rawValue), ["Prep", "Lab", "Effects", "Output"])
    }
}
