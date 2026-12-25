// Qlick Lab — GPL-3.0-only. What a save or an export writes: format, bit depth, colour space, size
// (their rows, in Print and in the save panels: ExportChoices.swift).
import Accelerate
import AppKit
import CoreVideo
import CryptoKit
import ImageIO
import IOSurface
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

/// The engine picks the encoder from the file extension.
enum OutputFormat: String, CaseIterable {
    case png, jpeg, tiff, heif

    var type: UTType {
        switch self {
        case .png: .png
        case .jpeg: .jpeg
        case .tiff: .tiff
        case .heif: .heic
        }
    }
    var title: String {
        switch self {
        case .png: "PNG"
        case .jpeg: "JPEG"
        case .tiff: "TIFF"
        case .heif: "HEIF"
        }
    }

    /// The format a file's extension names, if the lab writes it.
    init?(extension ext: String) {
        switch ext.lowercased() {
        case "jpg", "jpeg": self = .jpeg
        case "png": self = .png
        case "tif", "tiff": self = .tiff
        case "heic", "heif": self = .heif
        default: return nil
        }
    }

    /// The format of the last save or export, offered first next time; JPEG, which every screen and lab reads, at
    /// the first.
    static var last: OutputFormat {
        get { UserDefaults.standard.string(forKey: "outputFormat").flatMap { OutputFormat(rawValue: $0) } ?? .jpeg }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "outputFormat") }
    }
}

/// How a TIFF's pixels are stored: LZW, lossless and smaller, or none, for software that reads nothing else.
enum TIFFCompression: String, CaseIterable, Codable, Sendable {
    case lzw, none
    var title: String { self == .lzw ? "LZW" : "None" }
    /// The TIFF `Compression` tag ImageIO writes for it.
    var tag: Int { self == .lzw ? 5 : 1 }
    /// The choice last made; LZW at first.
    static var remembered: TIFFCompression {
        get { UserDefaults.standard.string(forKey: "qlick.tiffCompression").flatMap(TIFFCompression.init) ?? .lzw }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "qlick.tiffCompression") }
    }
}

/// How a save encodes the file: bits per channel, colour space, the JPEG and
/// HEIF qualities, the print resolution. `colorSpace` is the space the file
/// is in: ProPhoto RGB at 8 bits is already replaced by Adobe RGB
/// (`effectiveSpace`).
struct SaveSettings: Equatable, Codable, Sendable {
    /// As colour names them, which the engine takes.
    static let colorSpaces = ["sRGB", "Display P3", "Adobe RGB (1998)", "ProPhoto RGB"]
    /// ProPhoto RGB bands at 8 bits, so it needs 16; Adobe RGB stands in.
    static let prophoto = 3, prophotoFallback = 2
    static let qualityRange = 1...100
    /// HEIF stops at 95. Above it Apple's encoder turns nearly lossless and the file doubles (140 MB for a
    /// 60-megapixel photograph with its grain, twice its RAW) for nothing the eye sees.
    static let heifQualityRange = 1...95
    /// The qualities Print offers. HEIF's encoder works in steps (80 and 85 make the same file), so it offers only
    /// those that differ.
    static let jpegQualities = [100, 95, 92, 90, 85, 80, 70]
    static let heifQualities = [95, 92, 90, 85, 75, 60]
    static let defaultJPEGQuality = 92, defaultHEIFQuality = 90
    /// Print resolutions, in pixels per inch: written in the file, they change no pixel, only the size a page layout
    /// or a lab prints it at.
    static let resolutions = [240, 300, 360]
    static let defaultPPI = 300

    /// nil is the format's default: 16 for TIFF, 8 for PNG and JPEG.
    var bitDepth: Int? = nil
    var colorSpace = 0
    var jpegQuality = SaveSettings.defaultJPEGQuality
    /// HEIF's own quality, never the JPEG's.
    var heifQuality = SaveSettings.defaultHEIFQuality
    var ppi = SaveSettings.defaultPPI
    /// The finishing step's choices (`ExportFinisher`).
    var sharpening = OutputSharpening.none
    var sharpeningAmount = SharpeningAmount.standard
    var metadata = ExportMetadata.all
    /// A TIFF's compression; nil (settings from before the choice) is LZW.
    var tiffCompression: TIFFCompression? = nil
    var tiff: TIFFCompression { tiffCompression ?? .lzw }

