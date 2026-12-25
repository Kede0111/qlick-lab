// Qlick Lab — GPL-3.0-only.
import AppKit
import Observation
import SwiftUI

/// The file an export or a save makes, as chosen: one set of choices, for Print (which remembers each as it's made)
/// and for the save panels (which remember theirs once the file is saved).
struct ExportChoices: Equatable {
    var format: OutputFormat
    /// Each lossless format's own bit depth.
    var depths: [OutputFormat: Int]
    /// JPEG's and HEIF's qualities, each its own.
    var qualities: [OutputFormat: Int]
    /// The colour space picked, which may be ProPhoto RGB at 8 bits; `space` is the one the file gets.
    var chosenSpace: Int
    var size: ExportSize
    var sharpening: OutputSharpening
    var sharpeningAmount: SharpeningAmount
    var metadata: ExportMetadata
    var tiffCompression: TIFFCompression

    /// The choices last made.
    static var remembered: ExportChoices {
        ExportChoices(format: .last, depths: [.png: SaveSettings.bitDepth(for: .png), .tiff: SaveSettings.bitDepth(for: .tiff)],
                      qualities: [.jpeg: SaveSettings.quality(for: .jpeg), .heif: SaveSettings.quality(for: .heif)],
                      chosenSpace: SaveSettings.chosenSpace, size: .last, sharpening: .remembered, sharpeningAmount: .remembered,
                      metadata: .remembered, tiffCompression: .remembered)
    }

    /// Stores the choices for the next export.
    func remember() {
        OutputFormat.last = format
        for (format, depth) in depths { SaveSettings.setBitDepth(depth, for: format) }
        for (format, quality) in qualities { SaveSettings.setQuality(quality, for: format) }
        SaveSettings.chosenSpace = chosenSpace
        ExportSize.last = size
        OutputSharpening.remembered = sharpening
        SharpeningAmount.remembered = sharpeningAmount
        ExportMetadata.remembered = metadata
        TIFFCompression.remembered = tiffCompression
    }

    /// The format's bits per channel: JPEG's 8, the 16 a HEIF keeps 10 of, or the depth picked.
    var bitDepth: Int { depths[format] ?? (format == .heif ? 16 : 8) }
    /// The file's quality; nil for the lossless formats.
    var quality: Int? { qualities[format] }
    /// The colour space the file gets: Adobe RGB stands in for ProPhoto RGB at 8 bits, which would band.
    var space: Int { SaveSettings.effectiveSpace(chosenSpace, bitDepth: bitDepth) }

    var settings: SaveSettings {
        SaveSettings(bitDepth: bitDepth, colorSpace: space, jpegQuality: qualities[.jpeg] ?? SaveSettings.defaultJPEGQuality,
                     heifQuality: qualities[.heif] ?? SaveSettings.defaultHEIFQuality, ppi: SaveSettings.ppi, sharpening: sharpening,
                     sharpeningAmount: sharpeningAmount, metadata: metadata, tiffCompression: tiffCompression)
    }
}

// MARK: The rows

/// The file's format, then what that format lets one choose: its bit depth and compression, or its quality.
struct ExportFormatRows: View {
    @Binding var choices: ExportChoices

    var body: some View {
        let format = choices.format
        ChoiceRow(title: "Format", items: OutputFormat.allCases.map { .option($0.title, tag: $0.rawValue) }, selection: format.rawValue,
                  help: "The file the export makes") { tag in
            if let next = OutputFormat(rawValue: tag) { choices.format = next }
        }
        if let quality = choices.quality {
            let steps = format == .heif ? SaveSettings.heifQualities : SaveSettings.jpegQualities
            ChoiceRow(title: "Quality", items: steps.map { .option("\($0)", tag: "\($0)") }, selection: "\(quality)",
                      help: "Higher keeps more detail, in a larger file.") { tag in
                choices.qualities[format] = Int(tag) ?? SaveSettings.defaultJPEGQuality
            }
        } else {
            ChoiceRow(title: "Bit depth", items: [.option("8 bits", tag: "8"), .option("16 bits", tag: "16")], selection: "\(choices.bitDepth)",
                      help: "8 bits to print; 16 bits for retouching, in a larger file.") { tag in
                choices.depths[format] = Int(tag) ?? 8
            }
            if format == .tiff {
                ChoiceRow(title: "Compression", items: TIFFCompression.allCases.map { .option($0.title, tag: $0.rawValue) },
                          selection: choices.tiffCompression.rawValue, changed: choices.tiffCompression != .lzw,
                          help: "LZW is lossless and smaller; None for software that reads only uncompressed TIFFs.") { tag in
                    choices.tiffCompression = TIFFCompression(rawValue: tag) ?? .lzw
                }
            }
        }
    }
}

struct ExportSharpeningRow: View {
    @Binding var choices: ExportChoices

