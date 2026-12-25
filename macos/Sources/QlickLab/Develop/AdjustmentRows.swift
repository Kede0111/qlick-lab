import SwiftUI

struct AdjustmentControl: View {
    let model: EditorModel
    let adjustment: Adjustment

    var body: some View {
        switch adjustment {
        case .toggle(let title, let path):
            TickRow(title: title, isOn: model.toggle(path), changed: model.isModified(path), help: ControlHelp.text(path))
                .resettable(model, path)
        case .choice(let title, let path, let options):
            ChoiceRow(title: title, items: options.map { .option(optionTitle($0), tag: $0) }, selection: model.value(path).string,
                      changed: model.isModified(path), help: ControlHelp.text(path)) { model.set(path, .string($0)) }
                .resettable(model, path)
        case .slider(_, PrintTone.printExposure, _, _):
            PrintExposureRow(model: model)
        case .slider(let title, let path, let range, let step):
            SliderRow(model: model, title: title, path: path, range: range, step: step)
        case .stockSlider(let title, let path, let index, let range, let step, let bwTitle):
            if !model.filmIsBW || bwTitle != nil {
                LabeledSlider(title: model.filmIsBW ? bwTitle ?? title : title,
                              value: model.stockNumber(path, index, range: range, step: step), range: range, step: step,
                              defaultValue: model.stockDefault(path, index), modified: model.isStockModified(path, index),
                              reset: { model.resetStock(path, index) },
                              editing: { $0 ? model.beginInteraction() : model.endInteraction() },
                              help: ControlHelp.text(path))
            }
        case .balancePrint(let title, let help):
            HStack {
                Spacer()
                Button { model.balancePrint() } label: {
                    if model.balancingPrint {
                        VStack(spacing: 2) {
                            Text("Balancing").italic()
                            RunningLine().frame(width: 44)
                        }
                    } else {
                        Text(title)
                    }
                }
                .buttonStyle(OutlinedButtonStyle())
                .disabled(!model.canBalancePrint)
                .inkFocus(activate: { if model.canBalancePrint { model.balancePrint() } })
                .help(help)
            }
            .padding(.horizontal, Theme.Size.gutter)
            .padding(.vertical, 4)
        case .filterLink(let help):
            ChoiceRow(title: "Shifts move", items: FilterLink.allCases.map { .option($0.title, tag: $0.rawValue) },
                      selection: model.filterLink.rawValue, help: help) { model.filterLink = FilterLink(rawValue: $0) ?? .separate }
        }
    }
}

/// Tone on the print's first row: Auto, which meters the negative and sets the grade and the time as a printer does
/// before the first strip.
struct PrintToneHead: View {
    let model: EditorModel

    var body: some View {
        HStack {
            Spacer()
            Button { model.autoPrint() } label: {
                if model.printMeterAsked != nil {
                    VStack(spacing: 2) {
                        Text("Metering").italic()
                        RunningLine().frame(width: 44)
                    }
                } else {
                    Text("Auto")
                }
            }
            .buttonStyle(OutlinedButtonStyle())
            .disabled(!model.canAutoPrint)
            .inkFocus(activate: { if model.canAutoPrint { model.autoPrint() } })
            .help(PrintTone.autoHelp)
        }
        .padding(.horizontal, Theme.Size.gutter)
        .padding(.vertical, 4)
    }
}

/// The enlarger's time in stops: Tone's, the lab's one control for the print's exposure, and Enlarger's, which follows it.
struct PrintExposureRow: View {
    let model: EditorModel

    var body: some View {
        let path = PrintTone.printExposure
        LabeledSlider(title: "Print exposure",
                      value: Binding(get: { model.printStops }, set: { model.setPrintStops($0) }),
                      range: PrintTone.stopsRange, step: PrintTone.stopsStep, defaultValue: PrintTone.stops(ofMultiplier: model.defaults[path].double),
                      modified: model.isModified(path), reset: { model.resetValue(path) },
                      editing: { $0 ? model.beginInteraction() : model.endInteraction() },
                      help: PrintTone.printExposureHelp)
    }
}

