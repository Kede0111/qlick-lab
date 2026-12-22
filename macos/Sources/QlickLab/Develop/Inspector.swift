import SwiftUI

enum Adjustment: Identifiable {
    case slider(String, String, ClosedRange<Double>, Double)
    case toggle(String, String)
    case choice(String, String, [String])
    /// One lane (index) of an engine array that stays null until edited, so
    /// the film's grain preset from the catalog applies. B&W films have one
    /// emulsion: they show the lane under `bw`, or hide it when that is nil.
    case stockSlider(String, String, Int, ClosedRange<Double>, Double, bw: String?)
    /// A button that solves for parameters: title, help.
    case balancePrint(String, String)
    /// How the enlarger's magenta and yellow shifts move each other: help.
    case filterLink(String)

    var id: String {
        switch self {
        case .slider(_, let path, _, _), .toggle(_, let path), .choice(_, let path, _): return path
        case .stockSlider(_, let path, let index, _, _, _): return "\(path).\(index)"
        case .balancePrint(let title, _): return title
        case .filterLink: return FilterLink.key
        }
    }
}

enum InspectorSection: String, CaseIterable {
    case camera = "Camera", film = "Film", print = "Print", scan = "Scan & Colour"
}

/// Prepare the photograph, develop the film, then finish the scan.
enum InspectorTab: String, CaseIterable {
    case prep = "Prep", lab = "Lab", effects = "Effects", output = "Output"
    /// The tabs Develop shows. Output's settings (size, border, the file) are Print's (`PrintPanel`).
    /// Effects (the chromatic aberration) is part of Emulsion, beside the camera's lens.
    static let inDevelop: [InspectorTab] = [.prep, .lab]
    /// As the tabs read. Develop is the light and the colour before the film; Emulsion is the film,
    /// its print and its scan; Effects what is added on top (as QLab's); Output is the file.
    var title: String {
        switch self { case .prep: "Develop"; case .lab: "Emulsion"; case .effects: "Effects"; case .output: "Output" }
    }
}

let prepToneControls: [Adjustment] = [
    .slider("Highlights", "prep.highlights", -100...100, 1),
    .slider("Shadows", "prep.shadows", -100...100, 1),
    .slider("Whites", "post.whites", -100...100, 1),
    .slider("Blacks", "post.blacks", -100...100, 1),
    .slider("Contrast", "prep.contrast", -100...100, 1),
    .slider("Lift", "prep.lift", -100...100, 1),
    .slider("Gain", "prep.gain", -100...100, 1)
]
/// Lift and Gain overlap Blacks and Whites: shown with all controls, or once changed.
let prepAdvancedTonePaths: Set<String> = ["prep.lift", "prep.gain"]
/// Tone on the print (`print_render.tone`): the paper's grade and the print's lightness, after the negative.
/// Whites and Blacks are the same as on the scene. Print Exposure (the enlarger's time, in stops) and Auto show above
/// them (`PrintToneHead`).
let printToneControls: [Adjustment] = [
    .slider("Contrast", PrintTone.contrast, -100...100, 1),
    .slider("Brightness", PrintTone.brightness, -100...100, 1),
    .slider("Shadows", PrintTone.shadows, -100...100, 1),
    .slider("Highlights", PrintTone.highlights, -100...100, 1)
]
let prepColorControls: [Adjustment] = [
    .slider("Colour Boost", "prep.color_boost", -100...100, 1),
    .slider("Saturation", "prep.saturation", -100...100, 1)
]
let prepDetailControls: [Adjustment] = [
    .slider("Midtone Detail", "prep.midtone_detail", -100...100, 1)
]

struct AdjustmentGroup: Identifiable {
    let title: String
    let symbol: String
    let section: InspectorSection
    /// Switches the whole effect on and off from the group's header.
    var enable: String?
    /// How many of the leading controls the Lab shows without Show all
    /// controls; a group with none shows only then (or once it's changed).
    var basic = 0
    let controls: [Adjustment]
    var id: String { title }
}

