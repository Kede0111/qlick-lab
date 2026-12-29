// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The small window over a room that holds all that's applied to several photographs at once: those chosen on a strip of
/// film, developed as they'd be left; then the recipes as their cartridges, what's saved or automatic for the photographs a
/// film develops, and what a lab's scans take. What's chosen is in red, ringed or filled.
struct ApplyWindow: View {
    let model: EditorModel
    let targets: ApplyTargets
    @State var edits = BatchEdits()
    /// The change being previewed: made once, for every frame on the strip.
    @State private var made: Made?

    struct Made { let serial: Int; let edits: BatchEdits; let change: (EditState) -> EditState? }
    private struct Asked: Equatable { let edits: BatchEdits; let groups: Set<DevelopGroup> }

    /// What opens it in a photograph's menu: on it alone, or on the photographs selected.
    static func command(_ count: Int) -> String { count > 1 ? "Apply to the \(count) Frames…" : "Apply…" }

    var body: some View {
        let mixed = !targets.film.isEmpty && !targets.scans.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            ApplyStrip(model: model, items: targets.all, made: made)
            Text(targets.all.count == 1 ? "Apply to 1 Frame" : "Apply to \(targets.all.count) Frames")
                .font(Theme.title(17)).foregroundStyle(Theme.paper)
                .padding(.horizontal, Theme.Size.gutter).padding(.top, 18).padding(.bottom, 10)
            pasting
            if !targets.film.isEmpty { photographs(count: mixed ? targets.film.count : nil) }
            if !targets.scans.isEmpty { scans(count: mixed ? targets.scans.count : nil) }
            HStack {
                Spacer()
                Button("Cancel") { model.lab.applying = nil }.buttonStyle(QPillButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Apply") { model.lab.applying = nil; model.labApply(edits, to: targets.all) }
                    .buttonStyle(QPrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(edits.isEmpty)
            }
            .padding(.horizontal, Theme.Size.gutter).padding(.vertical, 16)
            .overlay(alignment: .top) { InkRule() }
            .padding(.top, 14)
        }
        .frame(width: ApplyStrip.width)
        .background(Theme.panel)
        .environment(\.colorScheme, .dark)
        .task(id: Asked(edits: edits, groups: model.recipeApplyGroups)) {
            guard !edits.isEmpty else { made = nil; return }
            guard let change = try? await model.batchChange(edits), !Task.isCancelled else { return }
            made = Made(serial: (made?.serial ?? 0) + 1, edits: edits, change: change)
        }
    }

    // MARK: Edits made on another photograph

    @ViewBuilder private var pasting: some View {
        let choices = [(BatchEdits.Pasted.copied, "Copied", "The edits copied"), (.previous, "From Previous", "The edits of the photograph developed before")]
            .filter { model.edits(pasted: $0.0) != nil }
        if !choices.isEmpty { PillRow(title: "Paste Edits", options: choices, selection: $edits.pasted).padding(.bottom, 8) }
    }

    // MARK: The photographs a film develops

    @ViewBuilder private func photographs(count: Int?) -> some View {
        heading("Photographs", count) { LabGlyphView(glyph: .canister, size: 19, color: Theme.accent) }
        if !model.listedPresets.isEmpty {
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 6) {
                    ForEach(model.listedPresets) { preset in
                        RecipeCartridge(model: model, preset: preset, chosen: edits.recipe == preset) {
                            edits.recipe = edits.recipe == preset ? nil : preset
                        }
                    }
                }
                .padding(.horizontal, Theme.Size.gutter - 8)
            }
            .scrollIndicators(.automatic)
            if let recipe = edits.recipe {
                HStack(spacing: 12) {
                    RowLabel(title: "From Develop", bright: true)
                    RecipePartChips(model: model, carried: model.labPresetText(recipe).flatMap(RecipeDevelop.read)?.groups ?? [])
                }
                .padding(.horizontal, Theme.Size.gutter).padding(.top, 8).padding(.bottom, 2)
            }
        }
        columns {
            PillRow(title: "Exposure", options: [(LabExposure.auto, "Auto", LabExposure.autoHelp), (.asShot, "As Shot", LabExposure.asShotHelp)], selection: $edits.exposure)
            if RecipeParts.hasRaw(targets.film) {
                PillRow(title: "White Balance", options: [(true, "Auto", RecipeParts.autoWhiteBalanceHelp)], selection: on($edits.whiteBalance))
            }
        } right: {
            saved("Grain", model.batchPresets(.grain), $edits.grain)
            saved("Halation", model.batchPresets(.halation), $edits.halation)
        }
    }

    // MARK: A lab's scans

    @ViewBuilder private func scans(count: Int?) -> some View {
        heading("Lab Scans", count) { ScannerArt(height: 34) }
        let presets = model.batchScanPresets(for: targets.scans)
        columns {
            PillRow(title: "Black Point", options: [(true, "Auto", "Each scan’s own, read on the film’s edge")], selection: on($edits.blackPoint))
            PillRow(title: "White Point", options: [(true, "Auto", "Each scan’s own, read on its brightest tone")], selection: on($edits.whitePoint))
        } right: {
            choice("Preset", presets.map(\.name), chosen: presets.firstIndex { $0.presets == edits.scanPresets }) { index in
                edits.scanPresets = index.map { presets[$0].presets } ?? [:]
            }
        }
    }

    // MARK: Parts

    private func heading(_ title: String, _ count: Int?, @ViewBuilder art: () -> some View) -> some View {
        HStack(spacing: 9) {
            art()
            CapsLabel(title, color: Theme.paper)
            Spacer()
            if let count { Text("\(count)").font(Theme.value(12)).foregroundStyle(Theme.dim) }
        }
        .padding(.horizontal, Theme.Size.gutter).frame(height: 46)
        .overlay(alignment: .top) { InkRule() }
    }

    private func columns(@ViewBuilder left: () -> some View, @ViewBuilder right: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0, content: left).frame(maxWidth: .infinity)
            VStack(spacing: 0, content: right).frame(maxWidth: .infinity)
        }
        .padding(.top, 2).padding(.bottom, 8)
    }

    private func saved(_ title: String, _ presets: [SectionPreset], _ selection: Binding<SectionPreset?>) -> some View {
        choice(title, presets.map(\.name), chosen: presets.firstIndex { $0 == selection.wrappedValue }) { index in
            selection.wrappedValue = index.map { presets[$0] }
        }
    }

    private func choice(_ title: String, _ names: [String], chosen: Int?, choose: @escaping (Int?) -> Void) -> some View {
        ChoiceRow(title: title, items: [.option("Unchanged", tag: ""), .divider] + names.indices.map { .option(names[$0], tag: "\($0)") },
                  selection: chosen.map(String.init) ?? "", changed: chosen != nil) { choose(Int($0)) }
    }

    /// A switch as a pill chosen or not.
    private func on(_ flag: Binding<Bool>) -> Binding<Bool?> {
        Binding(get: { flag.wrappedValue ? true : nil }, set: { flag.wrappedValue = $0 == true })
    }
}

