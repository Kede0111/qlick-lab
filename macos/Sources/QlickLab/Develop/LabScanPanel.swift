// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// What a lab's scan can have changed, and in which order the panel shows it.
enum ScanControls {
    static let warmth = "reprint.warmth", tint = "reprint.tint"
    /// A point as read, to a thousandth: a quarter of a step of the lab's file.
    static func point(_ read: JSONValue) -> JSONValue { .array(read.array.map { .number(($0.double * 1000).rounded() / 1000) }) }
    static let blackPoint = "reprint.black_point", whitePoint = "reprint.white_point"
    static let keys = ["c", "m", "y", "d"].map { "reprint.keys.\($0)" }, density = "reprint.keys.d"
    /// How far a point stands from the file's own black or white, its channels together, 0 to 1.
    static func level(_ value: JSONValue) -> Double {
        let lanes = value.array.map(\.double)
        return lanes.isEmpty ? 0 : lanes.reduce(0, +) / Double(lanes.count)
    }
    /// Colours a black and white scan hasn't got.
    static let color: [Adjustment] = [
        .slider("Colour Boost", "reprint.color_boost", -100...100, 1), .slider("Saturation", "reprint.saturation", -100...100, 1)
    ]
    static let tone: [Adjustment] = [
        .slider("Exposure", "reprint.exposure", -3...3, 0.05), .slider("Brightness", "reprint.brightness", -100...100, 1), .slider("Contrast", "reprint.contrast", -100...100, 1),
        .slider("Highlights", "reprint.highlights", -100...100, 1), .slider("Shadows", "reprint.shadows", -100...100, 1),
        .slider("Whites", "reprint.whites", -100...100, 1), .slider("Blacks", "reprint.blacks", -100...100, 1)
    ]

    /// The scan's own controls that act on `kind`, with the names Reset and the count give them.
    static func all(_ kind: ScanKind) -> [(title: String, path: String)] {
        guard kind != .off else { return [] }
        let colored = kind == .color
        var out = colored ? Array(zip(["Cyan", "Magenta", "Yellow", "Density"], keys)) + [("Warmth", warmth), ("Tint", tint)] : [("Density", density)]
        out += [("Black point", blackPoint), ("White point", whitePoint)]
        out += ((colored ? color : []) + tone).compactMap { control in
            if case .slider(let title, let path, _, _) = control { (title, path) } else { nil }
        }
        out += (colored ? PointCurve.allCases : [.all]).map { ($0 == .all ? "Curve" : "\($0.name) curve", $0.path(.scan)) }
        if colored {
            for (index, band) in ColorMixer.bands.enumerated() {
                for (name, base) in ColorMixer.scanProperties { out.append(("\(band) \(name.lowercased())", "\(base).\(index)")) }
            }
        }
        return out
    }
}

/// Develop for a lab's scan: the print made again, warmer or denser, with nothing of a film's in the way.
struct ScanPanel: View {
    let model: EditorModel

    var body: some View {
        let colored = model.scanKind == .color
        ScanCard(model: model)
        if let section = PresetSection(model.scanKind) { SectionPresetRow(model: model, section: section).padding(.bottom, 4) }
        // Black and white has no colour to set: of the keys, density alone.
        InkSection(title: "Frontier", edited: edited(colored ? ScanControls.keys : [ScanControls.density])) {
            if colored { ScannerKeys(model: model, paths: ScanControls.keys) } else { ScannerDensityKeys(model: model, path: ScanControls.density) }
        }
        if colored {
            InkSection(title: "Colour", edited: edited([ScanControls.warmth, ScanControls.tint, "reprint.color_boost", "reprint.saturation"])) {
                HStack(spacing: 6) {
                    RowLabel(title: "Balance")
                    Spacer(minLength: 8)
                    WhitePickerButton(model: model, enabled: true)
                }
                .padding(.horizontal, Theme.Size.gutter).frame(height: Theme.Size.row)
                slider("Warmth", ScanControls.warmth, gradient: WhiteBalanceSection.temperatureColors)
                slider("Tint", ScanControls.tint, gradient: WhiteBalanceSection.tintColors)
                ForEach(ScanControls.color) { AdjustmentControl(model: model, adjustment: $0) }
            }
        }
        InkSection(title: "Tone", edited: edited(ScanControls.tone.map(\.id) + [ScanControls.blackPoint, ScanControls.whitePoint])) {
            ScanPointRow(model: model, title: "Black Point", path: ScanControls.blackPoint, target: .black,
                         auto: "The film’s edge as black", pick: "Click the film’s edge, or what should be black")
            ScanPointRow(model: model, title: "White Point", path: ScanControls.whitePoint, target: .white,
                         auto: "The brightest tone as white", pick: "Click what should be white")
            ForEach(ScanControls.tone) { AdjustmentControl(model: model, adjustment: $0) }
        }
        InkSection(title: "Curve", edited: edited((colored ? PointCurve.allCases : [.all]).map { $0.path(.scan) })) {
            PointCurveView(model: model, place: .scan, colored: colored)
        }
        if colored { ColorMixerSection(model: model, properties: ColorMixer.scanProperties) }
        SpottingSection(model: model).id(RetouchTool.spotting)
        DodgeBurnSection(model: model).id(RetouchTool.dodgeBurn)
    }