let adjustmentGroups: [AdjustmentGroup] = [
    .init(title: "Lens Diffusion", symbol: "camera.filters", section: .camera, enable: "camera.diffusion_filter.active", basic: 2, controls: [
        .choice("Filter", "camera.diffusion_filter.filter_family", ["black_pro_mist", "glimmerglass", "pro_mist", "cinebloom"]),
        .slider("Strength", "camera.diffusion_filter.strength", 0...2, 0.01),
        .slider("Spatial scale", "camera.diffusion_filter.spatial_scale", 0.1...3, 0.01),
        .slider("Halo warmth", "camera.diffusion_filter.halo_warmth", -1.5...1.5, 0.01),
        .slider("Core intensity", "camera.diffusion_filter.core_intensity", 0...2, 0.01),
        .slider("Core size", "camera.diffusion_filter.core_size", 0.1...3, 0.01),
        .slider("Halo intensity", "camera.diffusion_filter.halo_intensity", 0...2, 0.01),
        .slider("Bloom intensity", "camera.diffusion_filter.bloom_intensity", 0...2, 0.01),
        .slider("Halo size", "camera.diffusion_filter.halo_size", 0.1...3, 0.01),
        .slider("Bloom size", "camera.diffusion_filter.bloom_size", 0.1...3, 0.01)
    ]),
    .init(title: "Film Curves", symbol: "chart.xyaxis.line", section: .film, enable: "film_render.density_curves_morph.active", basic: 1, controls: [
        .slider("Gamma", "film_render.density_curves_morph.gamma_factor", 0.5...2, 0.01),
        .slider("Fast gamma", "film_render.density_curves_morph.gamma_factor_fast", 0.5...2, 0.01),
        .slider("Slow gamma", "film_render.density_curves_morph.gamma_factor_slow", 0.5...2, 0.01),
        .slider("Red gamma", "film_render.density_curves_morph.gamma_factor_red", 0.5...2, 0.01),
        .slider("Green gamma", "film_render.density_curves_morph.gamma_factor_green", 0.5...2, 0.01),
        .slider("Blue gamma", "film_render.density_curves_morph.gamma_factor_blue", 0.5...2, 0.01),
        .slider("Developer exhaustion", "film_render.density_curves_morph.developer_exhaustion", 0...1, 0.01)
    ]),
    .init(title: "Grain", symbol: "circle.dotted", section: .film, enable: "film_render.grain.active", basic: 0, controls: [
        .stockSlider("Red granularity", "film_render.grain.rms_granularity", 0, 0...80, 0.1, bw: "Granularity"),
        .stockSlider("Green granularity", "film_render.grain.rms_granularity", 1, 0...80, 0.1, bw: nil),
        .stockSlider("Blue granularity", "film_render.grain.rms_granularity", 2, 0...80, 0.1, bw: nil),
        .stockSlider("Red uniformity", "film_render.grain.uniformity", 0, 0...1, 0.01, bw: "Uniformity"),
        .stockSlider("Green uniformity", "film_render.grain.uniformity", 1, 0...1, 0.01, bw: nil),
        .stockSlider("Blue uniformity", "film_render.grain.uniformity", 2, 0...1, 0.01, bw: nil),
        .stockSlider("Coarse grain size", "film_render.grain.particle_scale_sublayers", 0, 0.05...2, 0.01, bw: "Coarse grain size"),
        .stockSlider("Medium grain size", "film_render.grain.particle_scale_sublayers", 1, 0.05...2, 0.01, bw: "Medium grain size"),
        .stockSlider("Fine grain size", "film_render.grain.particle_scale_sublayers", 2, 0.05...2, 0.01, bw: "Fine grain size"),
        .slider("Dye clouds (µm)", "film_render.grain.blur_dye_clouds_um", 0...5, 0.01),
        .slider("Blur (px)", "film_render.grain.blur", 0...3, 0.01),
        .slider("Sharpen amount", "film_render.grain.mult_usm_amount", 0...3, 0.01),
        .slider("Sharpen radius (px)", "film_render.grain.mult_usm_sigma", 0...3, 0.01),
        .slider("Clump blur (µm)", "film_render.grain.micro_structure.0", 0...1, 0.01),
        .slider("Clump size (nm)", "film_render.grain.micro_structure.1", 0...100, 1),
        .stockSlider("Red base density", "film_render.grain.density_min", 0, 0...0.5, 0.001, bw: "Base density"),
        .stockSlider("Green base density", "film_render.grain.density_min", 1, 0...0.5, 0.001, bw: nil),
        .stockSlider("Blue base density", "film_render.grain.density_min", 2, 0...0.5, 0.001, bw: nil)
    ]),
    .init(title: "Halation", symbol: "sun.haze", section: .film, enable: "film_render.halation.active", basic: 1, controls: [
        .slider("Amount", "film_render.halation.halation_amount", 0...5, 0.01),
        .slider("Spatial scale", "film_render.halation.halation_spatial_scale", 0.1...5, 0.01),
        // Highlights only (Qlick Lab's model) has its threshold and gain; off, the whole image spreads (upstream's
        // model), with its renormalization and highlight boost. `ControlConditions` shows each model's own.
        .toggle("Highlights only", "film_render.halation.highlights_only"),
        .slider("Highlight gain (EV)", "film_render.halation.gain_ev", 0...8, 0.1),
        .slider("Threshold (EV)", "film_render.halation.threshold_ev", -2...4, 0.1),
        .slider("Softness (EV)", "film_render.halation.softness_ev", 0.1...3, 0.1),
        .toggle("Keep brightness", "film_render.halation.halation_renormalize"),
        .slider("Boost (EV)", "film_render.halation.boost_ev", 0...6, 0.1),
        .slider("Boost from (EV)", "film_render.halation.protect_ev", 0...8, 0.1),
        .slider("Boost softness", "film_render.halation.boost_range", 0.05...2, 0.01),
        .slider("Scatter amount", "film_render.halation.scatter_amount", 0...3, 0.01),
        .slider("Scatter scale", "film_render.halation.scatter_spatial_scale", 0.1...5, 0.01),
        .slider("Red core (µm)", "film_render.halation.scatter_core_um.0", 0...10, 0.1),
        .slider("Green core (µm)", "film_render.halation.scatter_core_um.1", 0...10, 0.1),
        .slider("Blue core (µm)", "film_render.halation.scatter_core_um.2", 0...10, 0.1),
        .slider("Red tail (µm)", "film_render.halation.scatter_tail_um.0", 0...40, 0.1),
        .slider("Green tail (µm)", "film_render.halation.scatter_tail_um.1", 0...40, 0.1),
        .slider("Blue tail (µm)", "film_render.halation.scatter_tail_um.2", 0...40, 0.1),
        .slider("Red tail weight", "film_render.halation.scatter_tail_weight.0", 0...1, 0.01),
        .slider("Green tail weight", "film_render.halation.scatter_tail_weight.1", 0...1, 0.01),
        .slider("Blue tail weight", "film_render.halation.scatter_tail_weight.2", 0...1, 0.01),
        .slider("Bounces", "film_render.halation.halation_n_bounces", 1...5, 1),
        .slider("Bounce decay", "film_render.halation.halation_bounce_decay", 0...1, 0.01)
    ]),
    .init(title: "DIR Couplers", symbol: "circle.hexagongrid", section: .film, enable: "film_render.dir_couplers.active", basic: 1, controls: [
        .slider("Amount", "film_render.dir_couplers.amount", 0...2, 0.01),
        .slider("Diffusion (µm)", "film_render.dir_couplers.diffusion_size_um", 0...100, 0.1),
        .slider("Tail (µm)", "film_render.dir_couplers.diffusion_tail_um", 0...400, 1),
        .slider("Tail weight", "film_render.dir_couplers.diffusion_tail_weight", 0...1, 0.01),
        .slider("Same-layer inhibition", "film_render.dir_couplers.inhibition_samelayer", 0...2, 0.01),
        .slider("Interlayer inhibition", "film_render.dir_couplers.inhibition_interlayer", 0...2, 0.01),
        // A negative's couplers level off at the donor, a slide's at the receiver: `ControlConditions` shows the film's.
        .slider("Red knee", "film_render.dir_couplers.langmuir_donor_k_rgb.0", 0.1...5, 0.01),
        .slider("Green knee", "film_render.dir_couplers.langmuir_donor_k_rgb.1", 0.1...5, 0.01),
        .slider("Blue knee", "film_render.dir_couplers.langmuir_donor_k_rgb.2", 0.1...5, 0.01),
        .slider("Red knee", "film_render.dir_couplers.langmuir_receiver_k_rgb.0", 0.1...5, 0.01),
        .slider("Green knee", "film_render.dir_couplers.langmuir_receiver_k_rgb.1", 0.1...5, 0.01),
        .slider("Blue knee", "film_render.dir_couplers.langmuir_receiver_k_rgb.2", 0.1...5, 0.01)
    ]),
    .init(title: "Film Base", symbol: "square.stack.3d.down.right", section: .film, enable: "film_render.base.active", basic: 1, controls: [
        .slider("Density", "film_render.base.scale", 0...2, 0.01),
        .slider("Tilt", "film_render.base.tilt", -1...1, 0.01),
        .slider("Cyan", "film_render.base.cyan", 0...2, 0.01),
        .slider("Magenta", "film_render.base.magenta", 0...2, 0.01),
        .slider("Yellow", "film_render.base.yellow", 0...2, 0.01)
    ]),
    .init(title: "Enlarger", symbol: "light.overhead.left", section: .print, basic: 5, controls: [
        .slider("Print exposure", "enlarger.print_exposure", 0.1...5, 0.01),
        .slider("Magenta shift", "enlarger.m_filter_shift", -50...50, 0.1),
        .slider("Yellow shift", "enlarger.y_filter_shift", -50...50, 0.1),
        .filterLink("How the magenta and yellow shifts move together."),
        .balancePrint("Balance Print", "Sets the shifts so a mid-grey prints neutral."),
        .toggle("Exposure compensation", "enlarger.print_exposure_compensation"),
        .toggle("Normalize exposure", "enlarger.normalize_print_exposure"),
        .slider("Preflash exposure", "enlarger.preflash_exposure", 0...0.5, 0.01),
        .slider("Preflash magenta", "enlarger.preflash_m_filter_shift", -50...50, 0.1),
        .slider("Preflash yellow", "enlarger.preflash_y_filter_shift", -50...50, 0.1),
        .choice("Lamp", "enlarger.illuminant", ["TH-KG3", "TH-KG3-L", "BB3200"])
    ]),
    // The same filters under the enlarger's lens, while the print is exposed. The light comes through the negative's
    // thin parts, so the print's shadows spread into its lighter parts, as a darkroom diffuser's do.
    .init(title: "Print Diffusion", symbol: "camera.filters", section: .print, enable: "enlarger.diffusion_filter.active", basic: 2, controls: [
        .choice("Filter", "enlarger.diffusion_filter.filter_family", ["black_pro_mist", "glimmerglass", "pro_mist", "cinebloom"]),
        .slider("Strength", "enlarger.diffusion_filter.strength", 0...2, 0.01),
        .slider("Spatial scale", "enlarger.diffusion_filter.spatial_scale", 0.1...3, 0.01),
        .slider("Halo warmth", "enlarger.diffusion_filter.halo_warmth", -1.5...1.5, 0.01),
        .slider("Core intensity", "enlarger.diffusion_filter.core_intensity", 0...2, 0.01),
        .slider("Core size", "enlarger.diffusion_filter.core_size", 0.1...3, 0.01),
        .slider("Halo intensity", "enlarger.diffusion_filter.halo_intensity", 0...2, 0.01),
        .slider("Bloom intensity", "enlarger.diffusion_filter.bloom_intensity", 0...2, 0.01),
        .slider("Halo size", "enlarger.diffusion_filter.halo_size", 0.1...3, 0.01),
        .slider("Bloom size", "enlarger.diffusion_filter.bloom_size", 0.1...3, 0.01)
    ]),
    .init(title: "Print Curves", symbol: "chart.xyaxis.line", section: .print, enable: "print_render.density_curves_morph.active", basic: 1, controls: [
        .slider("Gamma", "print_render.density_curves_morph.gamma_factor", 0.5...2, 0.01),
        .slider("Fast gamma", "print_render.density_curves_morph.gamma_factor_fast", 0.5...2, 0.01),
        .slider("Slow gamma", "print_render.density_curves_morph.gamma_factor_slow", 0.5...2, 0.01),
        .slider("Red gamma", "print_render.density_curves_morph.gamma_factor_red", 0.5...2, 0.01),
        .slider("Green gamma", "print_render.density_curves_morph.gamma_factor_green", 0.5...2, 0.01),
        .slider("Blue gamma", "print_render.density_curves_morph.gamma_factor_blue", 0.5...2, 0.01),
        .slider("Developer exhaustion", "print_render.density_curves_morph.developer_exhaustion", 0...1, 0.01)
    ]),
    .init(title: "Print Base", symbol: "square.stack.3d.down.right", section: .print, enable: "print_render.base.active", basic: 1, controls: [
        .slider("Density", "print_render.base.scale", 0...2, 0.01),
        .slider("Cyan", "print_render.base.cyan", 0...2, 0.01),
        .slider("Magenta", "print_render.base.magenta", 0...2, 0.01),
        .slider("Yellow", "print_render.base.yellow", 0...2, 0.01)
    ]),
    .init(title: "Glare", symbol: "light.max", section: .print, enable: "print_render.glare.active", basic: 1, controls: [
        .slider("Amount", "print_render.glare.percent", 0...0.2, 0.001),
        .slider("Roughness", "print_render.glare.roughness", 0...2, 0.01),
        .slider("Blur (px)", "print_render.glare.blur", 0...5, 0.01)
    ]),
    // The print's Glare, for the film scanned directly: it shows only then.
    .init(title: "Film Glare", symbol: "light.max", section: .scan, enable: "film_render.glare.active", basic: 1, controls: [
        .slider("Amount", "film_render.glare.percent", 0...0.2, 0.001),
        .slider("Roughness", "film_render.glare.roughness", 0...2, 0.01),
        .slider("Blur (px)", "film_render.glare.blur", 0...5, 0.01)
    ]),
    .init(title: "Scanner", symbol: "scanner", section: .scan, controls: [
        .slider("Lens blur (px)", "scanner.lens_blur", 0...5, 0.01),
        .slider("Unsharp radius (px)", "scanner.unsharp_mask.0", 0...3, 0.01),
        .slider("Unsharp amount", "scanner.unsharp_mask.1", 0...2, 0.01),
        .toggle("White correction", "scanner.white_correction"),
        .slider("White level", "scanner.white_level", 0.5...1, 0.01),
        .toggle("Black correction", "scanner.black_correction"),
        .slider("Black level", "scanner.black_level", 0...0.5, 0.01)
    ]),
    .init(title: "Colour Management", symbol: "paintpalette", section: .scan, controls: [
        .choice("Output gamut", "io.output_gamut_compress.algorithm", ["off", "oklch", "oklrab", "cam16ucs", "aces_rgc"]),
        .choice("Input gamut", "io.input_gamut_compress.algorithm", ["off", "xy"]),
        .toggle("CAT16 adaptation", "settings.use_cat16"),
        .choice("Spectral upsampling", "settings.rgb_to_raw_method", ["hanatos2025", "arctic2026beta04", "mallett2019"]),
        .toggle("Adaptation window", "settings.apply_hanatos2025_adaptation_window"),
        .slider("Output start", "io.output_gamut_compress.knee.0", 0.5...1, 0.01),
        .slider("Output limit", "io.output_gamut_compress.knee.1", 1...1.5, 0.01),
        .slider("Output curve", "io.output_gamut_compress.knee.2", 0.5...4, 0.01),
        .slider("Lightness start", "io.output_gamut_compress.lightness_compression.0", 0.5...1, 0.01),
        .slider("Lightness limit", "io.output_gamut_compress.lightness_compression.1", 1...1.5, 0.01),
        .slider("Lightness curve", "io.output_gamut_compress.lightness_compression.2", 0.5...4, 0.01),
        .choice("Input boundary", "io.input_gamut_compress.boundary", ["inscribed_hull", "locus"]),
        .slider("Hull detail", "io.input_gamut_compress.hull_detail", 1...20, 0.5),
        .choice("Input centre", "io.input_gamut_compress.center", ["D65", "reference"]),
        .slider("Input start", "io.input_gamut_compress.knee.0", 0.5...1, 0.01),
        .slider("Input limit", "io.input_gamut_compress.knee.1", 1...1.5, 0.01),
        .slider("Input curve", "io.input_gamut_compress.knee.2", 0.5...4, 0.01)
    ])
]