    static func effectiveSpace(_ chosen: Int, bitDepth: Int) -> Int {
        let chosen = min(max(chosen, 0), colorSpaces.count - 1)
        return chosen == prophoto && bitDepth == 8 ? prophotoFallback : chosen
    }
    var spaceName: String { Self.colorSpaces[min(max(colorSpace, 0), Self.colorSpaces.count - 1)] }
    var isSRGB: Bool { colorSpace == 0 }

    /// What the EXIF `Software` tag says: the lab and its version.
    static var software: String { "Qlick Lab \(EditorModel.appVersion)" }

    /// The `save_options` of a save command.
    var json: JSONValue {
        var options: [String: JSONValue] = ["jpeg_quality": .number(Double(jpegQuality)), "color_space": .string(spaceName),
                                            "ppi": .number(Double(ppi)), "software": .string(Self.software)]
        if let bitDepth { options["bit_depth"] = .number(Double(bitDepth)) }
        options["tiff_compression"] = .string(tiff.rawValue)
        return .object(options)
    }
    /// The exporter's arguments.
    var arguments: [String] {
        ["--jpeg-quality", "\(jpegQuality)", "--color-space", spaceName, "--ppi", "\(ppi)", "--software", Self.software]
            + (bitDepth.map { ["--bit-depth", "\($0)"] } ?? []) + ["--tiff-compression", tiff.rawValue]
    }
    /// The quality of `format`'s file: JPEG's or HEIF's; nil for the lossless ones.
    func quality(of format: OutputFormat) -> Int? {
        switch format {
        case .jpeg: jpegQuality
        case .heif: heifQuality
        case .png, .tiff: nil
        }
    }
    /// The choices Print and the save panels remember, as they stand.
    static var remembered: SaveSettings { ExportChoices.remembered.settings }
    /// For the save panel's message; nil for sRGB in an sRGB preview. The
    /// preview develops in `previewSpace`; afterwards it follows this save.
    func summary(export: Bool, previewSpace: String) -> String? {
        let follows = spaceName == previewSpace ? "" : "; the preview then shows \(spaceName)"
        if export { return isSRGB && follows.isEmpty ? nil : "Develops in \(spaceName) and embeds its profile\(follows)" }
        if spaceName == previewSpace { return isSRGB ? nil : "Keeps the preview's \(spaceName) colours and embeds its profile" }
        return "Converts the \(previewSpace) preview to \(spaceName), clipping colours outside the smaller space\(follows)"
    }

    /// The colour space last picked, which may be ProPhoto RGB at 8 bits.
    static var chosenSpace: Int {
        get { UserDefaults.standard.string(forKey: "colorSpace").flatMap { colorSpaces.firstIndex(of: $0) } ?? 0 }
        set { UserDefaults.standard.set(colorSpaces[min(max(newValue, 0), colorSpaces.count - 1)], forKey: "colorSpace") }
    }
    /// The bit depth last picked for `format`; JPEG is always 8-bit. TIFF starts at 8 bits, what a lab prints from
    /// (about 110 MB for 60 megapixels); 16 bits, for retouching elsewhere, are about three times that.
    static func bitDepth(for format: OutputFormat) -> Int {
        switch format {
        case .jpeg: 8
        // The engine writes 16 bits, which the HEIF keeps 10 of.
        case .heif: 16
        case .png: UserDefaults.standard.integer(forKey: "bitDepth.png") == 16 ? 16 : 8
        case .tiff: UserDefaults.standard.integer(forKey: "bitDepth.tiff") == 16 ? 16 : 8
        }
    }
    static func setBitDepth(_ depth: Int, for format: OutputFormat) {
        if format != .jpeg, format != .heif { UserDefaults.standard.set(depth, forKey: "bitDepth.\(format.rawValue)") }
    }
    /// The quality last picked for `format` (JPEG or HEIF, each its own), within its range.
    static func quality(for format: OutputFormat) -> Int {
        let heif = format == .heif
        let range = heif ? heifQualityRange : qualityRange
        let q = UserDefaults.standard.integer(forKey: heif ? "heifQuality" : "jpegQuality")
        return range.contains(q) ? q : q > range.upperBound ? range.upperBound : heif ? defaultHEIFQuality : defaultJPEGQuality
    }
    static func setQuality(_ quality: Int, for format: OutputFormat) {
        switch format {
        case .jpeg: UserDefaults.standard.set(min(max(quality, qualityRange.lowerBound), qualityRange.upperBound), forKey: "jpegQuality")
        case .heif: UserDefaults.standard.set(min(max(quality, heifQualityRange.lowerBound), heifQualityRange.upperBound), forKey: "heifQuality")
        case .png, .tiff: break
        }
    }
    /// The print resolution last picked, in pixels per inch.
    static var ppi: Int {
        get { let ppi = UserDefaults.standard.integer(forKey: "qlick.exportPPI"); return (72...1200).contains(ppi) ? ppi : defaultPPI }
        set { UserDefaults.standard.set(newValue, forKey: "qlick.exportPPI") }
    }
}