    private func edited(_ paths: [String]) -> Bool { paths.contains(where: model.isModified) }

    private func slider(_ title: String, _ path: String, gradient: [NSColor]) -> some View {
        LabeledSlider(title: title, value: model.number(path, range: -100...100, step: 1), range: -100...100, step: 1,
                      defaultValue: 0, modified: model.isModified(path), reset: { model.resetValue(path) },
                      editing: { $0 ? model.beginInteraction() : model.endInteraction() }, help: ControlHelp.text(path), gradient: gradient)
    }
}

/// A scan's black or white point: its level on the file's scale of 0 to 255, read by the lab or with the eyedropper. A
/// double-click on the level takes it off.
private struct ScanPointRow: View {
    let model: EditorModel
    let title: String
    let path: String
    let target: LabState.Eyedropper
    let auto: String
    let pick: String

    var body: some View {
        let modified = model.isModified(path)
        let level = Int((ScanControls.level(model.value(path)) * 255).rounded())
        HStack(spacing: 6) {
            RowLabel(title: title)
            Spacer(minLength: 8)
            Button { model.readScanPoint(target) } label: {
                Text("Auto").font(.system(size: 11, weight: .medium)).foregroundStyle(Theme.dim)
                    .padding(.horizontal, 9).frame(height: 22)
                    .background(Capsule().fill(Color.white.opacity(0.06))).contentShape(Capsule())
            }
            .buttonStyle(.plain).disabled(!model.canChangeEdits || model.source == nil).help(auto)
            .accessibilityLabel("Automatic \(title.lowercased())")
            WhitePickerButton(model: model, enabled: model.canChangeEdits, target: target, help: pick)
            Text("\(target == .black ? level : 255 - level)").font(Theme.value(12)).foregroundStyle(modified ? Theme.accent : Theme.dim)
                .frame(width: 30, alignment: .trailing).contentShape(Rectangle())
                .onTapGesture(count: 2) { if modified { model.resetValue(path) } }
        }
        .padding(.horizontal, Theme.Size.gutter).frame(height: Theme.Size.row)
        .contentShape(Rectangle())
        .resettable(model, path)
        .help(ControlHelp.text(path) ?? title)
    }
}

/// In the film card's place: what the photograph is, the film it was made on if its folder says so, and the picker.
private struct ScanCard: View {
    let model: EditorModel

    var body: some View {
        let loaded = model.source.map { model.lab.record(for: $0).filmLoaded } ?? ""
        HStack(spacing: 8) {
            Menu {
                Picker("Treat As", selection: Binding(get: { model.scanKind }, set: { kind in
                    if let item = model.sourceItem { model.declareScan(kind, of: [item]) }
                })) {
                    ForEach(ScanKind.allCases, id: \.self) { Text($0.choice).tag($0) }
                }
                .pickerStyle(.inline)
            } label: {
                HStack(spacing: 11) {
                    ScannerArt(height: 46)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(loaded.isEmpty ? "Lab Scan" : loaded).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white).lineLimit(1)
                        Text(loaded.isEmpty ? model.scanKind.tone : "Lab scan · \(model.scanKind.tone)").font(.system(size: 11)).foregroundStyle(Color(white: 0.6)).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim)
                }
                .padding(.horizontal, 12).frame(height: 56).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .disabled(!model.canChangeEdits)
            .help("A finished scan from a lab: no film develops it")
            .accessibilityLabel("Lab scan, \(model.scanKind.tone)")
        }
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.09), lineWidth: 1))
        .padding(.horizontal, Theme.Size.gutter - 8)
        .padding(.bottom, 4)
    }
}