/// Controls that only act under some settings, shown then (or once changed): each halation model's own, a B&W film's
/// single layer, a negative's or a slide's couplers, and the gamut compressors' fine settings while they run.
@MainActor enum ControlConditions {
    static func applies(_ adjustment: Adjustment, _ model: EditorModel) -> Bool {
        let path = adjustment.id
        let lane = path.split(separator: ".").last.flatMap { Int($0) } ?? 0
        let halation = "film_render.halation.", dir = "film_render.dir_couplers."
        let highlightsOnly = model.value(halation + "highlights_only").bool
        switch path {
        case halation + "gain_ev", halation + "threshold_ev", halation + "softness_ev":
            return highlightsOnly
        case halation + "halation_renormalize", halation + "boost_ev", halation + "protect_ev", halation + "boost_range":
            return !highlightsOnly
        case dir + "inhibition_interlayer":
            return !model.filmIsBW
        case "settings.apply_hanatos2025_adaptation_window":
            return model.value("settings.rgb_to_raw_method").string == "hanatos2025"
        case "io.input_gamut_compress.hull_detail":
            return inputCompresses(model) && model.value("io.input_gamut_compress.boundary").string == "inscribed_hull"
        default: break
        }
        if path.hasPrefix(halation + "scatter_core_um") || path.hasPrefix(halation + "scatter_tail_") { return lane == 0 || !model.filmIsBW }
        if path.hasPrefix(dir + "langmuir_") {
            let positive = model.films.first { $0.id == model.film }?.positive ?? false
            return path.hasPrefix(dir + (positive ? "langmuir_receiver" : "langmuir_donor")) && (lane == 0 || !model.filmIsBW)
        }
        let output = model.value("io.output_gamut_compress.algorithm").string
        if path.hasPrefix("io.output_gamut_compress.knee") { return output != "off" }
        if path.hasPrefix("io.output_gamut_compress.lightness_compression") { return output != "off" && output != "aces_rgc" }
        if path.hasPrefix("io.input_gamut_compress."), path != "io.input_gamut_compress.algorithm" { return inputCompresses(model) }
        return true
    }

    private static func inputCompresses(_ model: EditorModel) -> Bool { model.value("io.input_gamut_compress.algorithm").string != "off" }
}

// MARK: Rows for the adjustments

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
                .inkFocus { if model.canBalancePrint { model.balancePrint() } }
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
            .inkFocus { if model.canAutoPrint { model.autoPrint() } }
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
            ChoiceRow(title: "Size", items: ExportSize.Edge.allCases.map { .option($0 == .full ? "Original" : $0.title, tag: $0.rawValue) },
                      selection: size.edge.rawValue, changed: size.edge != .full,
                      help: "Original keeps the photograph’s pixels; Long and Short Edge fit the print to a size.") { tag in
                guard let edge = ExportSize.Edge(rawValue: tag) else { return }
                fieldError = nil
                size.edge = edge; ExportSize.last = size; revision += 1
                // Developing at the print's size only makes sense on the long edge.
                if edge != .long, mode != .original { model.chooseImageSize(.original) }
            }
            if size.edge != .full {
                RevealedRows {
                    NumberRow(title: size.edge == .long ? "Long edge" : "Short edge", unit: "px", error: fieldError != nil,
                              help: "The print's pixels on that edge, border included.") {
                        PixelField(title: "Pixels", value: size.pixels, error: fieldError != nil) { pixels in
                            guard ExportSize.pixelRange.contains(pixels) else {
                                fieldError = "Enter a whole number from \(ExportSize.pixelRange.lowerBound) to \(ExportSize.pixelRange.upperBound.formatted(.number.locale(.lab))) px."
                                return false
                            }
                            fieldError = nil
                            size.pixels = pixels; ExportSize.last = size; revision += 1
                            if mode == .longestSide { fieldError = model.setLongestSide(pixels) }
                            return fieldError == nil
                        }
                    }
                    if size.edge == .long {
                        TickRow(title: "Develop at this size", isOn: Binding(get: { mode == .longestSide }, set: { on in
                                    fieldError = on ? model.setLongestSide(size.pixels) : nil
                                    if !on { model.chooseImageSize(.original) }
                                }), changed: mode == .longestSide,
                                help: "Grain and halation at the print’s size.")
                    }
                    if let fieldError { HintText(fieldError, warning: true) }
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

/// A number field's row: the label, then the field on a rule and its unit
/// in italic `dim` (§4.9).
struct NumberRow<Field: View>: View {
    let title: String
    let unit: String
    var error = false
    var help: String? = nil
    @ViewBuilder let field: Field

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RowLabel(title: title)
            Spacer(minLength: 8)
            field.frame(minWidth: 78, maxWidth: 96).frame(height: 20)
            Text(unit).font(Theme.serif(13, italic: true)).foregroundStyle(Theme.dim)
        }
        .padding(.horizontal, Theme.Size.gutter)
        .frame(height: Theme.Size.row)
        .tooltip(help)
    }
}

