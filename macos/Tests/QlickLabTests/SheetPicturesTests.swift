// Qlick Lab — GPL-3.0-only.
import AppKit
import XCTest
@testable import QlickLab

/// The contact sheet's pictures, kept while the sheet is closed (`SheetPictures`).
@MainActor final class SheetPicturesTests: XCTestCase {
    private func picture(_ side: Int) -> CGImage {
        CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!.makeImage()!
    }

    private func key(_ url: URL, width: CGFloat = 300) -> SheetPictures.Key {
        .init(file: PhotoFile(url: url), size: .medium, edited: nil, drawn: CGSize(width: width, height: 200), sideways: false)
    }

    func testBytesFollowWhatIsHeld() {
        let pictures = SheetPictures(), a = URL(fileURLWithPath: "/a.dng"), b = URL(fileURLWithPath: "/b.dng")
        pictures.set(picture(10), key(a), for: a)
        pictures.set(picture(20), key(b), for: b)
        XCTAssertEqual(pictures.bytes, 400 + 1600)
        // A new one takes the place of the one before.
        pictures.set(picture(20), key(a, width: 600), for: a)
        XCTAssertEqual(pictures.bytes, 3200)
        XCTAssertEqual(pictures.key(a), key(a, width: 600))
        pictures.keep(only: [b])
        XCTAssertNil(pictures.image(a))
        XCTAssertNotNil(pictures.image(b))
        XCTAssertEqual(pictures.bytes, 1600)
    }

    /// The room over the editor is hidden while the sheet is put in it: unhidden, the sheet must look again at what's in view.
    func testAHiddenSheetHasNothingInView() {
        let room = NSView(frame: CGRect(x: 0, y: 0, width: 400, height: 400)), sheet = NSView(frame: room.bounds)
        room.addSubview(sheet)
        room.isHidden = true
        XCTAssertTrue(sheet.visibleRect.isEmpty)
        room.isHidden = false
        XCTAssertFalse(sheet.visibleRect.isEmpty)
    }
}
