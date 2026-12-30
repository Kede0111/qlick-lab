import SwiftUI

/// The lab scanner's settings (`lab_scan`), in place of the print's when the film goes to the Frontier: the
/// operator's keys, then the tone, as a minilab operator sets them frame by frame.
enum ScannerSettings {
    static let auto = "lab_scan.auto"
    static let contrast = "lab_scan.contrast"
    static let midtoneContrast = "lab_scan.midtone_contrast"
    static let highlights = "lab_scan.highlights"
    static let shadows = "lab_scan.shadows"
    static let hypertone = "lab_scan.hypertone"
    static let keys = ["c", "m", "y", "d"].map { "lab_scan.keys.\($0)" }
    static let paths = [auto, contrast, midtoneContrast, highlights, shadows, hypertone] + keys
    /// The farthest a key goes, in clicks.
    static let keyReach = 30.0

    /// The Frontier's own HyperTone for this film, when the photograph leaves it.
    @MainActor static func defaultHypertone(_ model: EditorModel) -> Double { model.filmIsBW ? 0.30 : 0.35 }

    @MainActor static func edited(_ model: EditorModel) -> Bool { paths.contains { model.isModified($0) } }
}

/// The operator's keys of a photograph a film develops: on the finished print, last of all, as on a lab's scan of it; or
/// the scanner's own while it reads the negative in place of a paper. One set at a time: the other waits.
enum PrintKeys {
    static let print = ["c", "m", "y", "d"].map { "post.keys.\($0)" }
    static let names = ["Cyan", "Magenta", "Yellow", "Density"]

    static func paths(_ state: EditState, stocks: [Stock]) -> [String] { state.scannerReads(stocks) ? ScannerSettings.keys : print }
    @MainActor static func paths(_ model: EditorModel) -> [String] { paths(model.state, stocks: model.stocks) }
    /// Black and white film has density alone, unless a colour was already set.
    @MainActor static func colored(_ model: EditorModel) -> Bool { !model.filmIsBW || paths(model).dropLast().contains(where: model.isModified) }
}

extension EditState {
    /// The lab's scanner reads the negative: chosen in place of a paper, with a film to read that isn't a slide.
    func scannerReads(_ stocks: [Stock]) -> Bool {
        guard !isScan, !params["io.scan_film"].bool, !params["io.no_film"].bool else { return false }
        return stocks.first { $0.paper && $0.id == paper }?.scanner == true && stocks.first { !$0.paper && $0.id == film }?.positive != true
    }
}

/// The Frontier's keys at the head of Develop: all four, or density alone where there is no colour to set.
struct FrontierSection: View {
    let model: EditorModel
    let paths: [String]
    let colored: Bool

    var body: some View {
        InkSection(title: "Frontier", edited: (colored ? paths : [paths[3]]).contains(where: model.isModified), tool: AnyView(FrontierPadButton(pad: model.lab.frontierPad))) {
            ScannerKeys(model: model, paths: paths, colored: colored)
        }
    }
}

struct ScannerSection: View {
    let model: EditorModel
    /// A slide: the scanner reads it as it is, and its settings wait.
    var skipped = false

    var body: some View {
        InkSection(title: "Frontier", edited: ScannerSettings.edited(model), skipped: skipped ? "skipped" : nil,
                   tool: skipped ? nil : AnyView(FrontierPadButton(pad: model.lab.frontierPad))) {
            rows.disabled(skipped).opacity(skipped ? 0.4 : 1)
        }
    }

    @ViewBuilder private var rows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ChoiceRow(title: "Auto", items: [.option("Off", tag: "off"), .option("Density", tag: "density"), .option("Colour", tag: "color")],
                      selection: model.value(ScannerSettings.auto).string, changed: model.isModified(ScannerSettings.auto),
                      help: "Off: the exposure as it is · Density: each frame's brightness · Colour: its cast too") {
                model.set(ScannerSettings.auto, .string($0))
            }
            .resettable(model, ScannerSettings.auto)
            ScannerKeys(model: model)
            SliderRow(model: model, title: "Contrast", path: ScannerSettings.contrast, range: -5...5, step: 1)
            SliderRow(model: model, title: "Midtone contrast", path: ScannerSettings.midtoneContrast, range: -5...5, step: 1)
            SliderRow(model: model, title: "Highlights", path: ScannerSettings.highlights, range: -4...4, step: 1)
            SliderRow(model: model, title: "Shadows", path: ScannerSettings.shadows, range: -4...4, step: 1)
            hypertone
        }
    }

    /// Left as the Frontier's own until moved: the value is null in the edit.
    private var hypertone: some View {
        let path = ScannerSettings.hypertone
        let standard = ScannerSettings.defaultHypertone(model)
        let value = Binding<Double>(get: { model.value(path).scannerNumber ?? standard },
                                    set: { model.set(path, .number(EditorModel.snap($0, to: 0...1, step: 0.01))) })
        return LabeledSlider(title: "HyperTone", value: value, range: 0...1, step: 0.01, defaultValue: standard,
                             modified: model.isModified(path), reset: { model.resetValue(path) },
                             editing: { $0 ? model.beginInteraction() : model.endInteraction() },
                             help: ControlHelp.text(path))
    }
}

/// The Frontier's keys on the photograph in Develop: a film's, or a lab's scan's.
struct ScannerKeys: View {
    let model: EditorModel
    /// The C, M, Y and D settings the keys press.
    var paths = ScannerSettings.keys
    var colored = true

    var body: some View {
        FrontierBoard(pad: model.lab.frontierPad, colored: colored, clicks: FrontierBoard.clicks(model, paths)) { model.setFrontier($0, paths) }
            .padding(.horizontal, Theme.Size.gutter)
            .padding(.vertical, 8)
    }
}

private extension JSONValue {
    /// The number, or nil when it is something else (null: left to the scanner).
    var scannerNumber: Double? { if case .number(let v) = self { return v }; return nil }
}