/// A whole number of pixels, committed on Return or when focus leaves. An
/// invalid value stays in the field until corrected; Escape restores the
/// current one. AppKit, like `ValueField`, so the inspector column can
/// focus it. The serif on a rule: `track`, `paper` while typing, `warn`
/// when the number can't be used.
struct PixelField: NSViewRepresentable {
    let title: String
    let value: Int
    var error = false
    /// Applies a typed value; false keeps the typing for correction.
    let commit: (Int) -> Bool

    func makeNSView(context: Context) -> RuledField {
        let field = RuledField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.serifFont(14.5) as NSFont
        field.textColor = Theme.NS.paper
        field.alignment = .right
        field.setAccessibilityLabel(title)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: RuledField, context: Context) {
        context.coordinator.parent = self
        field.error = error
        if field.currentEditor() == nil, !context.coordinator.rejected { field.stringValue = "\(value)" }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PixelField
        /// The field holds a value that wasn't applied.
        var rejected = false
        init(_ parent: PixelField) { self.parent = parent }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            rejected = false
            (control as? NSTextField)?.stringValue = "\(parent.value)"
            control.window?.makeFirstResponder(nil)
            return true
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            let text = field.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
            guard text != "\(parent.value)" || rejected else { return }
            rejected = !parent.commit(Int(text) ?? -1)
        }
    }
}

/// A borderless text field on a 1 pt rule: `track`, `paper` while it has the
/// keys, `warn` while its text can't be used; caret and selection never blue.
final class RuledField: NSTextField {
    var error = false { didSet { if error != oldValue { needsDisplay = true } } }
    private var editing = false { didSet { needsDisplay = true } }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            editing = true
            if let editor = currentEditor() as? NSTextView { InkTextField.style(editor) }
        }
        return became
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        editing = false
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        (error ? Theme.NS.warn : editing ? Theme.NS.paper : Theme.NS.track).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// A colour: a 14 pt swatch in a `track` ring, then its name; a click opens
/// the macOS Colours panel (§4.9).
struct ColourWellRow: View {
    let title: String
    let color: Binding<CGColor>
    var help: String? = nil
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            RowLabel(title: title, bright: hovered)
            Spacer(minLength: 8)
            Circle().fill(Color(cgColor: color.wrappedValue)).frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(Theme.track, lineWidth: 1))
            Text(Self.name(color.wrappedValue)).font(Theme.serif(14.5)).foregroundStyle(Theme.paper)
        }
        .padding(.horizontal, Theme.Size.gutter)
        .frame(height: Theme.Size.row)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: open)
        .inkFocus(activate: open)
        .tooltip(help)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(Self.name(color.wrappedValue))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
    }

    private func open() { ColourPanelLink.shared.open(color.wrappedValue, title: title) { color.wrappedValue = $0 } }

    /// White, Black, or the colour's hex code.
    static func name(_ color: CGColor) -> String {
        let hex = BorderColor(color).hex.uppercased()
        switch hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")) {
        case "FFFFFF": return "White"
        case "000000": return "Black"
        default: return hex.hasPrefix("#") ? hex : "#" + hex
        }
    }
}

/// Points the shared Colours panel at one colour well at a time.
@MainActor final class ColourPanelLink: NSObject {
    static let shared = ColourPanelLink()
    private var set: ((CGColor) -> Void)?

    func open(_ color: CGColor, title: String, set: @escaping (CGColor) -> Void) {
        let panel = NSColorPanel.shared
        self.set = nil
        panel.showsAlpha = false
        panel.color = NSColor(cgColor: color) ?? .white
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.title = title
        self.set = set
        panel.orderFront(nil)
    }
    @objc private func changed(_ panel: NSColorPanel) { set?(panel.color.cgColor) }
}

