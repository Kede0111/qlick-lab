import AppKit
import CoreText
import XCTest
@testable import QlickLab

/// The T2 · Label tokens (Theme.swift): the bundled Newsreader loads and
/// keeps its axes, every text colour meets the contrast rules, and the pencil
/// marks stay inside the boxes they're drawn in.
final class ThemeTests: XCTestCase {
    func testNewsreaderLoadsWithBothAxes() throws {
        try XCTSkipUnless(Theme.Fonts.useSerif, "Qlick Lab sets its words in the system face, as QLab; QLICK_SERIF=1 brings Newsreader back and this test with it")
        let directory = try XCTUnwrap(Theme.Fonts.directory(), "macos/Fonts holds the subset fonts")
        for name in [Theme.Fonts.upright, Theme.Fonts.italic, "OFL-Newsreader.txt"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent(name).path), name)
        }
        XCTAssertTrue(Theme.Fonts.load(in: directory))
        XCTAssertTrue(Theme.Fonts.load(in: directory), "Loading twice is harmless")
        XCTAssertTrue(Theme.Fonts.loaded)

        let font = Theme.serifFont(24, weight: 600)
        XCTAssertTrue((CTFontCopyFamilyName(font) as String).hasPrefix("Newsreader"))
        let axes = (CTFontCopyVariationAxes(font) as? [[String: Any]] ?? [])
            .compactMap { $0[kCTFontVariationAxisIdentifierKey as String] as? Int }
        XCTAssertEqual(Set(axes), [Int(Theme.Fonts.axis("wght")), Int(Theme.Fonts.axis("opsz"))])
        let variation = CTFontCopyVariation(font) as? [NSNumber: NSNumber] ?? [:]
        XCTAssertEqual(variation[NSNumber(value: Theme.Fonts.axis("wght"))]?.doubleValue, 600)
        XCTAssertEqual(variation[NSNumber(value: Theme.Fonts.axis("opsz"))]?.doubleValue, 24, "Optical size follows the point size")
        XCTAssertEqual(CTFontGetSize(font), 24)

        let italic = Theme.serifFont(13, italic: true)
        XCTAssertTrue(CTFontGetSymbolicTraits(italic).contains(.traitItalic))
        XCTAssertTrue(Theme.serifFont(13, italic: true) === italic, "Fonts are cached")
        // Weights outside the subset's 400–700 are clamped, not left to Core Text.
        let heavy = CTFontCopyVariation(Theme.serifFont(14, weight: 800)) as? [NSNumber: NSNumber] ?? [:]
        XCTAssertEqual(heavy[NSNumber(value: Theme.Fonts.axis("wght"))]?.doubleValue, 700)
    }

    /// Launch reads the fonts on another thread; the first font asked for
    /// waits for them rather than falling back.
    func testFirstFontWaitsForLaunchRead() throws {
        try XCTSkipUnless(Theme.Fonts.useSerif, "Qlick Lab sets its words in the system face, as QLab; QLICK_SERIF=1 brings Newsreader back and this test with it")
        Theme.Fonts.prepare()
        Theme.Fonts.prepare()
        XCTAssertTrue((CTFontCopyFamilyName(Theme.serifFont(31, weight: 500)) as String).hasPrefix("Newsreader"))
        XCTAssertTrue(Theme.Fonts.loaded)
    }

    func testSubsetCoversEuropeanFileNames() throws {
        XCTAssertTrue(Theme.Fonts.load())
        let font = Theme.serifFont(15)
        for text in ["Łódź", "Ağrı", "Říčany", "Ærøskøbing", "f/2,8 · 1/1250 · −0,65 € …", "“Istanbul 2026”"] {
            var characters = Array(text.utf16)
            var glyphs = [CGGlyph](repeating: 0, count: characters.count)
            XCTAssertTrue(CTFontGetGlyphsForCharacters(font, &characters, &glyphs, characters.count), text)
        }
    }

    func testFiguresAreTabular() throws {
        try XCTSkipUnless(Theme.Fonts.useSerif, "Qlick Lab sets its words in the system face, as QLab; QLICK_SERIF=1 brings Newsreader back and this test with it")
        XCTAssertTrue(Theme.Fonts.load())
        let font = Theme.serifFont(14.5)
        let settings = CTFontDescriptorCopyAttribute(CTFontCopyFontDescriptor(font), kCTFontFeatureSettingsAttribute) as? [[String: Any]] ?? []
        let tags = settings.compactMap { $0[kCTFontOpenTypeFeatureTag as String] as? String }
        // Newsreader's figures are lining only, so Core Text drops `lnum`
        // (and would drop `onum`) as a feature the face doesn't have.
        XCTAssertTrue(tags.contains("tnum"), "\(tags)")
        func width(_ text: String) -> CGFloat { (text as NSString).size(withAttributes: [.font: font as NSFont]).width }
        XCTAssertEqual(width("1111"), width("0000"), accuracy: 0.01)
        XCTAssertEqual(width("1984"), width("3656"), accuracy: 0.01)
    }

    /// §1: body text at least 4.5:1 on what it's read against.
    func testTextColoursMeetContrast() {
        for text in [Theme.Hex.faint, Theme.Hex.quiet, Theme.Hex.dim, Theme.Hex.label, Theme.Hex.paper, Theme.Hex.warn] {
            for background in [Theme.Hex.panel, Theme.Hex.bg, Theme.Hex.film] {
                XCTAssertGreaterThanOrEqual(Theme.contrast(text, background), 4.5, String(format: "%06x on %06x", text, background))
            }
        }
        // The sidebar's grey as macOS draws it, and a field on the panel: `quiet` is for these.
        for background: UInt32 in [0x282828, 0x232323] { XCTAssertGreaterThanOrEqual(Theme.contrast(Theme.Hex.quiet, background), 4.5) }
        // QLab's red carries only short semibold capitals (the main button): 4.2 : 1, above
        // the 3 : 1 of large and bold words.
        XCTAssertGreaterThanOrEqual(Theme.contrast(Theme.Hex.onAccent, Theme.Hex.accent), 4.0, "Export's words on the pencil")
        // QLab's greys: dim 4.7 on the panel, paper 18.4 on the black sheet.
        XCTAssertEqual(Theme.contrast(Theme.Hex.dim, Theme.Hex.panel), 4.7, accuracy: 0.1)
        XCTAssertEqual(Theme.contrast(Theme.Hex.paper, Theme.Hex.bg), 18.4, accuracy: 0.1)
        XCTAssertEqual(Theme.contrast(Theme.Hex.warn, Theme.Hex.panel), 9.6, accuracy: 0.1)
    }

    func testPencilStrokeSpansItsWord() {
        let rect = CGRect(x: 10, y: 20, width: 80, height: 6)
        let bounds = PencilStroke.cgPath(in: rect).boundingBoxOfPath
        XCTAssertEqual(bounds.minX, 10 + 0.8, accuracy: 0.01)
        XCTAssertEqual(bounds.maxX, 10 + 79.2, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(bounds.minY, rect.minY)
        XCTAssertLessThanOrEqual(bounds.maxY, rect.maxY)
    }

    func testRingScalesItsCornersLikeCSS() {
        // Big enough: the radii are used as given.
        let large = PencilRing.cgPath(in: CGRect(x: 0, y: 0, width: 200, height: 120)).boundingBoxOfPath
        XCTAssertEqual(large, CGRect(x: 0, y: 0, width: 200, height: 120))
        // A 40 pt tall box can't fit 34 + 28 down its left side, so every
        // radius shrinks by the same factor and the shape still closes.
        let small = CGRect(x: 0, y: 0, width: 60, height: 40)
        let path = PencilRing.cgPath(in: small)
        XCTAssertEqual(path.boundingBoxOfPath.width, small.width, accuracy: 0.01)
        XCTAssertEqual(path.boundingBoxOfPath.height, small.height, accuracy: 0.01)
        XCTAssertFalse(path.contains(CGPoint(x: 0.5, y: 0.5)), "The corner is cut away")
        XCTAssertTrue(path.contains(CGPoint(x: 30, y: 20)))
    }
}
