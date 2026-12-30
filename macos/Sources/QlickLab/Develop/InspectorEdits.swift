import SwiftUI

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
    static func developCount(_ model: EditorModel) -> Int {
        if model.isScan { return ScanControls.all(model.scanKind).filter { model.isModified($0.path) }.count }
        var count = brightnessCount(model)
        count += (prepToneControls + prepColorControls + prepDetailControls + printToneControls)
            .filter { isModified($0, model) }.count
        count += (PrintKeys.paths(model) + ColorMixer.paths + CurvePlace.film).filter(model.isModified).count
        if model.isRaw {
            count += whiteBalancePaths.filter(model.isModified).count
            if model.lensCorrectionSupported, model.isModified(EditorModel.lensCorrectionPath) { count += 1 }
        } else {
            count += inputPaths.filter(model.isModified).count
        }
        return count
    }
    static func emulsionCount(_ model: EditorModel) -> Int {
        if model.isScan { return 0 }
        return InspectorSection.allCases.map { count($0, model) }.reduce(0, +) + EffectsTab.count(model)
    }
    static func outputTabCount(_ model: EditorModel) -> Int {
        (model.isModified(ImageSize.targetPath) ? 1 : 0) + (model.border.enabled ? 1 : 0) + outputCount(model)
    }
    static func count(_ tab: InspectorTab, _ model: EditorModel) -> Int {
        switch tab {
        case .develop: developCount(model)
        case .emulsion: emulsionCount(model)
        case .effects: EffectsTab.count(model)
        case .output: outputTabCount(model)
        }
    }
}