extension View {
    /// A native tooltip, or none.
    @ViewBuilder func tooltip(_ text: String?) -> some View {
        if let text { help(text) } else { self }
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

// MARK: What the Lab shows

/// Which controls the Lab keeps back (round 11, B). Each module shows its
/// first `basic` controls; the rest wait behind "N more", as do the expert
/// modules of each section. View › Panels › All Controls shows everything, and
/// a control that is off its default always shows.
struct InspectorReveal: Equatable {
    /// View › Panels › All Controls.
    var all: Bool
    /// The modules (by title) and sections ("section:Print") whose "N more" was clicked.
    var revealed: Set<String>

    init(all: Bool, revealed: Set<String> = []) { self.all = all; self.revealed = revealed }
    /// From the comma-separated default.
    init(all: Bool, stored: String) { self.init(all: all, revealed: Set(stored.split(separator: ",").map(String.init))) }

    static func sectionKey(_ section: InspectorSection) -> String { "section:" + section.rawValue }
    /// The default's new value once `key`'s "N more" is clicked.
    func revealing(_ key: String) -> String { revealed.union([key]).sorted().joined(separator: ",") }
    /// The default's new value once `key`'s "Hide" is clicked: it folds back.
    func concealing(_ key: String) -> String { revealed.subtracting([key]).sorted().joined(separator: ",") }

    func shows(section: InspectorSection) -> Bool { all || revealed.contains(Self.sectionKey(section)) }
    /// Whether a section's "N more" was clicked, so its end offers to hide
    /// them again. Not under Show All Controls: the menu item undoes that.
    func folds(section: InspectorSection) -> Bool { !all && revealed.contains(Self.sectionKey(section)) }
    /// How many of a module's controls its "Hide" line would fold away:
    /// those past the basics that are at their defaults, once it was revealed.
    func foldable(_ group: AdjustmentGroup, visible: [Adjustment], isModified: (Adjustment) -> Bool) -> Int {
        guard !all, revealed.contains(group.title) else { return 0 }
        let basics = Set(group.controls.prefix(group.basic).map(\.id))
        return visible.filter { !basics.contains($0.id) && !isModified($0) }.count
    }
    /// A module shows when it has basics, its section's extras are revealed, or something in it changed.
    func shows(_ group: AdjustmentGroup, edits: Int) -> Bool { group.basic > 0 || shows(section: group.section) || edits > 0 }
    /// A module's controls: its basics, then the rest once revealed, or any changed.
    func controls(_ group: AdjustmentGroup, isModified: (Adjustment) -> Bool) -> [Adjustment] {
        let every = all || revealed.contains(group.title)
        return group.controls.enumerated().filter { every || $0.offset < group.basic || isModified($0.element) }.map(\.element)
    }
    /// "2 more: Scanner, Colour Management", or nil when nothing is kept back.
    static func moreText(_ hidden: [String]) -> String? {
        hidden.isEmpty ? nil : "\(hidden.count) more: \(hidden.joined(separator: ", "))"
    }
    /// "Hide Scanner, Colour Management", the same line folded back; nil when
    /// everything it opened has changed and so shows anyway.
    static func hideText(_ shown: [String]) -> String? {
        shown.isEmpty ? nil : "Hide \(shown.joined(separator: ", "))"
    }
}

extension AdjustmentInspector {
    /// View › Panels › All Controls. Returns the new state.
    @discardableResult static func toggleAllControls(in defaults: UserDefaults = .standard) -> Bool {
        let on = !defaults.bool(forKey: allControlsKey)
        defaults.set(on, forKey: allControlsKey)
        return on
    }
}

// MARK: Counting edits

/// What each tab holds, for the dots and counts on the tabs, sections and
/// modules (§4.8): every control that differs from its default.
@MainActor enum InspectorEdits {
    static func isModified(_ adjustment: Adjustment, _ model: EditorModel) -> Bool {
        switch adjustment {
        case .slider(_, let path, _, _), .toggle(_, let path), .choice(_, let path, _): model.isModified(path)
        case .stockSlider(_, let path, let index, _, _, _): model.isStockModified(path, index)
        case .balancePrint, .filterLink: false
        }
    }
    static func count(_ group: AdjustmentGroup, _ model: EditorModel) -> Int {
        (group.enable.map(model.isModified) == true ? 1 : 0) + group.controls.filter { isModified($0, model) }.count
            + (group.title == "Scanner" && model.isModified(ViewingLightRow.path) ? 1 : 0)
    }
    static func count(_ section: InspectorSection, _ model: EditorModel) -> Int {
        var count = adjustmentGroups.filter { $0.section == section }.map { Self.count($0, model) }.reduce(0, +)
        switch section {
        case .camera: count += ["camera.exposure_compensation_ev", FilmFormatPicker.path, LensFilter.path, "camera.lens_blur_um"].filter(model.isModified).count
        case .film: count += [filmDevelopmentPath, EditorModel.noFilmPath, GrainSimpleRows.monochrome].filter(model.isModified).count
        case .print: count += (scanFilmModified(model) ? 1 : 0) + (model.isModified(printDevelopmentPath) ? 1 : 0)
        // The output colour space and its curve are Print's (`outputTabCount`).
        case .scan: break
        }
        return count
    }
    static let filmDevelopmentPath = "film_render.development_time", printDevelopmentPath = "print_render.development_time"
    /// The modules of a film's own process, hidden with no film.
    static let filmOnlyGroups: Set<String> = ["Film Curves", "DIR Couplers"]
    /// "Profile default", then each time the stock was measured at.
    static func developmentItems(_ stock: Stock) -> [ChoiceItem] {
        [.option("Profile default", tag: "")] + stock.times.map { .option("\($0.formatted(.number.locale(.lab))) min", tag: "\($0)") }
    }
    /// The menu tag for a development time: empty for the profile's default (null or 0).
    static func developmentTag(_ value: JSONValue) -> String {
        let minutes = value.double
        return value == .null || minutes == 0 ? "" : "\(minutes)"
    }
    static func scanFilmModified(_ model: EditorModel) -> Bool {
        model.value("io.scan_film").bool != (model.films.first { $0.id == model.film }?.positive ?? false)
    }
    static func outputCount(_ model: EditorModel) -> Int {
        (model.previewSpace != SaveSettings.colorSpaces[0] ? 1 : 0) + (model.isModified("io.output_cctf_encoding") ? 1 : 0)
    }

    static let whiteBalancePaths = ["io.raw_white_balance.mode", "io.raw_white_balance.temperature", "io.raw_white_balance.tint"]
    static let inputPaths = ["io.input_interpretation.mode", "io.input_interpretation.color_space", "io.input_interpretation.linear",
                             "io.input_color_space", "io.input_cctf_decoding"]
    static func brightnessCount(_ model: EditorModel) -> Int {
        (model.matchesBrightness != model.autoPlaceNewImages ? 1 : 0) + (model.exposureOffsetModified ? 1 : 0)
            + ["camera.auto_exposure", "camera.auto_exposure_method"].filter(model.isModified).count
    }
    static func prepCount(_ model: EditorModel) -> Int {
        var count = brightnessCount(model)
        count += (prepToneControls + prepColorControls + prepDetailControls + printToneControls)
            .filter { isModified($0, model) }.count
        count += ColorMixer.paths.filter(model.isModified).count
        if model.isRaw {
            count += whiteBalancePaths.filter(model.isModified).count
            if model.lensCorrectionSupported, model.isModified(EditorModel.lensCorrectionPath) { count += 1 }
        } else {
            count += inputPaths.filter(model.isModified).count
        }
        return count
    }
    static func labCount(_ model: EditorModel) -> Int {
        InspectorSection.allCases.map { count($0, model) }.reduce(0, +) + EffectsTab.count(model)
    }
    static func outputTabCount(_ model: EditorModel) -> Int {
        (model.isModified(ImageSize.targetPath) ? 1 : 0) + (model.border.enabled ? 1 : 0) + outputCount(model)
    }
    static func count(_ tab: InspectorTab, _ model: EditorModel) -> Int {
        switch tab {
        case .prep: prepCount(model)
        case .lab: labCount(model)
        case .effects: EffectsTab.count(model)
        case .output: outputTabCount(model)
        }
    }
}

// MARK: The panel

/// The top of the inspector column: Adjustments, then the edit count and Reset (§4.8).
struct PaneHeader: View {
    let model: EditorModel

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            paneWord("Adjustments", pane: .adjustments, help: "Show the adjustments (⌥⌘I)")
            Spacer(minLength: 0)
            if model.source != nil {
                // Emulsion counts the aberration (Effects) already.
                let edits = [InspectorTab.prep, .lab, .output].map { InspectorEdits.count($0, model) }.reduce(0, +)
                if edits > 0 {
                    (Text("\(edits)").font(Theme.serif(14, weight: 700, italic: true)).foregroundColor(Theme.paper)
                        + Text(edits == 1 ? " edit" : " edits").font(Theme.serif(14, italic: true)).foregroundColor(Theme.dim))
                        .accessibilityLabel("\(edits) \(edits == 1 ? "edit" : "edits")")
                }
                WordButton(title: "Reset",
                           help: "Every tab back to its defaults, keeping film, paper, crop and border. You can undo this.",
                           action: model.reset)
                    .disabled(!model.hasCatalog || model.cropping)
            }
        }
        .padding(.horizontal, Theme.Size.gutter)
        .padding(.top, 13)
        .frame(height: Theme.Size.paneHeader, alignment: .top)
    }

    private func paneWord(_ title: String, pane: InspectorPane, help: String) -> some View {
        let chosen = model.inspectorPane == pane
        return Button { model.inspectorPane = pane } label: {
            Text(title).font(Theme.ui(12, weight: .medium)).foregroundStyle(chosen ? Theme.paper : Theme.dim)
        }
        .buttonStyle(InkPressStyle())
        .inkFocus { model.inspectorPane = pane }
        .help(help)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// Prep, Lab and Output in type; the chosen one underlined in pencil, and a
/// tab holding edits marked with the dot and its count (§4.8).
struct InspectorTabs: View {
    let model: EditorModel
    @Binding var tab: InspectorTab

    var body: some View {
        // The tabs as one pill, the chosen one lit, as in QLab.
        TabPills(counts: Dictionary(uniqueKeysWithValues: InspectorTab.inDevelop.map { ($0, InspectorEdits.count($0, model)) }), tab: $tab)
    }
}

/// The tabs' row, from their edit counts: the words one gap apart (from
/// the last ink of one, its count if it has one, to the next), on one
/// baseline, their capitals centred between the rules.
struct TabRow: View {
    let counts: [InspectorTab: Int]
    @Binding var tab: InspectorTab
    /// What a click on a tab's count shows: its edits, with ↺ and Reset.
    var edits: ((InspectorTab, @escaping () -> Void) -> AnyView)? = nil

    var body: some View {
        // Top-aligned: every title starts at its word's top and nothing in
        // a word reaches above it, so the titles share one baseline.
        HStack(alignment: .top, spacing: TabWord.gap) {
            ForEach(InspectorTab.inDevelop, id: \.self) { item in
                TabWord(title: item.title, chosen: tab == item, count: counts[item] ?? 0, edits: edits.map { make in { dismiss in make(item, dismiss) } }) { tab = item }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, Theme.Size.gutter)
        .padding(.top, TabWord.topInset(row: Theme.Size.tabRow))
        .frame(height: Theme.Size.tabRow, alignment: .top)
        .overlay(alignment: .top) { InkRule() }
        .overlay(alignment: .bottom) { InkRule() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Inspector tabs")
    }
}

/// A tab in type: Newsreader 21, the chosen one 700 in `paper` and
/// underlined in pencil, with the dot and count of its edits (§4.8).
struct TabWord: View {
    let title: String
    let chosen: Bool
    var count = 0
    /// The list a click on the count opens; none, and the count is a mark.
    var edits: ((@escaping () -> Void) -> AnyView)? = nil
    let choose: () -> Void
    @State private var hovered = false
    @State private var listShown = false

    /// The space between one word (its count, if any) and the next.
    static let gap: CGFloat = 24
    static let size: CGFloat = 18

    /// How far below the row's top a title's line starts so that its
    /// capitals sit in the middle of the row: as much room over the
    /// capitals as under the baseline. The weights share these metrics.
    static func topInset(row: CGFloat) -> CGFloat {
        let font = Theme.serifFont(size, weight: 700)
        let ascent = CTFontGetAscent(font), cap = CTFontGetCapHeight(font)
        return ((row - cap) / 2 - (ascent - cap)).rounded()
    }

    /// The title's width set in `weight`, without tracking.
    static func width(_ title: String, weight: CGFloat) -> CGFloat {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: title, attributes: [.font: Theme.serifFont(size, weight: weight)]))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }
    /// The tracking that sets a title as wide in 500 as in 700: the 700
    /// closes up and the 500 opens out by the same fraction of a point
    /// (0.2 to 0.5 pt between letters), so choosing a tab neither moves
    /// the others nor leaves a chosen word's gaps wider than the rest.
    static func tracking(_ title: String, chosen: Bool) -> CGFloat {
        guard title.count > 1 else { return 0 }
        let half = (width(title, weight: 700) - width(title, weight: 500)) / CGFloat(title.count - 1) / 2
        return chosen ? -half : half
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button(action: choose) {
                // Both weights' widths, so the word is the same size chosen or not.
                ZStack(alignment: .leading) {
                    Text(title).font(Theme.serif(Self.size, weight: 700)).tracking(Self.tracking(title, chosen: true)).hidden()
                    Text(title).font(Theme.serif(Self.size, weight: 500)).tracking(Self.tracking(title, chosen: false)).hidden()
                    Text(title).font(Theme.serif(Self.size, weight: chosen ? 700 : 500)).tracking(Self.tracking(title, chosen: chosen))
                        .foregroundStyle(chosen ? Theme.paper : hovered ? Theme.label : Theme.dim)
                }
                .padding(.bottom, 5)
                .pencilUnderline(chosen, height: 6, offset: 0)
            }
            .buttonStyle(InkPressStyle())
            .onHover { hovered = $0 }
            .inkFocus(activate: choose)
            .accessibilityLabel(count > 0 ? "\(title), \(count) \(count == 1 ? "edit" : "edits")" : title)
            .accessibilityAddTraits(chosen ? [.isSelected, .isButton] : .isButton)
            // In the flow, so the gap after a tab with edits starts at its
            // count. Hangs from the title's top, never above it.
            if count > 0 {
                countMark
            }
        }
    }

    @ViewBuilder private var countMark: some View {
        let mark = HStack(alignment: .top, spacing: 0) {
            EditDot().padding(.leading, 5).padding(.trailing, 3).padding(.top, 6)
            Text("\(count)").font(Theme.ui(10.5, weight: .semibold)).foregroundStyle(Theme.label).padding(.top, 1)
        }
        if let edits {
            Button { listShown.toggle() } label: { mark }
                .buttonStyle(InkPressStyle())
                .popover(isPresented: $listShown, arrowEdge: .bottom) { edits { listShown = false } }
                .tooltip("Show the \(count == 1 ? "edit" : "edits") on \(title)")
                .accessibilityLabel("\(count) \(count == 1 ? "edit" : "edits") on \(title)")
        } else {
            mark.accessibilityHidden(true)
        }
    }
}

struct AdjustmentInspector: View {
    let model: EditorModel
    @AppStorage("expandedAdjustments") private var expanded = "Enlarger"
    @AppStorage("inspectorTab") private var tab = InspectorTab.prep
    /// View › Panels › All Controls: every control, as the Lab's Advanced
    /// controls switch did. Off, each module shows the few most photographs
    /// need, plus any setting that is off its default.
    @AppStorage(Self.allControlsKey) private var allControls = false
    /// The modules and sections whose "N more" were opened.
    @AppStorage(Self.moreKey) private var moreShown = ""
    /// The column is too short for the scope over the settings, which come first.
    @State private var short = false
    static let shortHeight: CGFloat = 470
    static let allControlsKey = "labAllControls", moreKey = "moreAdjustments"

