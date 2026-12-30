import SwiftUI

/// What a tab's count stands for: the controls that differ from their
/// defaults, each able to go back alone or all together (Reset Prep).
enum ResetTarget: Hashable {
    case param(String)
    case stock(String, Int)
    /// Prep › Match camera brightness, back to its setting for new photographs.
    case matchBrightness
    /// Prep › Exposure, back to the match (or 0).
    case exposure
    /// Lab › Scan film directly, back to what the film is (negative or slide).
    case scanFilm
    /// Lab › Output › Colour space, back to the first of the spaces.
    case previewSpace
    case border
    /// Camera › Film format: the value, and the Custom pick.
    case filmFormat
}

struct TabEdit: Identifiable, Equatable {
    let title: String
    let value: String
    let target: ResetTarget
    var id: ResetTarget { target }
}

@MainActor extension InspectorEdits {
    /// The controls on `tab` that are off their defaults, in the order the
    /// tab shows them. Always as many as `count(tab, model)`.
    static func edits(_ tab: InspectorTab, _ model: EditorModel) -> [TabEdit] {
        switch tab {
        case .develop: developEdits(model)
        case .emulsion: model.isScan ? [] : InspectorSection.allCases.flatMap { emulsionEdits($0, model) } + EffectsTab.edits(model)
        case .effects: EffectsTab.edits(model)
        case .output: outputEdits(model)
        }
    }

    private static func developEdits(_ model: EditorModel) -> [TabEdit] {
        var out: [TabEdit] = []
        func path(_ title: String, _ path: String) {
            if model.isModified(path) { out.append(TabEdit(title: title, value: display(model.value(path), path), target: .param(path))) }
        }
        if model.isScan {
            for control in ScanControls.all(model.scanKind) where model.isModified(control.path) {
                let value = model.value(control.path)
                if case .number(let v) = value { out.append(TabEdit(title: control.title, value: signed(v), target: .param(control.path))) }
                else { path(control.title, control.path) }
            }
            return out
        }
        for (name, key) in zip(PrintKeys.names, PrintKeys.paths(model)) where model.isModified(key) {
            out.append(TabEdit(title: name, value: signed(model.value(key).double), target: .param(key)))
        }
        if model.isRaw {
            path("White balance", "io.raw_white_balance.mode")
            path("Temperature (K)", "io.raw_white_balance.temperature")
            path("Tint", "io.raw_white_balance.tint")
        }
        if model.matchesBrightness != model.autoPlaceNewImages {
            out.append(TabEdit(title: "Match camera brightness", value: model.matchesBrightness ? "On" : "Off", target: .matchBrightness))
        }
        if model.exposureOffsetModified {
            out.append(TabEdit(title: "Exposure", value: signed(model.exposureOffset.wrappedValue), target: .exposure))
        }
        path("Auto exposure", "camera.auto_exposure")
        path("Metering", "camera.auto_exposure_method")
        path("Tone on", PrintTone.mode)
        for control in prepToneControls + prepColorControls + prepDetailControls { append(control, group: nil, model, &out) }
        for control in printToneControls { append(control, group: "Print", model, &out) }
        for (index, band) in ColorMixer.bands.enumerated() {
            for (name, base) in ColorMixer.properties {
                path("\(band) \(name.lowercased())", "\(base).\(index)")
            }
        }
        for (place, name) in [(CurvePlace.scene, "Scene"), (.print, "Print")] {
            for curve in PointCurve.allCases { path(curve == .all ? "\(name) curve" : "\(name) curve · \(curve.name)", curve.path(place)) }
        }
        if model.isRaw {
            if model.lensCorrectionSupported { path("Lens corrections", EditorModel.lensCorrectionPath) }
        } else {
            for inputPath in inputPaths { path("Input " + words(inputPath), inputPath) }
        }
        return out
    }

    private static func emulsionEdits(_ section: InspectorSection, _ model: EditorModel) -> [TabEdit] {
        var out: [TabEdit] = []
        func path(_ title: String, _ path: String, unit: String = "") {
            if model.isModified(path) { out.append(TabEdit(title: title, value: display(model.value(path), path) + unit, target: .param(path))) }
        }
        switch section {
        case .camera:
            path("Exposure compensation", "camera.exposure_compensation_ev")
            if model.isModified(FilmFormatPicker.path) {
                let mm = model.value(FilmFormatPicker.path).double
                out.append(TabEdit(title: "Film format", value: FilmFormatPicker.format(mm: mm) ?? "\(number(mm)) mm", target: .filmFormat))
            }
            path("Lens filter", LensFilter.path)
            path("Lens blur (µm)", "camera.lens_blur_um")
        case .film:
            path("No film", EditorModel.noFilmPath)
            path("Film development", filmDevelopmentPath, unit: " min")
            path("Grain · Monochrome", GrainSimpleRows.monochrome)
        case .print:
            if scanFilmModified(model) {
                out.append(TabEdit(title: "Scan film directly", value: model.value("io.scan_film").bool ? "On" : "Off", target: .scanFilm))
            }
            path("Print development", printDevelopmentPath, unit: " min")
        case .scan:
            // The output colour space and its curve are Print's (`outputEdits`).
            path("Viewing light", ViewingLightRow.path)
        }
        for group in adjustmentGroups where group.section == section {
            if let enable = group.enable, model.isModified(enable) {
                out.append(TabEdit(title: group.title, value: model.value(enable).bool ? "On" : "Off", target: .param(enable)))
            }
            for control in group.controls { append(control, group: group.title, model, &out) }
        }
        return out
    }

