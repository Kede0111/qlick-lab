// Qlick Lab — GPL-3.0-only.
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The photographs' own small pictures, kept on this Mac: a RAW's embedded JPEG, or a JPEG, PNG or TIFF
/// reduced, at `side` pixels on the long side. A folder on another computer (a NAS) is otherwise read again over
/// the network for every cell shown; once kept, a cell shows at once, and the file is read again only when it
/// changes (its path, size and date name the copy).
///
/// Cells read them as they're shown (`PhotoThumbnails`), so only what's on screen is ever read. Past `limit`, the least
/// recently used go, once a session.
enum EmbeddedThumbnails {
    /// The grid's largest size: the smaller are read from this copy.
    static let side = PhotoThumbnails.Size.large.rawValue
    static let limit = 1024 * 1024 * 1024

    /// The app's; under XCTest a temporary folder, never the user's Caches.
    static let directory: URL = {
        let folder = NSClassFromString("XCTestCase") != nil
            ? FileManager.default.temporaryDirectory.appendingPathComponent("qlick-embedded-\(UUID().uuidString)", isDirectory: true)
            : AppDataLocations.cachesDirectory.appendingPathComponent("Embedded Thumbnails", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// The copy's file: named by the photograph's path, size and date, so a changed file is never found (those
    /// from before the lab's XMP went in it, `WrittenSizes`).
    static func file(for photo: PhotoFile) -> URL? {
        guard let modified = photo.cacheModified else { return nil }
        let path = photo.url.photoFile.labStandardized.path
        let name = SHA256.hash(data: Data("1|\(path)|\(photo.cacheSize ?? -1)|\(modified.timeIntervalSince1970)".utf8))
            .prefix(16).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(name + ".jpg")
    }

    /// The kept copy at most `maxPixels` on its long side; nil if there's none.
    static func cached(_ photo: PhotoFile, maxPixels: Int) -> CGImage? {
        guard let url = file(for: photo), let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        else { return nil }
        // Its date says it was used: the least recently used go first.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    /// The photograph's own picture, read from its file: a RAW's embedded preview only, never a development.
    static func read(_ photo: PhotoFile, maxPixels: Int = side) -> CGImage? {
        autoreleasepool {
            let url = photo.url.photoFile
            guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
            var options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixels,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            if !EditorModel.rawExtensions.contains(url.pathExtension.lowercased()) {
                options[kCGImageSourceCreateThumbnailFromImageAlways] = true
            }
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
    }

    /// Keeps `image` as `photo`'s copy, written whole or not at all.
    static func store(_ image: CGImage, for photo: PhotoFile) {
        guard let url = file(for: photo) else { return }
        let temporary = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).jpg")
        guard let destination = CGImageDestinationCreateWithURL(temporary as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { try? FileManager.default.removeItem(at: temporary); return }
        if (try? FileManager.default.replaceItemAt(url, withItemAt: temporary)) == nil {
            try? FileManager.default.removeItem(at: temporary)
        }
    }

    /// Past `limit`, removes the least recently used copies.
    static func prune(limit: Int = limit) {
        let keys: [URLResourceKey] = [.contentModificationDateKey, .totalFileAllocatedSizeKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return }
        var entries = files.compactMap { url -> (url: URL, date: Date, size: Int)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.contentModificationDate ?? .distantPast, values.totalFileAllocatedSize ?? 0)
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        entries.sort { $0.date < $1.date }
        for entry in entries where total > limit {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }
}