    var body: some View {
        // The histogram, film and paper, and the tabs stay put above the
        // tab's scrolling sections, so every tab opens with the stocks in view.
        // The histogram and the tabs stay put; the film card, with the paper and the preset, scrolls
        // with the tab's settings, so a long tab has the whole column.
        VStack(spacing: 0) {
            ScopePanelView(histogram: model.histogram, waveform: model.waveform, folded: short)
                .padding(.horizontal, Theme.Size.gutter)
                .padding(.top, 14)
                .padding(.bottom, 10)
            InspectorTabs(model: model, tab: $tab)
                // Output's settings are in Print now.
                .onAppear { if tab == .output { tab = .prep } else if tab == .effects { tab = .lab } }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        StockPicker(model: model).padding(.top, 10)
                        switch tab {
                        case .prep: prep
                        case .lab: lab
                        case .effects: lab
                        case .output: prep
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    // Develop's sections fold and open by their heads.
                    .environment(\.inkFoldPanel, "develop")
                }
                .scrollIndicators(.automatic)
                // A retouching tool taken brings its section into view, after its tab is shown.
                .onChange(of: model.retouch.tool) { _, tool in
                    guard let tool else { return }
                    DispatchQueue.main.async {
                        withAnimation(.easeInOut(duration: 0.25)) { reader.scrollTo(tool, anchor: .top) }
                    }
                }
            }
            ResetEditsBar(model: model)
        }
        .onGeometryChange(for: Bool.self) { $0.size.height < Self.shortHeight } action: { short = $0 }
        .disabled(!model.hasCatalog)
    }

    // MARK: Prep

    @ViewBuilder private var prep: some View {
        if model.isRaw {
            WhiteBalanceSection(model: model)
        }
        InkSection(title: "Brightness", edited: InspectorEdits.brightnessCount(model) > 0) {
            TickRow(title: model.isRaw ? "Match camera brightness" : "Match original brightness",
                    isOn: Binding(get: { model.matchesBrightness }, set: { model.setMatchesBrightness($0) }),
                    changed: model.matchesBrightness != model.autoPlaceNewImages,
                    help: model.isRaw
                        ? "Develops the RAW about as bright as the camera’s preview."
                        : "Develops the photograph about as bright as the file.")
            LabeledSlider(title: "Exposure (EV)", value: model.exposureOffset, range: model.exposureOffsetRange, step: 0.05,
                          defaultValue: 0, modified: model.exposureOffsetModified, reset: model.resetExposureOffset,
                          editing: { $0 ? model.beginInteraction() : model.endInteraction() },
                          help: model.matchesBrightness
                              ? "Brighter or darker than the match, in stops."
                              : "Brightens or darkens the scene before the film, in stops.")
            if let note = model.brightnessMatchNote { HintText(note) }
            // While matched the meter only sets where the highlight limit
            // starts, so it shows when matching is off, or when changed.
            if !model.brightnessMatchActive || model.isModified("camera.auto_exposure") || model.isModified("camera.auto_exposure_method") {
                TickRow(title: "Auto exposure", isOn: model.toggle("camera.auto_exposure"), changed: model.isModified("camera.auto_exposure"),
                        help: "Automatic exposure.")
                if model.value("camera.auto_exposure").bool {
                    RevealedRows {
                        control(.choice("Metering", "camera.auto_exposure_method", ["scene", "average", "median", "center_weighted", "partial", "matrix", "multi_zone", "highlight_weighted"]))
                    }
                }
            }
        }
        toneSection
        controlSection("Colour", prepColorControls)
        ColorMixerSection(model: model)
        controlSection("Detail", prepDetailControls)
        // Mended before the film, so its grain covers the repair.
        SpottingSection(model: model).id(RetouchTool.spotting)
        // The curve, where it is looked for.
        CurveSection(model: model)
        // How the file is read; set once per photograph.
        if model.isRaw {
            if model.lensCorrectionSupported {
                InkSection(title: "Lens", edited: model.isModified(EditorModel.lensCorrectionPath)) {
                    TickRow(title: "Lens corrections", isOn: model.toggle(EditorModel.lensCorrectionPath),
                            changed: model.isModified(EditorModel.lensCorrectionPath),
                            help: "Corrects the lens’s distortion and vignetting.")
                }
            }
        } else {
            InkSection(title: nil) { inputColour }
        }
    }

    /// Tone, on the scene before the film or on the print after it. Both apply; the switch picks which one shows.
    @ViewBuilder private var toneSection: some View {
        let onPrint = PrintTone.onPrint(model)
        let scene = prepToneControls.filter { control in
            allControls || !prepAdvancedTonePaths.contains(control.id) || InspectorEdits.isModified(control, model)
        }
        let shown = onPrint ? printToneControls + prepToneControls.filter { $0.id.hasPrefix("post.") } : scene
        let timed = model.printsOnPaper && model.isModified(PrintTone.printExposure)
        let toned = (prepToneControls + printToneControls).contains { InspectorEdits.isModified($0, model) }
        InkSection(title: "Tone", edited: timed || toned) {
            if model.printsOnPaper {
                // The print's exposure, in one place whichever side Tone is on.
                PrintExposureRow(model: model)
                ChoiceRow(title: "Tone on", items: [.option("Scene", tag: PrintTone.scene), .option("Print", tag: PrintTone.print)],
                          selection: onPrint ? PrintTone.print : PrintTone.scene, changed: false,
                          help: ControlHelp.text(PrintTone.mode)) { model.set(PrintTone.mode, .string($0)) }
            }
            if onPrint { PrintToneHead(model: model) }
            ForEach(shown) { control($0) }
        }
    }