/// The size a save or export is fitted to, like `Fit` in
/// `spektrafilm-io::resize`: full size, or a number of pixels on the long or
/// short edge of the finished file, border included. Never enlarged.
struct ExportSize: Equatable {
    enum Edge: String, CaseIterable {
        case full, long, short
        var title: String {
            switch self {
            case .full: "Original"
            case .long: "Long Edge"
            case .short: "Short Edge"
            }
        }
    }
    var edge: Edge
    var pixels: Int

    static let full = ExportSize(edge: .full, pixels: 2048)
    static let pixelRange = 16...65_535

    /// `photograph`'s pixels once fitted, never enlarged; zero stays zero.
    func fitted(_ photograph: CGSize) -> CGSize {
        guard photograph.width > 0, photograph.height > 0, edge != .full else { return photograph }
        let side = edge == .long ? max(photograph.width, photograph.height) : min(photograph.width, photograph.height)
        let scale = min(1, CGFloat(pixels) / max(side, 1))
        return CGSize(width: (photograph.width * scale).rounded(), height: (photograph.height * scale).rounded())
    }

    /// The `fit` of a save command; nil at full size.
    var json: JSONValue? {
        switch edge {
        case .full: nil
        case .long: .object(["long_edge": .number(Double(pixels))])
        case .short: .object(["short_edge": .number(Double(pixels))])
        }
    }
    /// The exporter's arguments.
    var arguments: [String] {
        switch edge {
        case .full: []
        case .long: ["--long-edge", "\(pixels)"]
        case .short: ["--short-edge", "\(pixels)"]
        }
    }
    /// For the save panel's message; nil at full size.
    var summary: String? {
        edge == .full ? nil : "Fits \(pixels) px on the \(edge == .long ? "long" : "short") edge"
    }

    /// The size of the last save or export, offered first next time.
    static var last: ExportSize {
        get {
            let defaults = UserDefaults.standard
            let edge = defaults.string(forKey: "exportEdge").flatMap(Edge.init) ?? .full
            let pixels = defaults.integer(forKey: "exportEdgePixels")
            return ExportSize(edge: edge, pixels: pixelRange.contains(pixels) ? pixels : full.pixels)
        }
        set {
            UserDefaults.standard.set(newValue.edge.rawValue, forKey: "exportEdge")
            UserDefaults.standard.set(newValue.pixels, forKey: "exportEdgePixels")
        }
    }

    /// What a Size field's text means: its digits, or the default when there
    /// are none, clamped to the range. The field's formatter doesn't enforce
    /// the range while typing, so partial entries such as "2" stay in the
    /// field and this settles the value.
    static func pixels(from text: String) -> Int {
        let value = Int(text.filter(\.isNumber)) ?? full.pixels
        return min(max(value, pixelRange.lowerBound), pixelRange.upperBound)
    }
}
