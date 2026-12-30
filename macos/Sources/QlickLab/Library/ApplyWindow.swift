// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The window over a room that holds all that's applied to several photographs at once, everything in sight: those chosen on
/// a strip of film, developed as they'd be left; the recipes, the papers and the films on their shelves; then the settings,
/// each one's choices side by side. What's chosen is ringed on a shelf, white in a setting, and has a red dot by its name.
struct ApplyWindow: View {
    let model: EditorModel
    let targets: ApplyTargets
    @State var edits = BatchEdits()
    /// The change being previewed: made once, for every frame on the strip.
    @State private var made: Made?

    struct Made { let serial: Int; let edits: BatchEdits; let change: (EditState, Bool) -> EditState? }
    private struct Asked: Equatable { let edits: BatchEdits; let groups: Set<DevelopGroup> }

    /// What opens it in a photograph's menu: on it alone, or on the photographs selected.
    static func command(_ count: Int) -> String { count > 1 ? "Apply to the \(count) Frames…" : "Apply…" }

    var body: some View {
        let mixed = !targets.film.isEmpty && !targets.scans.isEmpty
        VStack(alignment: .leading, spacing: 0) {
            ApplyStrip(model: model, items: targets.all, made: made)
            if !targets.film.isEmpty {
                shelves
                columns { light; crop } right: { film; paste }.overlay(alignment: .top) { InkRule() }
                if mixed { columns { tones } right: { scanPreset }.overlay(alignment: .top) { InkRule() } }
            } else {
                columns { tones; crop } right: { scanPreset; paste }
            }
            HStack(spacing: 8) {
                Text(mixed ? "\(Self.count(targets.film.count, "Photograph")), \(Self.count(targets.scans.count, "Lab Scan"))" : Self.count(targets.all.count, "Frame"))
                    .font(Theme.ui(12)).foregroundStyle(Theme.label)
                Spacer()
                Button("Cancel") { model.lab.applying = nil }.buttonStyle(QPillButtonStyle()).keyboardShortcut(.cancelAction)
                Button("Apply") { model.lab.applying = nil; model.labApply(edits, to: targets.all) }
                    .buttonStyle(QPrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(edits.isEmpty)
            }
            .padding(.horizontal, Theme.Size.gutter).padding(.vertical, 13)
            .overlay(alignment: .top) { InkRule() }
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

    private static func count(_ count: Int, _ name: String) -> String { "\(count) \(name)\(count == 1 ? "" : "s")" }

    private func columns(@ViewBuilder left: () -> some View, @ViewBuilder right: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0, content: left).frame(maxWidth: .infinity)
            VStack(spacing: 0, content: right).frame(maxWidth: .infinity)
        }
        .padding(.vertical, 9)
    }

    // MARK: The shelves: what the photographs are developed with

    @ViewBuilder private var shelves: some View {
        let prints = Set(model.papers.filter(\.isMotionPicturePrint).map(\.id))
        HStack(alignment: .top, spacing: 0) {
            if !model.listedPresets.isEmpty {
                ApplyShelf(title: "Recipe", chosen: edits.recipe != nil, start: edits.recipe?.name) {
                    ForEach(model.listedPresets) { preset in
                        let film = RecipeFacts.stocks(model, preset).film
                        item(preset.name, film?.stock, film?.family, preset, $edits.recipe, help: RecipeFacts.line(model, preset)).id(preset.name)
                    }
                } beside: {
                    // What it brings of Develop, when it holds any.
                    if let recipe = edits.recipe, let carried = model.labPresetText(recipe).flatMap(RecipeDevelop.read)?.groups, !carried.isEmpty {
                        ScrollView(.horizontal) { RecipePartChips(model: model, carried: carried, carriedOnly: true).fixedSize() }.scrollIndicators(.never)
                    }
                }
                Rectangle().fill(Theme.line).frame(width: 1).padding(.vertical, 14)
            }
            ApplyShelf(title: "Paper", chosen: edits.paper != nil, start: edits.paper) {
                stocks(model.paperGroups, $edits.paper, prints)
            } beside: {}
        }
        .fixedSize(horizontal: false, vertical: true)
        ApplyShelf(title: "Film", chosen: edits.stock != nil, start: edits.stock) {
            stocks(model.filmGroups, $edits.stock, prints)
        } beside: {}
        .overlay(alignment: .top) { InkRule() }
    }

    /// The stocks, a little apart from one kind to the next.
    private func stocks(_ groups: [StockGroup], _ selection: Binding<String?>, _ prints: Set<String>) -> some View {
        ForEach(groups) { group in
            ForEach(group.stocks) { stock in
                item(stock.name.replacingOccurrences(of: "Professional ", with: ""), stock, StockFacts.family(stock, cinemaPrints: prints), stock.id, selection, help: "\(stock.name), \(group.title)").id(stock.id)
                    .padding(.leading, stock.id == group.stocks.first?.id && group.id != groups.first?.id ? 18 : 0)
            }
        }
    }

    private func item<Value: Equatable>(_ name: String, _ stock: Stock?, _ family: StockFacts.Family?, _ value: Value, _ selection: Binding<Value?>, help: String) -> some View {
        let chosen = selection.wrappedValue == value
        return ApplyStock(name: name, stock: stock, family: family, chosen: chosen, help: help) { selection.wrappedValue = chosen ? nil : value }
    }

    // MARK: The settings

    @ViewBuilder private var light: some View {
        if RecipeParts.hasRaw(targets.film) {
            ApplyChoices(title: "White Balance", options: BatchBalance.allCases.map { ($0, $0.title, "") }, selection: $edits.balance)
        }
        ApplyChoices(title: "Exposure", options: [LabExposure.asShot, .auto, .matched].map { ($0, $0.title, $0.help) }, selection: $edits.exposure)
    }

    @ViewBuilder private var film: some View {
        ApplyChoices(title: "Grain", options: model.batchPresets(.grain).map { ($0, $0.name, "") }, selection: $edits.grain)
        ApplyChoices(title: "Halation", options: model.batchPresets(.halation).map { ($0, $0.name, "") }, selection: $edits.halation)
    }

    @ViewBuilder private var paste: some View {
        let pasted = [(BatchEdits.Pasted.copied, "Copied", "The edits copied"), (.previous, "From Previous", "The edits of the photograph developed before")]
            .filter { model.edits(pasted: $0.0) != nil }
        if !pasted.isEmpty { ApplyChoices(title: "Paste Edits", options: pasted, selection: $edits.pasted) }
    }

    /// The level for any photograph, the film's edges for a lab's scans.
    private var crop: some View {
        ApplyTrack(title: "Crop", chosen: edits.straighten || edits.filmEdges, count: targets.scans.isEmpty ? 1 : 2) {
            ApplySegment(title: "Auto Straighten", chosen: edits.straighten, help: "Each one levelled by its own lines") { edits.straighten.toggle() }
            if !targets.scans.isEmpty {
                ApplySegment(title: "Film Edges", chosen: edits.filmEdges, help: "Each scan’s borders cut off, at its own edges") { edits.filmEdges.toggle() }
            }
        }
    }

    // MARK: A lab's scans

    private var tones: some View {
        ApplyTrack(title: "Tones", chosen: edits.points, count: 2) {
            ApplySegment(title: "Auto Black", chosen: edits.blackPoint, help: "Each scan’s own, read on the film’s edge") { edits.blackPoint.toggle() }
            ApplySegment(title: "Auto White", chosen: edits.whitePoint, help: "Each scan’s own, read on its brightest tone") { edits.whitePoint.toggle() }
        }
    }

    private var scanPreset: some View {
        let presets = model.batchScanPresets(for: targets.scans)
        return ApplyChoices(title: "Scan Preset", options: presets.indices.map { ($0, presets[$0].name, "") },
                            selection: Binding(get: { presets.firstIndex { $0.presets == edits.scanPresets } }, set: { edits.scanPresets = $0.map { presets[$0].presets } ?? [:] }))
    }
}

/// A setting's name, with the red dot once something is chosen in it.
private struct ApplyLabel: View {
    let title: String
    let chosen: Bool

    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(Theme.ui(12.5)).foregroundStyle(chosen ? Theme.paper : Theme.label).fixedSize()
            if chosen { Circle().fill(Theme.accent).frame(width: 4, height: 4).accessibilityHidden(true) }
        }
        .frame(width: 98, height: 26, alignment: .leading)
    }
}

