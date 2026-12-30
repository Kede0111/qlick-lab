import SwiftUI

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

struct AdjustmentInspector: View {
    let model: EditorModel
    @AppStorage("expandedAdjustments") private var expanded = "Enlarger"
    @AppStorage("inspectorTab") private var tab = InspectorTab.develop
    /// View › Panels › All Controls: every control, as the Lab's Advanced
    /// controls switch did. Off, each module shows the few most photographs
    /// need, plus any setting that is off its default.
    @AppStorage(Self.allControlsKey) private var allControls = false
    /// The modules and sections whose "N more" were opened.
    @AppStorage(Self.moreKey) private var moreShown = ""
    /// The column is too short for the scope over the settings, which come first.
    @State private var short = false
    nonisolated static let shortHeight: CGFloat = 470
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
            // A lab's scan has one short panel, nothing of a film's.
            if !model.isScan { InspectorTabs(model: model, tab: $tab)
                // Output's settings are in Print now.
                .onAppear { if tab == .output { tab = .develop } else if tab == .effects { tab = .emulsion } }
            }
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 0) {
                        if model.isScan {
                            ScanPanel(model: model)
                        } else {
                            StockPicker(model: model).padding(.top, 10)
                            switch tab {
                            case .develop: prep
                            case .emulsion: lab
                            case .effects: lab
                            case .output: prep
                            }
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
        FrontierSection(model: model, paths: PrintKeys.paths(model), colored: PrintKeys.colored(model))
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
