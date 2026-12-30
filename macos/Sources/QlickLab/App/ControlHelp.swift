import Foundation

/// The tooltips of the inspector's controls, keyed by parameter path, and of
/// its groups, keyed by title. A control without an entry has no tooltip.
enum ControlHelp {
    /// A lane of an array (`…scatter_core_um.1`) shares its array's text unless it has its own.
    static func text(_ path: String) -> String? {
        paths[path] ?? paths[path.replacingOccurrences(of: #"\.\d+$"#, with: "", options: .regularExpression)]
    }
    static func group(_ title: String) -> String? { groups[title] }

    static let film = "The film stock: its colours, contrast, grain and halation."
    static let paper = "The paper the negative is printed on."

    private static let paths: [String: String] = [
        // Prep: white balance and brightness
        "io.raw_white_balance.mode": "How the RAW’s colours are balanced before the film.",
        "io.raw_white_balance.temperature": "The light’s colour, in kelvin. Lower is cooler, higher warmer.",
        "io.raw_white_balance.tint": "Higher is greener, lower more magenta.",
        "camera.auto_exposure_method": "Which part of the photograph the meter reads.",

        // Prep: tone, colour, detail. Applied to the scene before the film.
        "prep.highlights": "Darkens or brightens the tones above mid-grey, before the film.",
        "prep.shadows": "Brightens or darkens the tones below mid-grey, before the film.",
        "post.whites": "The print’s white.",
        "post.blacks": "The print’s deepest black.",
        "prep.mixer_hue": "Turns this colour toward its neighbours.",
        "prep.mixer_saturation": "Strengthens or mutes this colour.",
        "prep.mixer_luminance": "Brightens or darkens this colour, as a filter on the lens would.",
        "prep.contrast": "The scene’s contrast, before the film’s own.",
        "prep.lift": "Raises or lowers the blacks.",
        "prep.gain": "Brightens or darkens the bright tones.",
        "prep.color_boost": "Strengthens or mutes the weaker colours most.",
        "prep.saturation": "Strengthens or mutes every colour.",
        "reprint.black_point": "The tone the picture takes as black, from 0 to 255.",
        "reprint.white_point": "The tone the picture takes as white, from 0 to 255.",
        "post.keys.c": "More or less cyan, a click at a time.",
        "post.keys.m": "More or less magenta, a click at a time.",
        "post.keys.y": "More or less yellow, a click at a time.",
        "post.keys.d": "Denser or lighter, a click at a time.",
        "reprint.keys.c": "More or less cyan, a click at a time.",
        "reprint.keys.m": "More or less magenta, a click at a time.",
        "reprint.keys.y": "More or less yellow, a click at a time.",
        "reprint.keys.d": "Denser or lighter, a click at a time.",
        "reprint.exposure": "Lighter or denser, as the Density key, in stops.",
        "reprint.warmth": "Left cooler, right warmer.",
        "reprint.tint": "Towards green on the left, magenta on the right.",
        "reprint.color_boost": "Strengthens or mutes the weaker colours most.",
        "reprint.saturation": "Strengthens or mutes every colour.",
        "reprint.brightness": "Brightens or darkens the mid-tones; black and white stay where they are.",
        "reprint.contrast": "Spreads or closes the tones about mid-grey.",
        "reprint.highlights": "Darkens or brightens the bright tones.",
        "reprint.shadows": "Brightens or darkens the dark tones.",
        "reprint.whites": "Where the picture reaches white.",
        "reprint.blacks": "Where the picture reaches black.",
        "reprint.mixer_hue": "Turns this colour toward its neighbours.",
        "reprint.mixer_saturation": "Strengthens or mutes this colour.",
        "reprint.mixer_luminance": "Brightens or darkens this colour.",
        "prep.midtone_detail": "Local contrast in the mid-tones.",

        // Develop: tone on the print, after the negative.
        "print_render.tone.mode": "Scene works before the film, Print on the print, as at the enlarger. Both apply.",
        "print_render.tone.contrast": "The paper’s grade: softer or harder.",
        "print_render.tone.brightness": "Lightens or darkens the print’s mid-tones.",
        "print_render.tone.shadows": "Lightens or darkens the print’s shadows.",
        "print_render.tone.highlights": "Lightens or darkens the print’s highlights.",

        // Prep: how the file is read
        "io.input_interpretation.linear": "The file holds linear values.",
        "io.input_color_space": "The colour space the file’s values are in.",
        "io.input_cctf_decoding": "Decodes the colour space’s curve to linear light.",

        // Lab: camera
        "camera.exposure_compensation_ev": "Over- or underexposes the negative. With Enlarger › Exposure compensation on, the print keeps its brightness.",
        "camera.film_format_mm": "The film format. A smaller format shows grain and halation larger.",
        "camera.lens_blur_um": "Softness of the taking lens. 0 is perfectly sharp.",
        "camera.color_filter": "A coloured filter on the lens.",

        // Lens Diffusion
        "camera.diffusion_filter.filter_family": "The diffusion filter in front of the lens.",
        "camera.diffusion_filter.strength": "The filter’s grade, from 1/8 to 2.",
        "camera.diffusion_filter.spatial_scale": "How far the halo spreads.",
        "camera.diffusion_filter.halo_warmth": "Warms or cools the halo.",
        "camera.diffusion_filter.core_intensity": "Diffused light kept close to the highlights. 1 is the filter’s own.",
        "camera.diffusion_filter.core_size": "Size of that close light. 1 is the filter’s own.",
        "camera.diffusion_filter.halo_intensity": "Strength of the halo. 1 is the filter’s own.",
        "camera.diffusion_filter.bloom_intensity": "Strength of the wide bloom. 1 is the filter’s own.",
        "camera.diffusion_filter.halo_size": "Size of the halo. 1 is the filter’s own.",
        "camera.diffusion_filter.bloom_size": "Size of the wide bloom. 1 is the filter’s own.",
        // Print Diffusion
        "enlarger.diffusion_filter.filter_family": "The diffusion filter under the enlarger’s lens: the shadows glow into the lighter parts.",
        "enlarger.diffusion_filter.strength": "The filter’s grade, from 1/8 to 2.",
        "enlarger.diffusion_filter.spatial_scale": "How far the glow spreads.",
        "enlarger.diffusion_filter.halo_warmth": "Warms or cools the glow.",
        "enlarger.diffusion_filter.core_intensity": "Diffused light kept close to the highlights. 1 is the filter’s own.",
        "enlarger.diffusion_filter.core_size": "Size of that close light. 1 is the filter’s own.",
        "enlarger.diffusion_filter.halo_intensity": "Strength of the halo. 1 is the filter’s own.",
        "enlarger.diffusion_filter.bloom_intensity": "Strength of the wide bloom. 1 is the filter’s own.",
        "enlarger.diffusion_filter.halo_size": "Size of the halo. 1 is the filter’s own.",
        "enlarger.diffusion_filter.bloom_size": "Size of the wide bloom. 1 is the filter’s own.",

        // Grain, Halation, DIR Couplers: the settings beyond those the engine explains itself
        "film_render.grain.density_min": "The negative’s thinnest density, where the grain starts.",
        "film_render.halation.highlights_only": "Only the highlights glow. Off, the whole image spreads.",
        "film_render.halation.halation_renormalize": "Keeps the image as bright as the glow spreads.",
        "film_render.halation.boost_ev": "Brightens the highlights that spread, in stops.",
        "film_render.halation.protect_ev": "Where the boost starts, in stops above mid-grey.",
        "film_render.halation.boost_range": "How gradually the boost starts.",
        "film_render.halation.scatter_core_um": "How far light spreads close by, inside the emulsion.",
        "film_render.halation.scatter_tail_um": "How far the faint spread reaches.",
        "film_render.halation.scatter_tail_weight": "How much light goes into the faint spread.",
        "film_render.dir_couplers.inhibition_samelayer": "Each layer holding back its own density.",
        "film_render.dir_couplers.inhibition_interlayer": "Each layer holding back the others: stronger colour separation.",
        "film_render.dir_couplers.langmuir_donor_k_rgb": "Where the effect levels off in dense areas. Higher is more even.",
        "film_render.dir_couplers.langmuir_receiver_k_rgb": "Where the effect levels off in dense areas. Higher is more even.",

        // Enlarger
        "enlarger.normalize_print_exposure": "Keeps mid-grey at the same print density from film to film.",
        "enlarger.illuminant": "The enlarger’s lamp. Balance Print sets the filtration for it.",

        // Film Glare, Scanner
        "film_render.glare.percent": "Stray light on the film: lifts the deepest blacks.",
        "film_render.glare.roughness": "How unevenly it falls.",
        "film_render.glare.blur": "Softens that unevenness, in pixels.",
        "scanner.viewing_illuminant": "The light the scan is viewed under.",

        // Film Curves
        "film_render.density_curves_morph.gamma_factor": "Development contrast. Higher is like pushing, lower like pulling.",
        "film_render.density_curves_morph.gamma_factor_fast": "Contrast of the fast layer (the shadows).",
        "film_render.density_curves_morph.gamma_factor_slow": "Contrast of the slow layers (mid-tones and highlights).",
        "film_render.density_curves_morph.gamma_factor_red": "Contrast of the film’s red-sensitive (cyan) layer alone.",
        "film_render.density_curves_morph.gamma_factor_green": "Contrast of the film’s green-sensitive (magenta) layer alone.",
        "film_render.density_curves_morph.gamma_factor_blue": "Contrast of the film’s blue-sensitive (yellow) layer alone.",
        "film_render.density_curves_morph.developer_exhaustion": "The developer tiring in the highlights: they roll off more gently. 0 is off.",

        // Grain
        "film_render.grain.rms_granularity": "How coarse the grain is (RMS granularity).",
        "film_render.grain.uniformity": "How evenly the grain spreads across the tones.",
        "film_render.grain.particle_scale_sublayers": "Crystal size of each sub-layer. Larger is coarser.",
        "film_render.grain.blur_dye_clouds_um": "Spread of the dye clouds. Visible only at high magnification.",
        "film_render.grain.blur": "Softens the grain, in pixels.",
        "film_render.grain.mult_usm_amount": "Sharpens the grain back. 0 is off.",
        "film_render.grain.mult_usm_sigma": "The radius of that sharpening, in pixels.",
        "film_render.grain.micro_structure.0": "Blur of the grain’s finest structure. Extreme magnification only.",
        "film_render.grain.micro_structure.1": "Size of the grain’s clumps. Extreme magnification only.",

        // Halation
        "film_render.halation.halation_amount": "The red glow around bright highlights. 1 is the film’s own.",
        "film_render.halation.halation_spatial_scale": "How far the glow spreads. 1 is the film’s own.",
        "film_render.halation.gain_ev": "How much brighter the highlights are for the halation, in stops.",
        "film_render.halation.threshold_ev": "Where halation starts, in stops above mid-grey.",
        "film_render.halation.softness_ev": "How gradually halation starts.",
        "film_render.halation.scatter_amount": "Light scattering in the emulsion: softens the frame. 1 is the film’s own.",
        "film_render.halation.scatter_spatial_scale": "How far the scatter spreads. 1 is the film’s own.",
        "film_render.halation.halation_n_bounces": "Light bounces inside the film. Usually 2 or 3.",
        "film_render.halation.halation_bounce_decay": "How much glow each bounce keeps.",

        // DIR Couplers
        "film_render.dir_couplers.amount": "Saturation and edge sharpness between the colour layers. 1 is the film’s own, 0 off.",
        "film_render.dir_couplers.diffusion_size_um": "How far the inhibitor spreads, in µm. Wider adds clarity.",
        "film_render.dir_couplers.diffusion_tail_um": "Length of the inhibitor’s faint tail, in µm.",
        "film_render.dir_couplers.diffusion_tail_weight": "Share of the inhibitor in the tail. 0 removes it.",

        // Film Base
        "film_render.base.scale": "Density of the film base (the orange mask). Then use Balance Print.",
        "film_render.base.tilt": "Tilts the base’s density between blues and reds.",
        "film_render.base.cyan": "Adds or removes cyan in the film base. 1 is neutral.",
        "film_render.base.magenta": "Adds or removes magenta in the film base. 1 is neutral.",
        "film_render.base.yellow": "Adds or removes yellow in the film base. 1 is neutral.",

        // Enlarger
        "enlarger.print_exposure": PrintTone.printExposureHelp,
        "lab_scan.contrast": "Soft to hard, a step at a time.",
        "lab_scan.midtone_contrast": "Contrast around mid-grey; blacks and whites stay.",
        "lab_scan.highlights": "The shoulder: soft keeps more in the brightest parts.",
        "lab_scan.shadows": "The toe: soft keeps more in the darkest parts.",
        "lab_scan.hypertone": "Takes back some of the frame's large-scale contrast.",
        "enlarger.m_filter_shift": "Magenta filtration, in CC units. More makes the print greener.",
        "enlarger.y_filter_shift": "Yellow filtration, in CC units. More makes the print bluer.",
        "enlarger.print_exposure_compensation": "Prints every negative to the same mid-grey, whatever its exposure.",
        "enlarger.preflash_exposure": "Flashes the paper before the print: lifts the deepest shadows. 0 is off.",
        "enlarger.preflash_m_filter_shift": "Magenta filtration of the preflash.",
        "enlarger.preflash_y_filter_shift": "Yellow filtration of the preflash.",

        // Print Curves
        "print_render.density_curves_morph.gamma_factor": "The paper’s contrast, like a paper grade. 1 is the paper’s own.",
        "print_render.density_curves_morph.gamma_factor_fast": "Contrast of the paper’s fast layer (the highlights).",
        "print_render.density_curves_morph.gamma_factor_slow": "Contrast of the paper’s slow layers (mid-tones and shadows).",
        "print_render.density_curves_morph.gamma_factor_red": "Contrast of the paper’s red-sensitive (cyan) layer alone.",
        "print_render.density_curves_morph.gamma_factor_green": "Contrast of the paper’s green-sensitive (magenta) layer alone.",
        "print_render.density_curves_morph.gamma_factor_blue": "Contrast of the paper’s blue-sensitive (yellow) layer alone.",
        "print_render.density_curves_morph.developer_exhaustion": "The developer tiring in the shadows: they roll off more gently. 0 is off.",

        // Print Base
        "print_render.base.scale": "The density of the paper’s base, its whitest white. 1 is the paper’s own.",
        "print_render.base.cyan": "Scales the cyan in the paper’s base. 1 is the paper’s own.",
        "print_render.base.magenta": "Scales the magenta in the paper’s base. 1 is the paper’s own.",
        "print_render.base.yellow": "Scales the yellow in the paper’s base. 1 is the paper’s own.",

        // Glare
        "print_render.glare.percent": "Room light on the print’s surface: lifts the deepest blacks.",
        "print_render.glare.roughness": "How unevenly the reflection falls.",
        "print_render.glare.blur": "Softens that unevenness, in pixels.",

        // Scanner
        "scanner.lens_blur": "Softness of the scanner’s lens, in pixels. 0 is off.",
        "scanner.unsharp_mask.0": "The radius of the scanner’s sharpening, in pixels.",
        "scanner.unsharp_mask.1": "The strength of the scanner’s sharpening. 0 is off.",
        "scanner.white_correction": "Sets the scan’s lightest tone to White level.",
        "scanner.white_level": "The lightest tone with White correction on. 1 is full white.",
        "scanner.black_correction": "Sets the scan’s darkest tone to Black level.",
        "scanner.black_level": "The darkest tone with Black correction on. 0 is true black.",

        // Color Management
        "io.output_gamut_compress.algorithm": "Brings colours the output space can’t hold inside it. Off clips them.",
        "io.input_gamut_compress.algorithm": "Brings colours beyond what the eye sees inside, before the film.",
        "settings.use_cat16": "White adaptation with CAT16. Off uses CAT02.",
        "settings.rgb_to_raw_method": "How colours become the light the film is exposed to.",
        "settings.apply_hanatos2025_adaptation_window": "Keeps the conversion’s white adaptation to the film’s range.",
        "io.output_gamut_compress.knee": "Where the compression starts, how far colours may go, and how gently.",
        "io.output_gamut_compress.lightness_compression": "The same for the brightest colours’ lightness.",
        "io.input_gamut_compress.boundary": "The edge colours are brought inside.",
        "io.input_gamut_compress.hull_detail": "How closely the hull follows the edge.",
        "io.input_gamut_compress.center": "The white colours are pulled toward.",
        "io.input_gamut_compress.knee": "Where the compression starts, how far colours may go, and how gently."
    ]

    private static let groups: [String: String] = [
        "Lens Diffusion": "A diffusion filter on the lens.",
        "Film Curves": "The film’s contrast, per layer.",
        "Grain": "The film’s silver grain.",
        "Halation": "A red glow around bright highlights.",
        "DIR Couplers": "Saturation and edge sharpness.",
        "Film Base": "The film base: the orange mask of colour negatives.",
        "Enlarger": "Prints the negative: exposure, filtration and preflash.",
        "Print Diffusion": "A diffusion filter under the enlarger’s lens.",
        "Print Curves": "The paper’s contrast, per layer.",
        "Print Base": "The paper’s whitest white.",
        "Glare": "Room light reflecting off the print’s surface.",
        "Film Glare": "Stray light on the film scanned directly.",
        "Scanner": "Scans the print: sharpness, black and white points, viewing light.",
        "Colour Management": "How colours enter and leave the spectral simulation.",
        "Input Colour": "How the file’s values are read: its colour space and curve.",
        "Output": "The colour space the preview develops in."
    ]
}