/// A setting and its choices side by side on one track, all as wide: the lab's segmented choice (`QSegmented`), where nothing
/// may be chosen. With too many for the track, they slide.
private struct ApplyTrack<Segments: View>: View {
    let title: String
    let chosen: Bool
    let count: Int
    @ViewBuilder let segments: Segments

    var body: some View {
        HStack(spacing: 0) {
            ApplyLabel(title: title, chosen: chosen)
            Group {
                if count > 5 {
                    ScrollView(.horizontal) { HStack(spacing: 2) { segments.fixedSize().padding(.horizontal, 5) }.padding(2) }.scrollIndicators(.never)
                } else {
                    HStack(spacing: 2) { segments }.padding(2)
                }
            }
            // A single choice doesn't stretch across.
            .frame(maxWidth: count == 1 ? 130 : .infinity).frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(0.07))).clipShape(Capsule())
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, Theme.Size.gutter).padding(.vertical, 4)
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

private struct ApplySegment: View {
    let title: String
    let chosen: Bool
    var help = ""
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.caps(11.5, weight: chosen ? .semibold : .regular)).lineLimit(1).minimumScaleFactor(0.9)
                .foregroundStyle(chosen ? Theme.film : hovered ? Theme.paper : Color(white: 0.75))
                .padding(.horizontal, 3).frame(minWidth: 44, maxWidth: .infinity).frame(height: 22)
                .background(Capsule().fill(chosen ? Theme.paper : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .animation(Theme.quick, value: chosen)
        .help(help)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// One choice among several; clicked again, the photographs keep theirs.
private struct ApplyChoices<Value: Equatable>: View {
    let title: String
    let options: [(Value, String, String)]
    @Binding var selection: Value?

    var body: some View {
        ApplyTrack(title: title, chosen: selection != nil, count: options.count) {
            ForEach(options.indices, id: \.self) { index in
                let (value, name, help) = options[index], chosen = selection == value
                ApplySegment(title: name, chosen: chosen, help: help) { selection = chosen ? nil : value }
            }
        }
    }
}

/// A shelf: its name, and what stands on it, sliding sideways.
private struct ApplyShelf<Items: View, Beside: View>: View {
    let title: String
    let chosen: Bool
    /// What it opens on.
    var start: String?
    @ViewBuilder let items: Items
    @ViewBuilder let beside: Beside

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 7) {
                CapsLabel(title, color: chosen ? Theme.paper : Theme.label)
                if chosen { Circle().fill(Theme.accent).frame(width: 4, height: 4).accessibilityHidden(true) }
                Spacer(minLength: 8)
                beside
            }
            .frame(height: 24).padding(.horizontal, Theme.Size.gutter)
            ScrollViewReader { scroll in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 2) { items }.padding(.horizontal, Theme.Size.gutter - 14)
                }
                .scrollIndicators(.never)
                // What goes on past the edge fades there.
                .mask {
                    HStack(spacing: 0) {
                        LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 10)
                        Color.black
                        LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 36)
                    }
                }
                .onAppear { if let start { scroll.scrollTo(start, anchor: .center) } }
            }
        }
        .padding(.top, 8).padding(.bottom, 6)
        .frame(maxWidth: .infinity)
    }
}

