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
    case develop = "Prep", emulsion = "Lab", effects = "Effects", output = "Output"
    /// The tabs Develop shows. Output's settings (size, border, the file) are Print's (`PrintPanel`).
    /// Effects (the chromatic aberration) is part of Emulsion, beside the camera's lens.
    static let inDevelop: [InspectorTab] = [.develop, .emulsion]
    /// As the tabs read. Develop is the light and the colour before the film; Emulsion is the film,
    /// its print and its scan; Effects what is added on top (as QLab's); Output is the file.
    var title: String {
        switch self { case .develop: "Develop"; case .emulsion: "Emulsion"; case .effects: "Effects"; case .output: "Output" }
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
