import Foundation

/// The parts of a photograph's edits that Copy Edits… offers, and how a
/// parameter path falls into them.
enum EditGroup: String, CaseIterable, Codable, Sendable {
    case filmAndPaper, prep, lab, border, output, cropAndRotation, file, spotting, dodgeBurn

    var title: String {
        switch self {
        case .filmAndPaper: "Film and paper"
        case .prep: "Prep (white balance, exposure, Match camera brightness)"
        case .lab: "Lab"
        case .border: "Border"
        case .output: "Image size and output"
        case .cropAndRotation: "Crop and rotation"
        case .file: "Lens correction and input interpretation"
        case .spotting: "Spotting"
        case .dodgeBurn: "Dodge & burn"
        }
    }

    /// What a plain Copy Edits copies: crop and rotation, and how the file
    /// was read, belong to each photograph.
    static let standard: Set<EditGroup> = [.filmAndPaper, .prep, .lab, .border, .output]

    private static let io: [String: EditGroup] = [
        "scan_film": .filmAndPaper, "no_film": .filmAndPaper,
        "raw_white_balance": .prep, "as_shot_exposure": .prep,
        "output_gamut_compress": .lab, "input_gamut_compress": .lab,
        "photo_long_side_px": .output, "upscale_factor": .output, "output_color_space": .output, "output_cctf_encoding": .output,
        "rotate_cw": .cropAndRotation, "crop": .cropAndRotation, "crop_center": .cropAndRotation, "crop_size": .cropAndRotation,
    ]

    /// The group of a parameter: `io` keys one by one (any not listed is
    /// the file's own), `prep` is Prep, and every other section is Lab.
    /// How the exposure is set (the meter, the exposure as shot)
    /// goes with Prep's exposure.
    static func of(section: String, key: String) -> EditGroup {
        switch section {
        case "io": io[key] ?? .file
        case "prep", "post": .prep
        // A lab's scan has its tones and colours here instead (`merge` never gives them to a photograph that isn't one).
        case "reprint": .prep
        // Each photograph's own: copied only when asked for.
        case "spotting": .spotting
        case "dodge_burn": .dodgeBurn
        case "camera" where exposureKeys.contains(key): .prep
        // Develop's tone on the print goes with Prep's tone.
        case "print_render" where key == "tone": .prep
        default: .lab
        }
    }
    private static let exposureKeys: Set<String> = ["auto_exposure", "auto_exposure_method", "auto_exposure_headroom"]

    /// `target` with `groups` taken from `source`. Rating and flag aren't
    /// edits and stay.
    static func merge(_ groups: Set<EditGroup>, from source: EditState, into target: EditState) -> EditState {
        var merged = target, groups = groups
        // Between a lab's scan and a photograph a film develops, only what both have: a scan's warmth means nothing
        // to a film, nor a film to a scan.
        if source.isScan != target.isScan { groups.subtract([.filmAndPaper, .prep, .lab]) }
        if groups.contains(.filmAndPaper) { merged.film = source.film; merged.paper = source.paper }
        if groups.contains(.border) { merged.border = source.border }
        if groups.contains(.cropAndRotation) {
            merged.crop = source.crop
            // Where the film's edges are on one scan says nothing of another's.
            merged.crop.film = nil
        }
        // Match camera brightness on or off goes with Prep; the match itself
        // is solved again for the photograph it lands on.
        if groups.contains(.prep) { merged.brightnessMatch = source.brightnessMatch.map { _ in BrightnessMatch() } }
        guard case .object(let sections) = source.params else { return merged }
        for (section, values) in sections {
            if case .object(let keys) = values, ["io", "prep", "post", "camera", "print_render"].contains(section) {
                for (key, value) in keys where groups.contains(of(section: section, key: key)) {
                    merged.params["\(section).\(key)"] = value
                }
            } else if groups.contains(of(section: section, key: "")) {
                merged.params[section] = values
            }
        }
        // What the photograph is, it stays.
        return merged.keepingScan(of: target)
    }
}