    private static func outputEdits(_ model: EditorModel) -> [TabEdit] {
        var out: [TabEdit] = []
        if model.isModified(ImageSize.targetPath) {
            out.append(TabEdit(title: "Image size", value: "\(number(model.value(ImageSize.targetPath).double)) px", target: .param(ImageSize.targetPath)))
        }
        if model.border.enabled { out.append(TabEdit(title: "Border", value: "On", target: .border)) }
        if model.previewSpace != SaveSettings.colorSpaces[0] {
            out.append(TabEdit(title: "Colour space", value: model.previewSpace, target: .previewSpace))
        }
        if model.isModified("io.output_cctf_encoding") {
            out.append(TabEdit(title: "Encode with the colour space’s curve", value: model.value("io.output_cctf_encoding").bool ? "On" : "Off",
                               target: .param("io.output_cctf_encoding")))
        }
        return out
    }

    private static func append(_ control: Adjustment, group: String?, _ model: EditorModel, _ out: inout [TabEdit]) {
        guard isModified(control, model) else { return }
        func titled(_ title: String) -> String { group.map { "\($0) · \(title)" } ?? title }
        switch control {
        case .slider(let title, let path, let range, _):
            let value = model.value(path).double
            if path == PrintTone.printExposure {
                out.append(TabEdit(title: titled(title), value: PrintTone.words(ofMultiplier: value), target: .param(path)))
                return
            }
            out.append(TabEdit(title: titled(title), value: range.lowerBound < 0 ? signed(value) : number(value), target: .param(path)))
        case .toggle(let title, let path):
            out.append(TabEdit(title: titled(title), value: model.value(path).bool ? "On" : "Off", target: .param(path)))
        case .choice(let title, let path, _):
            out.append(TabEdit(title: titled(title), value: display(model.value(path), path), target: .param(path)))
        case .stockSlider(let title, let path, let index, _, _, _):
            out.append(TabEdit(title: titled(title), value: number(model.stockValue(path, index)), target: .stock(path, index)))
        case .balancePrint, .filterLink: break
        }
    }

    private static func number(_ value: Double) -> String { value.formatted(.number.locale(.lab).precision(.fractionLength(0...2)).grouping(.never)) }
    private static func signed(_ value: Double) -> String {
        value.formatted(.number.locale(.lab).precision(.fractionLength(0...2)).grouping(.never).sign(strategy: .always(includingZero: false)))
    }
    /// "as_shot" as "As shot".
    private static func words(_ text: String) -> String {
        let spaced = (text.split(separator: ".").last.map(String.init) ?? text).replacingOccurrences(of: "_", with: " ")
        return spaced.prefix(1).uppercased() + spaced.dropFirst()
    }
    private static func display(_ value: JSONValue, _ path: String) -> String {
        switch value {
        case .number(let v): number(v)
        case .bool(let v): v ? "On" : "Off"
        case .string(let s): optionTitle(s)
        default: "Changed"
        }
    }
}

// MARK: The list

// MARK: Reset Edits

/// The foot of the Lab panel: how many edits the photograph holds, and Reset Edits (⇧⌘R), always in view
/// under the tab's settings. It develops the photograph again as a new one: no recipe, no crop, no rotation.
struct ResetEditsBar: View {
    let model: EditorModel

    var body: some View {
        // Only what Reset Edits resets: Print's output settings (the export colour space) are not counted, as
        // Reset Edits keeps them.
        let edits = [InspectorTab.develop, .emulsion].map { InspectorEdits.count($0, model) }.reduce(0, +)
        let edited = model.source != nil && (model.openPhotographEdited && model.state.touched || model.appliedPreset != nil)
        HStack(spacing: 10) {
            if edits > 0 {
                Text(edits == 1 ? "1 edit" : "\(edits) edits").font(Theme.ui(11)).monospacedDigit().foregroundStyle(Theme.dim)
            }
            Spacer(minLength: 0)
            Button { model.resetEdits(of: model.sourceItem.map { [$0] }) } label: {
                HStack(spacing: 5) {
                    Image(systemName: "arrow.counterclockwise").font(.system(size: 11, weight: .semibold))
                    Text("Reset Edits").font(.system(size: 12, weight: .medium))
                }
                .foregroundStyle(Color(white: edited ? 0.9 : 0.45))
                .padding(.horizontal, 12).frame(height: 26)
                .background(Capsule().fill(Color.white.opacity(0.06)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.07), lineWidth: 1))
                .contentShape(Capsule())
            }
            .buttonStyle(InkPressStyle())
            .disabled(!edited || !model.canChangeEdits)
            .help("Develops this photograph again from scratch (⇧⌘R). You can undo this.")
            .accessibilityLabel("Reset Edits")
        }
        .padding(.horizontal, Theme.Size.gutter)
        .frame(height: 40)
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
    }
}
