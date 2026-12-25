import AppKit
import ImageIO
import XCTest
@testable import QlickLab

/// The caption over the photograph (IMPLEMENTATION.md §4.1): the camera's facts as written, and the room the canvas keeps for them.
@MainActor final class CaptionLabelTests: XCTestCase {
    // MARK: Caption

    func testCameraNameDropsTheRepeatedMaker() {
        XCTAssertEqual(PhotoFacts.camera(make: "NIKON CORPORATION", model: "NIKON Z f"), "Nikon Z f")
        XCTAssertEqual(PhotoFacts.camera(make: "NIKON CORPORATION", model: "NIKON Z 6"), "Nikon Z 6")
        XCTAssertEqual(PhotoFacts.camera(make: "Canon", model: "Canon EOS R5"), "Canon EOS R5")
        XCTAssertEqual(PhotoFacts.camera(make: "SONY", model: "ILCE-7M3"), "Sony ILCE-7M3")
        XCTAssertEqual(PhotoFacts.camera(make: "FUJIFILM", model: "X-T4"), "Fujifilm X-T4")
        XCTAssertEqual(PhotoFacts.camera(make: "LEICA CAMERA AG", model: "LEICA Q2"), "Leica Q2")
        XCTAssertEqual(PhotoFacts.camera(make: nil, model: "iPhone 15 Pro"), "iPhone 15 Pro")
        XCTAssertEqual(PhotoFacts.camera(make: "Apple", model: nil), "Apple")
        XCTAssertNil(PhotoFacts.camera(make: nil, model: nil))
        XCTAssertNil(PhotoFacts.camera(make: nil, model: "  "))
    }

    func testShutterSpeeds() {
        XCTAssertEqual(PhotoFacts.shutter(1.0 / 1250), "1/1250")
        XCTAssertEqual(PhotoFacts.shutter(1.0 / 640), "1/640")
        XCTAssertEqual(PhotoFacts.shutter(0.5), "1/2", "A whole fraction stays a fraction")
        let decimal = "1.3"
        XCTAssertEqual(PhotoFacts.shutter(1.3), "\(decimal) s")
        XCTAssertEqual(PhotoFacts.shutter(2), "2 s")
        XCTAssertEqual(PhotoFacts.shutter(30), "30 s")
    }

    func testCaptionItemsInOrderSkippingWhatsMissing() {
        let aperture = "2.8"
        let facts = PhotoFacts(properties: [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "NIKON CORPORATION", kCGImagePropertyTIFFModel: "NIKON Z f"] as [CFString: Any],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [160], kCGImagePropertyExifExposureTime: 0.0008,
                                             kCGImagePropertyExifFNumber: 2.8, kCGImagePropertyExifFocalLength: 28] as [CFString: Any]
        ])
        XCTAssertEqual(facts.items, ["Nikon Z f", "ISO 160", "1/1250", "f/\(aperture)", "28 mm"])
        XCTAssertEqual(PhotoFacts(properties: [:]).items, [], "A PNG without EXIF has only its file name")
        XCTAssertEqual(PhotoFacts(properties: [kCGImagePropertyExifDictionary: [kCGImagePropertyExifFNumber: 8, kCGImagePropertyExifFocalLength: 0]
                                               as [CFString: Any]]).items, ["f/8"], "A zero focal length is missing, not 0 mm")
    }

    func testFactsAreReadFromTheFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-caption-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent("tagged.jpg")
        let context = try XCTUnwrap(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0,
                                              space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, [
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFMake: "FUJIFILM", kCGImagePropertyTIFFModel: "X100V"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifISOSpeedRatings: [400], kCGImagePropertyExifExposureTime: 0.004]
        ] as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let facts = try XCTUnwrap(PhotoFacts.read(url))
        XCTAssertEqual(facts.items, ["Fujifilm X100V", "ISO 400", "1/250"])
        XCTAssertNil(PhotoFacts.read(directory.appendingPathComponent("missing.jpg")))
    }

    // MARK: The canvas keeps room for them

    func testFittingLeavesTheMarginsBesideThePhotograph() {
        let viewport = CGSize(width: 1000, height: 600)
        XCTAssertEqual(ImageScrollView.fitViewport(viewport), CGSize(width: 904, height: 600))
        let amount = ImageScrollView.magnification(fitting: true, document: CGSize(width: 6000, height: 4000),
                                                   viewport: ImageScrollView.fitViewport(viewport), backingScale: 2)
        XCTAssertEqual(amount * 6000, 900, accuracy: 0.5, "Height-limited: 600 tall, so 900 wide, inside the 904")
        let wide = ImageScrollView.magnification(fitting: true, document: CGSize(width: 6000, height: 2000),
                                                 viewport: ImageScrollView.fitViewport(viewport), backingScale: 2)
        XCTAssertEqual(wide * 6000, 904, accuracy: 0.5, "Width-limited: 48 pt each side")
    }

    func testGeometryReportsThePrintOnScreen() throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1000, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let scroll = ImageScrollView(frame: NSRect(x: 0, y: 0, width: 1000, height: 600))
        scroll.contentView = CenteringClipView()
        scroll.allowsMagnification = true; scroll.minMagnification = 0.005; scroll.maxMagnification = 16
        scroll.documentView = NSView(frame: NSRect(x: 0, y: 0, width: 3000, height: 1000))
        window.contentView = scroll
        let geometry = CanvasGeometry()
        scroll.geometry = geometry
        scroll.fitting = true
        scroll.applyZoom()
        scroll.layoutSubtreeIfNeeded()
        scroll.reportGeometry()
        // 3000 × 1000 fitted into 904 × 600: 904 × 301, centred.
        XCTAssertEqual(geometry.print.width, 904, accuracy: 1.5)
        XCTAssertEqual(geometry.print.height, 302, accuracy: 1.5)
        XCTAssertEqual(geometry.print.minX, 48, accuracy: 1.5)
        XCTAssertEqual(geometry.print.midY, 300, accuracy: 1.5)
        XCTAssertFalse(geometry.zoomed)

        // Zoomed in, the print fills the viewport and stays put while it scrolls.
        scroll.fitting = false
        scroll.setMagnification(1, centeredAt: NSPoint(x: 1500, y: 500))
        scroll.reportGeometry()
        XCTAssertTrue(geometry.zoomed)
        XCTAssertEqual(geometry.print, CGRect(x: 0, y: 0, width: 1000, height: 600))
        scroll.contentView.scroll(to: NSPoint(x: 200, y: 100))
        scroll.reflectScrolledClipView(scroll.contentView)
        XCTAssertEqual(geometry.print, CGRect(x: 0, y: 0, width: 1000, height: 600))
    }

    // MARK: Development time, moved from beside the stocks to the Lab

    func testDevelopmentTimeMenu() {
        let stock = Stock(.object(["id": .string("kodak_gold_200"), "name": .string("Kodak Gold 200"),
                                   "development_times": .array([.number(3.25), .number(4), .number(5.5)])]))
        let items = InspectorEdits.developmentItems(stock)
        XCTAssertEqual(items.count, 4)
        XCTAssertEqual(items.first, ChoiceItem.option("Profile default", tag: ""))
        XCTAssertEqual(InspectorEdits.developmentTag(.null), "", "Unset is the profile's default")
        XCTAssertEqual(InspectorEdits.developmentTag(.number(0)), "")
        let tag = InspectorEdits.developmentTag(.number(4))
        XCTAssertTrue(items.contains { if case .option(_, let t) = $0 { return t == tag }; return false }, "A chosen time is ticked in the menu")
        XCTAssertEqual(Double(tag), 4)
    }
}