    private func controlSection(_ title: String, _ controls: [Adjustment]) -> some View {
        InkSection(title: title, edited: controls.contains { InspectorEdits.isModified($0, model) }) {
            ForEach(controls) { control($0) }
        }
    }

    /// How long the film or paper develops, for stocks measured at several
    /// times. The stocks themselves are chosen from the label under the photograph.
    @ViewBuilder private func developmentTime(stock: Stock?, path: String, label: String, help: String) -> some View {
        if let stock, stock.times.count > 1 {
            let current = model.value(path)
            ChoiceRow(title: label, items: InspectorEdits.developmentItems(stock), selection: InspectorEdits.developmentTag(current),
                      changed: model.isModified(path), help: help) { tag in
                model.set(path, Double(tag).map { .number($0) } ?? .null)
            }
        }
    }

    // MARK: Lab

    @ViewBuilder private var lab: some View {
        let scanning = model.value("io.scan_film").bool
        // Show All Controls is a menu item, and the Lab's old Advanced
        // controls switch set the same default: say so where it shows,
        // with the way back.
        if allControls {
            MoreLine(text: "Showing all controls. Show fewer", ellipsis: false,
                     help: "Shows only the main controls, and those changed.") {
                allControls = false
            }
            .padding(.top, 10)
        }
        // The printer's hands at the enlarger, first in the Lab: only with a print.
        if !scanning { DodgeBurnSection(model: model).id(RetouchTool.dodgeBurn) }
        InkSection(title: "Camera", edited: InspectorEdits.count(.camera, model) > 0) {
            control(.slider("Negative exposure", "camera.exposure_compensation_ev", -5...5, 0.1))
            FilmFormatPicker(model: model)
            if shows(LensFilter.path, section: .camera) { control(LensFilter.control) }
            let lensBlur = shows("camera.lens_blur_um", section: .camera)
            if lensBlur { control(.slider("Lens blur (µm)", "camera.lens_blur_um", 0...100, 0.1)) }
            modules(.camera, ruledFirst: true)
            moreLine(.camera, loose: (model.isModified(LensFilter.path) ? [] : ["Lens filter"]) + (model.isModified("camera.lens_blur_um") ? [] : ["Lens blur"]))
        }
        // The lens's chromatic aberration, with the camera (it was the Effects tab).
        EffectsTab(model: model)
        let filmStock = model.films.first { $0.id == model.film }
        InkSection(title: "Film", edited: InspectorEdits.count(.film, model) > 0) {
            developmentTime(stock: filmStock, path: InspectorEdits.filmDevelopmentPath, label: "Development",
                            help: "Film development time. Longer gives more density and contrast.")
            modules(.film, ruledFirst: (filmStock?.times.count ?? 0) > 1)
            moreLine(.film)
        }
        // The film on the lab's scanner: its settings in place of the print's.
        if model.paperIsScanner && !scanning {
            ScannerSection(model: model, skipped: !model.labScans)
        } else {
            printSection(scanning: scanning)
        }
        // The output colour space and its curve are chosen in Print (`PrintColourSection`).
        InkSection(title: "Scan & Colour", edited: InspectorEdits.count(.scan, model) > 0) {
            modules(.scan, ruledFirst: false)
            moreLine(.scan)
        }
    }

    @ViewBuilder private func printSection(scanning: Bool) -> some View {
        let scanSwitch = scanning || shows(section: .print)
        let paperStock = scanning ? nil : model.papers.first { $0.id == model.paper }
        let printTime = (paperStock?.times.count ?? 0) > 1
        InkSection(title: "Print", edited: InspectorEdits.count(.print, model) > 0, skipped: scanning ? "skipped" : nil) {
            developmentTime(stock: paperStock, path: InspectorEdits.printDevelopmentPath, label: "Print development",
                            help: "Paper development time. Longer gives deeper blacks and more contrast.")
            // Here rather than beside the stocks: few photographs want it.
            if scanSwitch {
                TickRow(title: "Scan film directly", isOn: model.toggle("io.scan_film"), changed: InspectorEdits.scanFilmModified(model),
                        help: "Scan the film without printing it, as for slides. The paper and its settings are skipped.")
            }
            modules(.print, ruledFirst: scanSwitch || printTime, skipped: scanning)
            if !scanning { moreLine(.print, loose: ["Scan film directly"]) }
        }
    }

    // MARK: "N more"

    private var reveal: InspectorReveal { InspectorReveal(all: allControls, stored: moreShown) }
    private func revealMore(_ key: String) { moreShown = reveal.revealing(key) }
    private func hideMore(_ key: String) { moreShown = reveal.concealing(key) }
    /// Whether a section's extra controls (the expert modules, loose rows) show.
    private func shows(section: InspectorSection) -> Bool { reveal.shows(section: section) }
    /// Whether a section's loose control shows: it's revealed, or changed.
    private func shows(_ path: String, section: InspectorSection) -> Bool { shows(section: section) || model.isModified(path) }
    private func shows(_ group: AdjustmentGroup) -> Bool {
        // Grain always shows, with its two plain sliders before the emulsions' detail. With no film, the
        // film's own curves and couplers don't apply.
        if model.value(EditorModel.noFilmPath).bool, InspectorEdits.filmOnlyGroups.contains(group.title) { return false }
        if group.title == "Film Glare", !model.value("io.scan_film").bool, InspectorEdits.count(group, model) == 0 { return false }
        return group.title == "Grain" || reveal.shows(group, edits: InspectorEdits.count(group, model))
    }
    private func shownControls(_ group: AdjustmentGroup) -> [Adjustment] {
        reveal.controls(group) { InspectorEdits.isModified($0, model) }
    }
    /// Whether a control draws: a B&W film has one grain lane, not three.
    private func isVisible(_ adjustment: Adjustment) -> Bool {
        if case .stockSlider(_, _, _, _, _, let bw) = adjustment, model.filmIsBW, bw == nil { return false }
        return ControlConditions.applies(adjustment, model) || InspectorEdits.isModified(adjustment, model)
    }
    private func visibleCount(_ group: AdjustmentGroup) -> Int { group.controls.filter(isVisible).count }

    /// "2 more: Scanner, Colour Management…" at a section's end, for the
    /// modules and rows it keeps back (round 11, B). Once clicked, the same
    /// place reads "Hide Scanner, Colour Management" to fold them back.
    /// `loose` names the section's rows that hide when folded (unchanged).
    @ViewBuilder private func moreLine(_ section: InspectorSection, loose: [String] = []) -> some View {
        let key = InspectorReveal.sectionKey(section)
        let modules = adjustmentGroups.filter { $0.section == section }
        let hidden = modules.filter { !shows($0) }.map(\.title) + loose
        // What folding would hide: the expert modules nobody changed.
        let foldable = modules.filter { $0.basic == 0 && InspectorEdits.count($0, model) == 0 }.map(\.title) + loose
        if !shows(section: section), let text = InspectorReveal.moreText(hidden) {
            MoreLine(text: text) { revealMore(key) }
                .padding(.top, 6)
        } else if reveal.folds(section: section), let text = InspectorReveal.hideText(foldable) {
            MoreLine(text: text, ellipsis: false, help: MoreLine.hideHelp) { hideMore(key) }
                .padding(.top, 6)
        }
    }

    // MARK: Modules

    @ViewBuilder private func modules(_ section: InspectorSection, ruledFirst: Bool, skipped: Bool = false) -> some View {
        let groups = adjustmentGroups.filter { $0.section == section && shows($0) }
        ForEach(Array(groups.enumerated()), id: \.element.id) { offset, group in
            let shown = shownControls(group).filter(isVisible)
            let enabled = group.enable.map { model.toggle($0) }
            let fewer = reveal.foldable(group, visible: shown) { InspectorEdits.isModified($0, model) }
            module(group.title, help: ControlHelp.group(group.title), enabled: enabled, summary: summary(group),
                   edited: InspectorEdits.count(group, model) > 0, skipped: skipped, ruled: offset > 0 || ruledFirst,
                   more: visibleCount(group) - shown.count, showMore: { revealMore(group.title) },
                   fewer: fewer, showFewer: { hideMore(group.title) }) {
                if group.title == "Print Curves" { ToneGraphView(model: model).padding(.horizontal, Theme.Size.gutter).padding(.vertical, 6) }
                if group.title == "Grain" { GrainSimpleRows(model: model) }
                if group.title == "Halation" { HalationRows(model: model) }
                if group.title == "Scanner" { ViewingLightRow(model: model) }
                ForEach(shown) { control($0) }
            }
        }
    }