/// A label, and what can be applied under it as pills: red when chosen; clicked again, left as it was.
private struct PillRow<Value: Equatable>: View {
    let title: String
    let options: [(Value, String, String)]
    @Binding var selection: Value?

    var body: some View {
        HStack(spacing: 6) {
            RowLabel(title: title, bright: selection != nil)
            Spacer(minLength: 8)
            ForEach(options.indices, id: \.self) { index in
                let (value, name, help) = options[index], chosen = selection == value
                Button { selection = chosen ? nil : value } label: {
                    Text(name).font(.system(size: 11, weight: chosen ? .semibold : .medium)).foregroundStyle(chosen ? Theme.onAccent : Theme.label)
                        .padding(.horizontal, 11).frame(height: 22)
                        .background(Capsule().fill(chosen ? Theme.accent : Color.white.opacity(0.07)))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).help(help)
                .accessibilityLabel("\(title), \(name)")
                .accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(.horizontal, Theme.Size.gutter).frame(height: Theme.Size.row)
    }
}

/// A recipe as its film's cartridge, ringed with the grease pencil when it's the one to apply.
private struct RecipeCartridge: View {
    let model: EditorModel
    let preset: PresetFile
    let chosen: Bool
    let choose: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 5) {
                ZStack {
                    if let film = RecipeFacts.stocks(model, preset).film {
                        StockArt(stock: film.stock, family: film.family, height: 60)
                    } else {
                        LabGlyphView(glyph: .flask, size: 34, color: Theme.dim)
                    }
                }
                .frame(width: 78, height: 78)
                .overlay {
                    if chosen {
                        Canvas { context, size in
                            for stroke in GreasePencil.ring(in: CGRect(origin: .zero, size: size).insetBy(dx: 6, dy: 3), seed: preset.name, weight: 2.6) {
                                context.fill(Path(stroke.path()), with: .color(Theme.accent.opacity(stroke.opacity)))
                            }
                        }
                    }
                }
                Text(preset.name).font(.system(size: 11, weight: chosen ? .semibold : .regular))
                    .foregroundStyle(chosen || hovered ? Theme.paper : Theme.label)
                    .multilineTextAlignment(.center).lineLimit(2, reservesSpace: true).frame(width: 88)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(RecipeFacts.line(model, preset))
        .accessibilityLabel(preset.name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The photographs chosen, on the film strip's film (`StripFilm`).
private struct ApplyStrip: View {
    let model: EditorModel
    let items: [URL]
    let made: ApplyWindow.Made?
    static let width: CGFloat = 660

    var body: some View {
        let film = StripFilm.of(model.lab.sheet.filmDesign)
        let layout = StripLayout(widths: items.map { film.frameWidth(ratio: model.aspects.ratios[$0] ?? PhotoAspects.fallback) }, gap: film.gap, lead: film.lead)
        // Few frames: the film goes on, bare, to the window's edge.
        let width = max(layout.width, Self.width)
        ScrollView(.horizontal) {
            LazyHStack(spacing: 0) {
                Color.clear.frame(width: film.lead - film.gap / 2)
                ForEach(items.indices, id: \.self) { index in
                    ApplyFrame(model: model, item: items[index], index: index, width: layout.widths[index], film: film, made: made)
                }
            }
            .frame(width: width, alignment: .leading)
            .background(alignment: .leading) {
                LazyHStack(spacing: 0) {
                    ForEach(0..<Int((width / film.pitch).rounded(.up)), id: \.self) { _ in StripFilmLength(design: film.design) }
                }
                .frame(width: width, alignment: .leading).clipped()
            }
        }
        .scrollIndicators(.never)
        .frame(height: StripFilm.height)
        .background(Color(cgColor: film.palette.film))
        .padding(.vertical, 14)
        .background(Color(cgColor: film.palette.sheet))
    }
}

/// One of them: its picture as it is, then as it would be left, between the perforations.
private struct ApplyFrame: View {
    let model: EditorModel
    let item: URL
    let index: Int
    let width: CGFloat
    let film: StripFilm
    let made: ApplyWindow.Made?
    @State private var thumbnail: CGImage?
    @State private var preview: CGImage?

    var body: some View {
        let name = (model.library.name(of: item) as NSString).deletingPathExtension
        ZStack {
            Theme.blank
            if let image = made == nil ? thumbnail : preview ?? thumbnail {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
            }
        }
        .frame(width: width, height: film.pictureHeight).clipped()
        .animation(Theme.quick, value: made == nil)
        .padding(.top, film.pictureTop)
        .frame(width: width + film.gap, height: StripFilm.height, alignment: .top)
        .background {
            StripEdgePrint(design: film.design, index: index, number: String(format: "%02d", index + 1),
                           name: model.lab.sheet.fileNames == .off ? "" : name, stock: "", ink: .negative, width: width)
        }
        .help(name)
        .task(id: item) {
            let file = PhotoFile(url: item), edited = model.editedThumbnail(for: item)
            thumbnail = await PhotoThumbnails.shared.image(for: file, look: edited?.look, edited: edited?.store)
        }
        .task(id: made?.serial) {
            guard let made else { preview = nil; return }
            // A choice passed over isn't developed.
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let image = await model.lab.compareModel.developer.preview(made.edits, made.change, of: item, longSide: 480)
            if !Task.isCancelled, let image { preview = image }
        }
    }

}