struct SliderRow: View {
    let model: EditorModel
    let title: String
    let path: String
    let range: ClosedRange<Double>
    let step: Double

    var body: some View {
        let linked = path == FilterLink.magenta || path == FilterLink.yellow
        LabeledSlider(title: title, value: linked ? model.filterShift(path, step: step) : model.number(path, range: range, step: step),
                      range: range, step: step,
                      defaultValue: model.defaultValue(path).double, modified: model.isModified(path),
                      reset: { linked ? model.resetFilterShift(path) : model.resetValue(path) },
                      editing: { $0 ? model.beginInteraction() : model.endInteraction() },
                      help: ControlHelp.text(path),
                      resetAfterClick: linked ? { model.resetFilterShiftAfterClick(path) } : nil)
    }
}

/// Rows a choice reveals: indented under it, on a 1 pt `track` rule (§4.9).
struct RevealedRows<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                Rectangle().fill(Theme.track).frame(width: 1).padding(.leading, Theme.Size.gutter).padding(.vertical, 4)
            }
    }
}

/// The film frame as a stills format, which writes the frame's long edge in
/// mm; Custom shows the slider. A value no format has reads as Custom, so
/// presets and older edits need no setting of their own.
struct FilmFormatPicker: View {
    let model: EditorModel
    static let path = "camera.film_format_mm"
    static let range: ClosedRange<Double> = 4...120
    /// Long edges of the image area. 135 stays at the engine's 35 (not the
    /// gate's 36) so existing edits render as before; 6×4.5 and 6×6 share 56.
    static let formats: [(name: String, mm: Double)] = [
        ("110", 17), ("Half frame", 24), ("35 mm (135)", 35),
        ("6×4.5 / 6×6", 56), ("6×7", 70), ("6×9", 84), ("4×5", 120),
    ]
    static func format(mm: Double) -> String? { formats.first { abs($0.mm - mm) < 0.05 }?.name }
    private static let custom = "Custom"

    var body: some View {
        let mm = model.value(Self.path).double
        let custom = model.customFilmFormat || Self.format(mm: mm) == nil
        let items: [ChoiceItem] = Self.formats.map { .option($0.name, tag: $0.name) } + [.divider, .option("Custom…", tag: Self.custom)]
        ChoiceRow(title: "Film format", items: items, selection: custom ? Self.custom : Self.format(mm: mm) ?? Self.custom,
                  changed: model.isModified(Self.path), help: ControlHelp.text(Self.path)) { name in
            if let format = Self.formats.first(where: { $0.name == name }) {
                model.customFilmFormat = false
                model.set(Self.path, .number(format.mm))
            } else {
                model.customFilmFormat = true
            }
        }
        if custom {
            RevealedRows { SliderRow(model: model, title: "Long edge (mm)", path: Self.path, range: Self.range, step: 0.1) }
        }
    }
}

/// The short running line that says work is under way: a 1 pt `track` line
/// with a yellow segment crossing it every 1.1 s (§4.14).
struct RunningLine: View {
    @State private var phase = false
    /// With Reduce Motion the segment stands still, a third of the way along.
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Rectangle().fill(Theme.track).frame(height: 1)
                Rectangle().fill(Theme.accent).frame(width: width * 0.3, height: 1)
                    .offset(x: reduceMotion ? width * 0.3 : phase ? width : -width * 0.3)
            }
            .clipped()
        }
        .frame(height: 1)
        .onAppear { if !reduceMotion { withAnimation(.linear(duration: 1.1).repeatForever(autoreverses: false)) { phase = true } } }
        .accessibilityHidden(true)
    }
}

extension View {
    /// Reset to Default in the control's right-click menu.
    func resettable(_ model: EditorModel, _ path: String) -> some View {
        contextMenu {
            Button("Reset to Default") { model.resetValue(path) }.disabled(!model.isModified(path))
        }
    }
}