    private func module<Content: View>(_ title: String, help: String?, enabled: Binding<Bool>? = nil, summary: String?, edited: Bool,
                                       skipped: Bool = false, ruled: Bool = true, more: Int = 0, showMore: @escaping () -> Void = {},
                                       fewer: Int = 0, showFewer: @escaping () -> Void = {},
                                       @ViewBuilder content: @escaping () -> Content) -> some View {
        let open = Binding(
            get: { expanded.split(separator: ",").contains(Substring(title)) },
            set: { open in
                var titles = expanded.split(separator: ",").map(String.init).filter { $0 != title }
                if open { titles.append(title) }
                expanded = titles.joined(separator: ",")
                // Opened, a module shows all its controls; its "Hide" line folds it back to the basics.
                if open { revealMore(title) }
            })
        return InkModule(title: title, help: help, enabled: enabled, summary: summary, edited: edited, skipped: skipped, ruled: ruled,
                         open: open, more: more, showMore: showMore, fewer: fewer, showFewer: showFewer, content: content)
    }

    /// A folded module's summary: its first slider's value.
    private func summary(_ group: AdjustmentGroup) -> String? {
        for control in group.controls {
            switch control {
            case .slider(_, PrintTone.printExposure, _, _):
                return PrintTone.words(ofMultiplier: model.value(PrintTone.printExposure).double)
            case .slider(_, let path, _, let step):
                return model.value(path).double.formatted(.number.locale(.lab).precision(.fractionLength(0...LabeledSlider.decimals(step))))
            case .stockSlider(_, let path, let index, let range, let step, _):
                return model.stockNumber(path, index, range: range, step: step).wrappedValue
                    .formatted(.number.locale(.lab).precision(.fractionLength(0...LabeledSlider.decimals(step))))
            case .choice(_, let path, _):
                return optionTitle(model.value(path).string)
            default: continue
            }
        }
        return nil
    }

    /// How a non-RAW photograph's values are read: automatically from its
    /// profile and tags, as an assumed colour space, or (Manual) by the input
    /// colour space and curve, as every file was read before.
    @ViewBuilder private var inputColour: some View {
        let colour = model.inputColour
        let edited = InspectorEdits.inputPaths.contains(where: model.isModified)
        module("Input Colour", help: ControlHelp.group("Input Colour"), summary: colour == .null ? nil : colour["summary"].string, edited: edited, ruled: false) {
            let assumed = ["sRGB", "Display P3", "Adobe RGB (1998)", "ProPhoto RGB", "ITU-R BT.2020"]
            ChoiceRow(title: "Read as", items: [.option("Automatic", tag: "auto"), .header("Assume")] + assumed.map { .option($0, tag: "assume:" + $0) } + [.divider, .option("Manual", tag: "manual")],
                      selection: model.inputInterpretation.wrappedValue, changed: model.isModified("io.input_interpretation.mode"),
                      help: "How the file’s colours are read. Automatic uses its profile, or sRGB.") {
                model.inputInterpretation.wrappedValue = $0
            }
            switch model.value("io.input_interpretation.mode").string {
            case "assume":
                RevealedRows {
                    TickRow(title: "Linear values", isOn: model.toggle("io.input_interpretation.linear"),
                            changed: model.isModified("io.input_interpretation.linear"), help: ControlHelp.text("io.input_interpretation.linear"))
                }
            case "manual":
                RevealedRows {
                    control(.choice("Colour space", "io.input_color_space", ["sRGB", "Display P3", "Adobe RGB (1998)", "ProPhoto RGB", "ITU-R BT.2020", "ACES2065-1", "ACEScg"]))
                    TickRow(title: "Decode the curve", isOn: model.toggle("io.input_cctf_decoding"),
                            changed: model.isModified("io.input_cctf_decoding"), help: ControlHelp.text("io.input_cctf_decoding"))
                }
            default: EmptyView()
            }
            if colour != .null {
                ReadoutRow(title: "Reads", value: colour["summary"].string, italic: true)
                if colour["automatic"].string != colour["summary"].string { ReadoutRow(title: "Automatic", value: colour["automatic"].string, italic: true) }
                if !colour["warning"].string.isEmpty { HintText(colour["warning"].string, warning: true) }
            }
        }
    }

    private func control(_ adjustment: Adjustment) -> some View { AdjustmentControl(model: model, adjustment: adjustment) }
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
                .inkFocus { if model.canExport && !model.cropping { model.exportPanel() } }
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

// Crop's Angle slider, until crop gets its dial (step 6).
/// A small slider that double-click or Option-click resets to its neutral
/// value. AppKit, because NSSlider tracks the mouse itself and
/// SwiftUI's tap gestures on a Slider never fire. A double-click's first
/// click still moves the knob; the second resets.
struct ResettableSlider: NSViewRepresentable {
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    /// The default: on macOS 26 the track fills from here to the knob, so a
    /// moved slider shows where it started.
    var neutral: Double? = nil
    let editing: (Bool) -> Void
    let reset: () -> Void
    /// AppKit's tooltip: SwiftUI's `.help` doesn't reach a hosted NSView.
    var toolTip: String? = nil

    func makeNSView(context: Context) -> NSSlider {
        let slider = Control()
        slider.isContinuous = true
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.changed(_:))
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        let slider = slider as! Control
        slider.editing = editing
        slider.reset = reset
        slider.setAccessibilityLabel(title)
        if slider.toolTip != toolTip { slider.toolTip = toolTip }
        // SwiftUI applies its environment's control size after makeNSView.
        if slider.controlSize != .small { slider.controlSize = .small }
        if slider.minValue != range.lowerBound { slider.minValue = range.lowerBound }
        if slider.maxValue != range.upperBound { slider.maxValue = range.upperBound }
        // neutralValue needs the macOS 26 SDK, which release CI's Xcode 16
        // lacks; builds from it fill the track from the minimum, as before.
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let neutral = min(max(neutral ?? range.lowerBound, range.lowerBound), range.upperBound)
            if slider.neutralValue != neutral { slider.neutralValue = neutral }
        }
        #endif
        slider.wanted = value.wrappedValue
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject {
        var parent: ResettableSlider
        init(_ parent: ResettableSlider) { self.parent = parent }
        @objc func changed(_ slider: NSSlider) {
            parent.value.wrappedValue = slider.doubleValue
            // Read back the snapped value at once rather than waiting for
            // updateNSView, so the knob's target is current when a drag ends.
            (slider as! Control).wanted = parent.value.wrappedValue
        }
    }

    final class Control: NSSlider {
        var editing: (Bool) -> Void = { _ in }
        var reset: () -> Void = {}
        /// The model's value, snapped to the step, which the knob shows.
        var wanted = 0.0 {
            didSet { if !tracking { show() } }
        }
        private var tracking = false
        private var settling: Timer?

        private func show() {
            if doubleValue != wanted { doubleValue = wanted }
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 || event.modifierFlags.contains(.option) {
                reset()
                return
            }
            settling?.invalidate()
            // NSSlider tracks the drag inside mouseDown, so it returns when the mouse is released.
            tracking = true
            editing(true)
            super.mouseDown(with: event)
            tracking = false
            editing(false)
            show()
            // On macOS 26 the slider writes its last tracked value back about
            // 0.25 s after release, which undoes the step snap and a
            // double-click's reset. Keep showing the model's value until then.
            // A default-mode timer, so it never fires during a drag.
            let until = Date(timeIntervalSinceNow: 0.6)
            // Scheduled on the main run loop, so it fires on the main thread.
            settling = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] timer in
                let shown = MainActor.assumeIsolated { () -> Bool in
                    guard let self, Date() < until else { return false }
                    self.show()
                    return true
                }
                if !shown { timer.invalidate() }
            }
        }
    }
}

/// Takes focus as it appears, selecting its text, in the inspector column
/// where SwiftUI focus doesn’t reach.
class FocusingTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            // Never while it's already being typed in (asking again ends the typing and keeps the old name), nor from
            // a panel that's hidden (the docked inspector under the floating one), nor away from another field.
            guard let self, let window = self.window, self.currentEditor() == nil, !self.isHiddenOrHasHiddenAncestor,
                  !(window.firstResponder is NSText) else { return }
            window.makeFirstResponder(self)
        }
    }
}
