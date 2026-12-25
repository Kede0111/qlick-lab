import SwiftUI

/// The print's one size, in Print. The file's size (full, or so many pixels on the long or the short edge,
/// border included: `ExportSize`), and, on the long edge, whether the film develops at that size, so grain and
/// halation are laid at the print's scale (the photograph's `photo_long_side_px`). Reads only its own parameters, the
/// crop and the source's size, so other edits don't redraw it.
struct ImageSizeSection: View {
    let model: EditorModel
    @Binding var revision: Int
    @State private var size = ExportSize.last
    @State private var fieldError: String?

    var body: some View {
        let params: JSONValue = .object(["io": .object(["photo_long_side_px": model.value(ImageSize.targetPath)])])
        let mode = ImageSize.mode(of: params)
        let source = model.sourceSize
        let working = source == .zero ? CGSize.zero : ImageSize.working(source: source, params: params, crop: model.crop)
        let photograph = model.crop.size(of: working)
        InkSection(title: "Image Size", edited: model.isModified(ImageSize.targetPath) || size.edge != .full) {
            ExportSizeRows(size: size, error: fieldError, chooseEdge: { edge in
                fieldError = nil
                size.edge = edge; ExportSize.last = size; revision += 1
                // Developing at the print's size only makes sense on the long edge.
                if edge != .long, mode != .original { model.chooseImageSize(.original) }
            }, commit: { pixels in
                guard ExportSize.pixelRange.contains(pixels) else {
                    fieldError = "Enter a whole number from \(ExportSize.pixelRange.lowerBound) to \(ExportSize.pixelRange.upperBound.formatted(.number.locale(.lab))) px."
                    return false
                }
                fieldError = nil
                size.pixels = pixels; ExportSize.last = size; revision += 1
                if mode == .longestSide { fieldError = model.setLongestSide(pixels) }
                return fieldError == nil
            }) {
                if size.edge == .long {
                    TickRow(title: "Develop at this size", isOn: Binding(get: { mode == .longestSide }, set: { on in
                                fieldError = on ? model.setLongestSide(size.pixels) : nil
                                if !on { model.chooseImageSize(.original) }
                            }), changed: mode == .longestSide,
                            help: "Grain and halation at the print’s size.")
                }
            }
            // Verbatim, so pixel counts read like the status bar's, without grouping.
            ReadoutRow(title: "Developed", value: photograph == .zero ? "—" : "\(Int(photograph.width)) × \(Int(photograph.height)) · \(ImageSize.megapixels(photograph)) MP",
                       help: model.previewScale < 1 && model.image != nil
                           ? "The developed photograph, before the border. The preview shows \(EditorModel.percent(model.previewScale)) of these pixels; exports develop all of them."
                           : "The developed photograph, before the border.")
            // The print's resolution, written in the file; it changes no pixel, only the size it prints at.
            let ppi = SaveSettings.ppi
            ChoiceRow(title: "Resolution", items: SaveSettings.resolutions.map { .option("\($0) ppi", tag: "\($0)") }, selection: "\(ppi)",
                      changed: ppi != SaveSettings.defaultPPI,
                      help: "Written in the file. Changes no pixel.") { tag in
                SaveSettings.ppi = Int(tag) ?? SaveSettings.defaultPPI; revision += 1
            }
            let printed = size.fitted(photograph)
            ReadoutRow(title: "Prints at", value: printed == .zero ? "—" : Self.printSize(printed, ppi: ppi),
                       help: "The print’s size at this resolution, before the border.")
            if ImageSize.exceedsLimit(working: working, source: source) {
                HintText(ImageSize.limitMessage(working: working), warning: true)
            }
        }
    }
}

extension ImageSizeSection {
    /// "80.7 × 53.6 cm": `pixels` at `ppi`.
    static func printSize(_ pixels: CGSize, ppi: Int) -> String {
        let cm = { (px: CGFloat) in (Double(px) / Double(max(ppi, 1)) * 2.54).formatted(.number.locale(.lab).precision(.fractionLength(1))) }
        return "\(cm(pixels.width)) × \(cm(pixels.height)) cm"
    }
}

/// Export, pinned to the foot of the Output tab: what an export makes, over
/// the yellow button (§4.11). A batch's progress is in the status line.
struct ExportFoot: View {
    let model: EditorModel

    var body: some View {
        VStack(spacing: 8) {
            Text(Self.summary(photo: model.photoSize))
                .font(Theme.serif(14, italic: true)).foregroundStyle(Theme.label).lineLimit(1)
            Button(model.exportTitle, action: model.exportPanel)
                .buttonStyle(PencilButtonStyle())
                .disabled(!model.canExport || model.cropping)
                .inkFocus(activate: { if model.canExport && !model.cropping { model.exportPanel() } })
                .help(model.exportTitle == "Export Photograph…" ? "Export photograph (⌘S)" : "Export the selected photographs (⌘S)")
        }
        .padding(.horizontal, Theme.Size.gutter)
        .padding(.top, 11)
        .padding(.bottom, 16)
        .overlay(alignment: .top) { InkRule() }
    }

    /// "3984 × 2656 · JPEG 92 · sRGB · ≈ 8 MB": the photograph's size,
    /// then the format and colour space the save panel will offer first, and
    /// the file's estimated weight.
    static func summary(photo: CGSize, format: OutputFormat = .last, quality: Int? = nil, chosenSpace: Int = SaveSettings.chosenSpace,
                        fit: ExportSize = .last) -> String {
        let depth = SaveSettings.bitDepth(for: format)
        let quality = quality ?? SaveSettings.quality(for: format)
        let kind = switch format {
        case .jpeg: "JPEG \(quality)"
        case .png: "PNG \(depth)-bit"
        case .tiff: "TIFF \(depth)-bit"
        case .heif: "HEIF \(quality)"
        }
        let space = SaveSettings.colorSpaces[SaveSettings.effectiveSpace(chosenSpace, bitDepth: format == .jpeg ? 8 : depth)]
        // The size the export fits it to (Print's File › Size), never enlarged.
        let fitted = fit.fitted(photo)
        let size = photo == .zero ? nil : "\(Int(fitted.width)) × \(Int(fitted.height))"
        var save = SaveSettings.remembered
        save.bitDepth = depth
        if format == .heif { save.heifQuality = quality } else if format == .jpeg { save.jpegQuality = quality }
        let weight = ExportEstimate.text(format: format, save: save, pixels: fitted).map { "≈ \($0)" }
        return ([size, kind, space, weight].compactMap { $0 }).joined(separator: " · ")
    }
}
