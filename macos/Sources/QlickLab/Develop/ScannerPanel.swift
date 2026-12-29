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

struct ScannerSection: View {
    let model: EditorModel
    /// A slide: the scanner reads it as it is, and its settings wait.
    var skipped = false

    var body: some View {
        InkSection(title: "Frontier", edited: ScannerSettings.edited(model), skipped: skipped ? "skipped" : nil) {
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

/// The operator's keys: cyan, magenta, yellow and density, a key up and a key down each, the clicks between.
struct ScannerKeys: View {
    let model: EditorModel
    /// The C, M, Y and D settings the keys press: a film's scan's, or a lab's scan's.
    var paths = ScannerSettings.keys

    private static let channels: [(letter: String, name: String)] = [("C", "Cyan"), ("M", "Magenta"), ("Y", "Yellow"), ("D", "Density")]

    var body: some View {
        HStack(spacing: 10) {
            ForEach(Array(Self.channels.enumerated()), id: \.offset) { index, channel in
                column(path: paths[index], letter: channel.letter, name: channel.name)
                    .help("\(channel.name) · ⇧-click: 3 · double-click: 0")
                if index == 2 { Rectangle().fill(Theme.line).frame(width: 1).padding(.vertical, 6) }
            }
        }
        .padding(.horizontal, Theme.Size.gutter)
        .padding(.vertical, 8)
    }

    private func column(path: String, letter: String, name: String) -> some View {
        let clicks = model.value(path).scannerNumber ?? 0
        return VStack(spacing: 5) {
            ScannerKey(label: "+\(letter)") { press(path, $0 ? 3 : 1) }
                .accessibilityLabel("More \(name.lowercased())")
            Text(Self.format(clicks))
                .font(Theme.serif(14.5, weight: clicks == 0 ? 400 : 700))
                .foregroundStyle(clicks == 0 ? Theme.dim : Theme.accent)
                .monospacedDigit()
                .frame(maxWidth: .infinity)
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { model.set(path, .number(0)) }
                .accessibilityLabel(name)
                .accessibilityValue(Self.format(clicks))
            ScannerKey(label: "−\(letter)") { press(path, $0 ? -3 : -1) }
                .accessibilityLabel("Less \(name.lowercased())")
        }
        .frame(maxWidth: .infinity)
    }

    private func press(_ path: String, _ step: Double) { Self.press(model, path, step) }

    @MainActor static func press(_ model: EditorModel, _ path: String, _ step: Double) {
        let reach = ScannerSettings.keyReach
        let next = Swift.min(Swift.max((model.value(path).scannerNumber ?? 0) + step, -reach), reach)
        model.set(path, .number(next))
    }

    static func format(_ clicks: Double) -> String {
        if abs(clicks) < 1e-4 { return "0" }
        let rounded = clicks.rounded()
        let text = abs(clicks - rounded) < 0.05 ? String(Int(rounded.magnitude)) : String(format: "%.1f", clicks.magnitude)
        return (clicks > 0 ? "+" : "−") + text
    }
}

/// The density key alone, for a scan in black and white: lighter, the clicks, denser.
struct ScannerDensityKeys: View {
    let model: EditorModel
    let path: String

    var body: some View {
        let clicks = model.value(path).scannerNumber ?? 0
        HStack(spacing: 8) {
            RowLabel(title: "Density")
            Spacer(minLength: 8)
            ScannerKey(label: "−D") { ScannerKeys.press(model, path, $0 ? -3 : -1) }.frame(width: 52).accessibilityLabel("Less density")
            Text(ScannerKeys.format(clicks))
                .font(Theme.serif(14.5, weight: clicks == 0 ? 400 : 700)).monospacedDigit()
                .foregroundStyle(clicks == 0 ? Theme.dim : Theme.accent)
                .frame(width: 34).contentShape(Rectangle())
                .onTapGesture(count: 2) { model.set(path, .number(0)) }
                .accessibilityLabel("Density").accessibilityValue(ScannerKeys.format(clicks))
            ScannerKey(label: "+D") { ScannerKeys.press(model, path, $0 ? 3 : 1) }.frame(width: 52).accessibilityLabel("More density")
        }
        .padding(.horizontal, Theme.Size.gutter).padding(.vertical, 8)
        .help("Density · ⇧-click: 3 · double-click: 0")
    }
}

/// One key of the operator's board: a raised cap that sinks when pressed.
struct ScannerKey: View {
    let label: String
    /// Whether Shift was held.
    let press: (Bool) -> Void

    var body: some View {
        Button { press(NSEvent.modifierFlags.contains(.shift)) } label: {
            Text(label).font(Theme.ui(11.5, weight: .medium))
        }
        .buttonStyle(ScannerKeyStyle())
    }
}

struct ScannerKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        configuration.label
            .foregroundStyle(pressed ? Theme.onAccent : Theme.paper)
            .frame(maxWidth: .infinity, minHeight: 26)
            .background(RoundedRectangle(cornerRadius: 5).fill(pressed ? Theme.accent : Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line, lineWidth: 1))
            .offset(y: pressed ? 1 : 0)
            .contentShape(Rectangle())
    }
}

private extension JSONValue {
    /// The number, or nil when it is something else (null: left to the scanner).
    var scannerNumber: Double? { if case .number(let v) = self { return v }; return nil }
}