    var body: some View {
        ChoiceRow(title: "Sharpen for", items: OutputSharpening.allCases.map { .option($0.title, tag: $0.rawValue) },
                  selection: choices.sharpening.rawValue, changed: choices.sharpening != .none,
                  help: "Sharpens the file for screen or paper.") { tag in
            if let next = OutputSharpening(rawValue: tag) { choices.sharpening = next }
        }
    }
}

/// The size the finished file is fitted to: Original, or a number of pixels on one edge, with `more` under it.
struct ExportSizeRows<More: View>: View {
    let size: ExportSize
    /// Why the number typed can't be used.
    var error: String?
    let chooseEdge: (ExportSize.Edge) -> Void
    /// Applies a typed number; false keeps the typing for correction.
    let commit: (Int) -> Bool
    /// Takes the number at every key, and answers the one it kept (`PixelField.typing`).
    var typing: ((String) -> Int)?
    @ViewBuilder let more: More

    var body: some View {
        ChoiceRow(title: "Size", items: ExportSize.Edge.allCases.map { .option($0.title, tag: $0.rawValue) },
                  selection: size.edge.rawValue, changed: size.edge != .full,
                  help: "Original keeps the photograph’s pixels; Long and Short Edge fit the print to a size.") { tag in
            if let edge = ExportSize.Edge(rawValue: tag) { chooseEdge(edge) }
        }
        if size.edge != .full {
            RevealedRows {
                NumberRow(title: size.edge == .long ? "Long edge" : "Short edge", unit: "px", error: error != nil,
                          help: "The print's pixels on that edge, border included.") {
                    PixelField(title: "Pixels", value: size.pixels, error: error != nil, typing: typing, commit: commit)
                }
                more
                if let error { HintText(error, warning: true) }
            }
        }
    }
}

// MARK: The save panels

/// Several photographs' file names, and what happens to a file already there; remembered.
struct BatchFileNames: Equatable {
    var naming: BatchNaming
    var custom: String
    var existing: BatchExisting

    static var remembered: BatchFileNames {
        let defaults = UserDefaults.standard
        return BatchFileNames(naming: defaults.string(forKey: "batchNaming").flatMap(BatchNaming.init) ?? .nameFilm,
                          custom: defaults.string(forKey: "batchCustomName") ?? "{name}_{film}",
                          existing: defaults.string(forKey: "batchExisting").flatMap(BatchExisting.init) ?? .number)
    }
    func remember() {
        let defaults = UserDefaults.standard
        defaults.set(naming.rawValue, forKey: "batchNaming")
        defaults.set(custom, forKey: "batchCustomName")
        defaults.set(existing.rawValue, forKey: "batchExisting")
    }
}

/// A save panel's choices: Print's own rows, on choices kept apart until the file is saved, and what only an export
/// asks (its engine, its metadata, several photographs' names). Changing the format restricts the panel to that type,
/// which also rewrites the extension in the name field; changing anything updates the message.
@MainActor @Observable final class ExportPanelChoices {
    var choices = ExportChoices.remembered { didSet { if choices != oldValue { changed(formatToo: choices.format != oldValue.format) } } }
    /// nil for Save Preview.
    var engine: ExportEngine? { didSet { if engine != oldValue { changed() } } }
    /// nil for one photograph, named in the panel itself.
    var names: BatchFileNames? { didSet { if names != oldValue { changed() } } }
    /// The first photograph's name, with the names' choices and a format.
    @ObservationIgnored private let example: (BatchFileNames, OutputFormat) -> String
    /// Moved when the example's photograph is read again.
    private var exampleRevision = 0
    var exampleName: String? { _ = exampleRevision; return names.map { example($0, choices.format) } }

    /// The photograph's pixels before the size is fitted, border included, for the file's estimated weight; zero
    /// when unknown (a batch), and the message then says none.
    @ObservationIgnored var photograph = CGSize.zero { didSet { refreshMessage() } }
    @ObservationIgnored private let callerMessage: (ExportEngine?, ExportSize, SaveSettings) -> String
    @ObservationIgnored private weak var panel: NSSavePanel?
    /// A folder chooser picks no file type.
    @ObservationIgnored private let restrictsType: Bool
    @ObservationIgnored private var host: NSHostingView<ExportPanelRows>?

    init(panel: NSSavePanel, engine: ExportEngine?, names: BatchFileNames? = nil, restrictsType: Bool = true,
         example: @escaping (BatchFileNames, OutputFormat) -> String = { _, _ in "" },
         message: @escaping (ExportEngine?, ExportSize, SaveSettings) -> String) {
        self.panel = panel
        self.engine = engine
        self.names = names
        self.restrictsType = restrictsType
        self.example = example
        callerMessage = message
        let host = NSHostingView(rootView: ExportPanelRows(panel: self))
        host.setFrameSize(host.fittingSize)
        self.host = host
        panel.accessoryView = host
        // Print's rows are drawn light on dark, whatever the Mac's appearance.
        panel.appearance = NSAppearance(named: .darkAqua)
        changed(formatToo: true)
    }

