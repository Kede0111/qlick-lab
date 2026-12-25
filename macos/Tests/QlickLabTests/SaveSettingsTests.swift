import AppKit
import XCTest
@testable import QlickLab

final class SaveSettingsTests: XCTestCase {
    func testProPhotoNeedsSixteenBits() {
        XCTAssertEqual(SaveSettings.effectiveSpace(SaveSettings.prophoto, bitDepth: 16), SaveSettings.prophoto)
        XCTAssertEqual(SaveSettings.effectiveSpace(SaveSettings.prophoto, bitDepth: 8), SaveSettings.prophotoFallback)
        XCTAssertEqual(SaveSettings.effectiveSpace(1, bitDepth: 8), 1)
        XCTAssertEqual(SaveSettings.effectiveSpace(99, bitDepth: 16), SaveSettings.prophoto)
    }

    /// As `spektrafilm-io::save::SaveOptions` and the CLI take them.
    func testSettingsReachTheEngine() {
        let save = SaveSettings(bitDepth: 16, colorSpace: 1, jpegQuality: 80)
        let software = SaveSettings.software
        XCTAssertEqual(save.json, .object(["jpeg_quality": .number(80), "bit_depth": .number(16), "color_space": .string("Display P3"),
                                           "ppi": .number(300), "software": .string(software), "tiff_compression": .string("lzw")]))
        XCTAssertEqual(save.arguments, ["--jpeg-quality", "80", "--color-space", "Display P3", "--ppi", "300", "--software", software, "--bit-depth", "16",
                                        "--tiff-compression", "lzw"])
        XCTAssertFalse(save.isSRGB)
        // The defaults leave the bit depth to the format, save sRGB at JPEG 92 and 300 ppi, in the lab's name.
        XCTAssertEqual(SaveSettings().arguments, ["--jpeg-quality", "92", "--color-space", "sRGB", "--ppi", "300", "--software", software,
                                                  "--tiff-compression", "lzw"])
        // An uncompressed TIFF, asked for.
        let none = SaveSettings(tiffCompression: TIFFCompression.none)
        XCTAssertEqual(none.json["tiff_compression"], .string("none"))
        XCTAssertEqual(Array(none.arguments.suffix(2)), ["--tiff-compression", "none"])
        XCTAssertNil(SaveSettings().summary(export: true, previewSpace: "sRGB"))
    }

    /// A save in the preview's space keeps its values; another converts it,
    /// and the preview then follows.
    func testSummariesSayWhetherTheSaveConverts() {
        let p3 = SaveSettings(bitDepth: 16, colorSpace: 1)
        XCTAssertEqual(p3.summary(export: false, previewSpace: "Display P3"), "Keeps the preview's Display P3 colours and embeds its profile")
        XCTAssertEqual(p3.summary(export: false, previewSpace: "sRGB"),
                       "Converts the sRGB preview to Display P3, clipping colours outside the smaller space; the preview then shows Display P3")
        XCTAssertEqual(p3.summary(export: true, previewSpace: "Display P3"), "Develops in Display P3 and embeds its profile")
        XCTAssertEqual(SaveSettings().summary(export: true, previewSpace: "Display P3"),
                       "Develops in sRGB and embeds its profile; the preview then shows sRGB")
        XCTAssertNil(SaveSettings().summary(export: false, previewSpace: "sRGB"))
    }
}

/// The export panel's Colour Space is a choice like the others, for one photograph or many: it can be changed, and
/// the export is made in what it says.
@MainActor final class ExportPanelColourSpaceTests: XCTestCase {
    func testTheColourSpaceCanBeChangedInTheExportPanel() {
        let defaults = UserDefaults.standard
        let saved = defaults.object(forKey: "colorSpace")
        addTeardownBlock { defaults.set(saved, forKey: "colorSpace") }
        SaveSettings.chosenSpace = 0
        for engine in [ExportEngine.reference, nil] {
            let picker = ExportPanelChoices(panel: NSSavePanel(), engine: engine) { _, _, _ in "" }
            XCTAssertEqual(picker.choices.settings.spaceName, "sRGB")
            picker.choices.chosenSpace = 1
            XCTAssertEqual(picker.choices.settings.spaceName, "Display P3", "the export is made in the space picked")
            XCTAssertEqual(SaveSettings.chosenSpace, 0, "Print's stays until the file is saved")
            picker.remember()
            XCTAssertEqual(SaveSettings.chosenSpace, 1, "and it's Print's next time")
            SaveSettings.chosenSpace = 0
        }
    }

    /// Print's rows follow the choices in the panel too, which makes room for those that come and go; a size typed
    /// counts at every key, kept within what an export takes.
    func testThePanelMakesRoomForTheRowsItsChoicesNeed() async throws {
        _ = NSApplication.shared
        let panel = NSSavePanel()
        let picker = ExportPanelChoices(panel: panel, engine: .fast, names: BatchFileNames(naming: .name, custom: "", existing: .skip),
                                        example: { "\($0.naming.rawValue).\($1.rawValue)" }) { _, _, _ in "" }
        picker.choices.format = .jpeg; picker.choices.size.edge = .full; picker.choices.sharpening = .none
        func height() async throws -> CGFloat {
            try await Task.sleep(for: .milliseconds(50))
            return try XCTUnwrap(panel.accessoryView).frame.height
        }
        let plain = try await height()
        XCTAssertEqual(picker.exampleName, "name.jpeg")
        picker.choices.format = .tiff
        XCTAssertEqual(picker.exampleName, "name.tiff")
        XCTAssertEqual(panel.allowedContentTypes, [.tiff])
        let tiff = try await height()
        XCTAssertEqual(tiff, plain + Theme.Size.row, accuracy: 1, "a compression row more")
        picker.choices.size.edge = .long
        let sized = try await height()
        XCTAssertEqual(sized, tiff + Theme.Size.row, accuracy: 1, "the edge's pixels")
        // ProPhoto RGB waits for 16 bits, and comes back with them.
        picker.choices.chosenSpace = SaveSettings.prophoto; picker.choices.depths[.tiff] = 8
        XCTAssertEqual(picker.choices.settings.spaceName, "Adobe RGB (1998)")
        picker.choices.depths[.tiff] = 16
        XCTAssertEqual(picker.choices.settings.spaceName, "ProPhoto RGB")
    }
}