/// A film, a paper, or a recipe by its film, ringed with the grease pencil when it's the one to apply.
private struct ApplyStock: View {
    let name: String
    let stock: Stock?
    let family: StockFacts.Family?
    let chosen: Bool
    let help: String
    let choose: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: choose) {
            VStack(spacing: 1) {
                ZStack {
                    if let stock, stock.scanner { ScannerArt(height: 40) }
                    else if let stock, let family { StockArt(stock: stock, family: family, height: 44) }
                    else { LabGlyphView(glyph: .flask, size: 28, color: Theme.dim) }
                }
                .frame(width: 66, height: 58)
                .overlay {
                    if chosen {
                        Canvas { context, size in
                            for stroke in GreasePencil.ring(in: CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 2), seed: name, weight: 2.4) {
                                context.fill(Path(stroke.path()), with: .color(Theme.accent.opacity(stroke.opacity)))
                            }
                        }
                    }
                }
                Text(name).font(Theme.ui(10.5, weight: chosen ? .semibold : .regular))
                    .foregroundStyle(chosen || hovered ? Theme.paper : Theme.label)
                    .multilineTextAlignment(.center).lineLimit(2, reservesSpace: true).minimumScaleFactor(0.85)
            }
            .frame(width: 80).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(name)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

/// The photographs chosen, on the film strip's film (`StripFilm`).
private struct ApplyStrip: View {
    let model: EditorModel
    let items: [URL]
    let made: ApplyWindow.Made?
    static let width: CGFloat = 940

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