    /// The caller's message, then the file's estimated weight.
    var message: String {
        let save = choices.settings, text = callerMessage(engine, choices.size, save)
        guard let estimate = ExportEstimate.text(format: choices.format, save: save, pixels: choices.size.fitted(photograph)) else { return text }
        return text + " About \(estimate)."
    }
    func refreshMessage() { panel?.message = message }
    func refreshExample() { exampleRevision += 1 }

    /// Stores the choices for the next export.
    func remember() {
        choices.remember(); names?.remember()
        if let engine { ExportEngine.selected = engine }
    }

    private func changed(formatToo: Bool = false) {
        if formatToo, restrictsType { panel?.allowedContentTypes = [choices.format.type] }
        refreshMessage()
        // The rows shown depend on the choices: the panel makes room for them once they're laid out.
        DispatchQueue.main.async { [weak self] in
            guard let host = self?.host, host.frame.size != host.fittingSize else { return }
            host.setFrameSize(host.fittingSize)
        }
    }
}

struct ExportPanelRows: View {
    @Bindable var panel: ExportPanelChoices

    var body: some View {
        let choices = panel.choices
        VStack(alignment: .leading, spacing: 0) {
            ExportFormatRows(choices: $panel.choices)
            // ProPhoto RGB needs 16 bits; 8 bits would band.
            let spaces = SaveSettings.colorSpaces.filter { choices.bitDepth == 16 || $0 != SaveSettings.colorSpaces[SaveSettings.prophoto] }
            ChoiceRow(title: "Colour space", items: spaces.map { .option($0, tag: $0) }, selection: SaveSettings.colorSpaces[choices.space],
                      changed: choices.space != 0, help: "The print’s colour space and ICC profile.") { tag in
                panel.choices.chosenSpace = SaveSettings.colorSpaces.firstIndex(of: tag) ?? 0
            }
            ExportSizeRows(size: choices.size, chooseEdge: { panel.choices.size.edge = $0 }, commit: { _ in true }, typing: { text in
                panel.choices.size.pixels = ExportSize.pixels(from: text)
                return panel.choices.size.pixels
            }) {}
            ExportSharpeningRow(choices: $panel.choices)
            if choices.sharpening != .none {
                ChoiceRow(title: "Strength", items: SharpeningAmount.allCases.map { .option($0.title, tag: $0.rawValue) },
                          selection: choices.sharpeningAmount.rawValue, changed: choices.sharpeningAmount != .standard) { tag in
                    panel.choices.sharpeningAmount = SharpeningAmount(rawValue: tag) ?? .standard
                }
            }
            ChoiceRow(title: "Metadata", items: ExportMetadata.allCases.map { .option($0.title, tag: $0.rawValue) },
                      selection: choices.metadata.rawValue, changed: choices.metadata != .all, help: "The camera information the file keeps.") { tag in
                panel.choices.metadata = ExportMetadata(rawValue: tag) ?? .all
            }
            if let engine = panel.engine {
                ChoiceRow(title: "Engine", items: ExportEngine.allCases.map { .option($0.title, tag: $0.rawValue) }, selection: engine.rawValue,
                          help: "Reference is the most precise; Fast looks the same, quicker.") { tag in
                    panel.engine = ExportEngine(rawValue: tag) ?? .reference
                }
            }
            if let names = panel.names { batchRows(names) }
        }
        .padding(.vertical, 8)
        .frame(width: Theme.Size.inspectorSmallest)
        .environment(\.colorScheme, .dark)
    }

    @ViewBuilder private func batchRows(_ names: BatchFileNames) -> some View {
        ChoiceRow(title: "File name", items: BatchNaming.allCases.map { .option($0.title, tag: $0.rawValue) }, selection: names.naming.rawValue) { tag in
            panel.names?.naming = BatchNaming(rawValue: tag) ?? .nameFilm
        }
        if names.naming == .custom {
            TextField("{name}_{film}", text: Binding(get: { names.custom }, set: { panel.names?.custom = $0 }))
                .textFieldStyle(.plain).font(Theme.ui(12)).foregroundStyle(Theme.paper).multilineTextAlignment(.trailing)
                .padding(.horizontal, Theme.Size.gutter).frame(height: Theme.Size.row)
                .help("{name} is the photograph’s name, {film} the film’s.")
                .accessibilityLabel("Custom file name")
        }
        ReadoutRow(title: "Example", value: panel.exampleName ?? "")
        ChoiceRow(title: "If a file exists", items: BatchExisting.allCases.map { .option($0.title, tag: $0.rawValue) }, selection: names.existing.rawValue) { tag in
            panel.names?.existing = BatchExisting(rawValue: tag) ?? .number
        }
    }
}
