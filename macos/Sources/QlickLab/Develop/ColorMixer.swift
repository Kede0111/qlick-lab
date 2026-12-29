// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// The colour mixer's bands and parameters (`prep.mixer_*`, one lane per band).
/// It changes the scene before the film, so the film still makes the colours its own.
enum ColorMixer {
    static let bands = ["Red", "Orange", "Yellow", "Green", "Aqua", "Blue", "Purple", "Magenta"]
    /// Hue, Saturation and Luminance, each an array of eight lanes.
    static let properties: [(name: String, path: String)] = [
        ("Hue", "prep.mixer_hue"), ("Saturation", "prep.mixer_saturation"), ("Luminance", "prep.mixer_luminance")
    ]
    /// A lab's scan has its own, on the finished picture.
    static let scanProperties: [(name: String, path: String)] = [
        ("Hue", "reprint.mixer_hue"), ("Saturation", "reprint.mixer_saturation"), ("Luminance", "reprint.mixer_luminance")
    ]
    static let luminancePath = "prep.mixer_luminance"
    /// Every lane's path, "prep.mixer_hue.0" … "prep.mixer_luminance.7".
    static let paths: [String] = properties.flatMap { property in bands.indices.map { "\(property.path).\($0)" } }

    /// The swatch of each band.
    static let colors: [NSColor] = [
        NSColor(srgbRed: 0.85, green: 0.22, blue: 0.2, alpha: 1), NSColor(srgbRed: 0.93, green: 0.55, blue: 0.18, alpha: 1),
        NSColor(srgbRed: 0.93, green: 0.84, blue: 0.25, alpha: 1), NSColor(srgbRed: 0.33, green: 0.68, blue: 0.28, alpha: 1),
        NSColor(srgbRed: 0.22, green: 0.72, blue: 0.72, alpha: 1), NSColor(srgbRed: 0.24, green: 0.42, blue: 0.88, alpha: 1),
        NSColor(srgbRed: 0.55, green: 0.32, blue: 0.82, alpha: 1), NSColor(srgbRed: 0.84, green: 0.27, blue: 0.64, alpha: 1)
    ]

    static func gradient(_ property: String, band: Int) -> [NSColor] {
        let color = colors[band]
        switch property {
        case "Hue": return [colors[(band + 7) % 8], color, colors[(band + 1) % 8]]
        case "Saturation": return [NSColor(srgbRed: 0.55, green: 0.55, blue: 0.55, alpha: 1), color]
        default: return [color.blended(withFraction: 0.75, of: .black) ?? color, color, color.blended(withFraction: 0.6, of: .white) ?? color]
        }
    }

    @MainActor static func isModified(band: Int, _ model: EditorModel, properties: [(name: String, path: String)] = properties) -> Bool {
        properties.contains { model.isModified("\($0.path).\(band)") }
    }
}

/// Develop's colour mixer: a band chosen from its swatch, then its hue, saturation and luminance. On black and white
/// film only the luminance shows, one slider per band, as the photographer's colour filters.
struct ColorMixerSection: View {
    let model: EditorModel
    var properties = ColorMixer.properties
    @AppStorage("colorMixerBand") private var band = 0

    var body: some View {
        let bw = model.filmIsBW && !model.isScan
        let edited = ColorMixer.bands.indices.contains { ColorMixer.isModified(band: $0, model, properties: properties) }
        InkSection(title: bw ? "Colour Filters" : "Colour Mixer", edited: edited) {
            if bw {
                ForEach(ColorMixer.bands.indices, id: \.self) { index in
                    slider(ColorMixer.bands[index], ColorMixer.luminancePath, index, property: "Luminance")
                }
            } else {
                let chosen = min(max(band, 0), 7)
                HStack(spacing: 0) {
                    RowLabel(title: "Colour")
                    Spacer(minLength: 8)
                    HStack(spacing: 7) {
                        ForEach(ColorMixer.bands.indices, id: \.self) { index in
                            Swatch(color: Color(nsColor: ColorMixer.colors[index]), chosen: index == chosen,
                                   edited: ColorMixer.isModified(band: index, model, properties: properties), name: ColorMixer.bands[index]) { band = index }
                        }
                    }
                }
                .padding(.horizontal, Theme.Size.gutter)
                .frame(height: Theme.Size.row)
                ForEach(properties, id: \.path) { property in
                    slider(property.name, property.path, chosen, property: property.name)
                }
            }
        }
    }

    private func slider(_ title: String, _ base: String, _ index: Int, property: String) -> some View {
        let path = "\(base).\(index)"
        return LabeledSlider(title: title, value: model.number(path, range: -100...100, step: 1), range: -100...100, step: 1,
                             defaultValue: 0, modified: model.isModified(path), reset: { model.resetValue(path) },
                             editing: { $0 ? model.beginInteraction() : model.endInteraction() },
                             help: ControlHelp.text(base), gradient: ColorMixer.gradient(property, band: index))
    }
}

/// One band's swatch: ringed when chosen, with a dot when changed.
private struct Swatch: View {
    let color: Color
    let chosen: Bool
    let edited: Bool
    let name: String
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Circle().fill(color).frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(Theme.paper, lineWidth: chosen ? 1.5 : 0).padding(-3))
                .overlay(alignment: .topTrailing) {
                    if edited && !chosen { Circle().fill(Theme.paper).frame(width: 4, height: 4).offset(x: 3, y: -3) }
                }
                .opacity(chosen || hovered ? 1 : 0.75)
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}
