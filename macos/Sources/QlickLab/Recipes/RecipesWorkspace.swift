// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The recipes: presets in spektrafilm's own format (so they open in spektrafilm too), shown as
/// developments of the open photograph, to apply to it or to every selected frame, to duplicate into a new version,
/// to compare, to import and export.
struct RecipesWorkspace: View {
    let model: EditorModel
    @State private var selected: URL?
    @State private var filter = ShelfFilter.all
    @State private var query = ""
    @AppStorage(RecipeSort.key) private var sort = RecipeSort.custom
    @State private var renaming: URL?
    /// The recipes chosen with ⌘-click, to export together.
    @State private var chosen: Set<URL> = []
    @State private var dropping = false
    /// The recipe being dragged to another place (Custom Order).
    @State private var dragged: URL?
    @State private var name = ""
    /// An iPhone's QLab recipes, while one is plugged in.
    private var phoneRecipes: PhoneRecipes { model.lab.importer.phones.recipes }

    private var lab: LabState { model.lab }

    private func bar(_ presets: [PresetFile], compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 10) {
            QChoice(options: [(ShelfFilter.all, "All", "The recipes the lab lists"),
                                 (.favourites, "Favourites", "Recipes marked with a star"),
                                 (.hidden, "Hidden \(model.presets.filter(lab.isHidden(recipe:)).count)", "Recipes kept off the lists, to show them again")],
                       selection: $filter, menu: compact)
            ShelfSearch(prompt: "Search recipes…", query: $query, width: compact ? 160 : 220)
            Menu {
                Picker("Sort", selection: $sort) { ForEach(RecipeSort.allCases, id: \.self) { Text($0.title).tag($0) } }
                    .pickerStyle(.inline).labelsHidden()
            } label: { Text("Sort  \(sort.title)").font(Theme.caps(11)) }
            .menuStyle(.borderlessButton).fixedSize().help("The order of the recipes")
            Spacer()
            if !compact, let item = model.sourceItem {
                Text("Previews developed on \(model.library.name(of: item))").font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            Button { model.importPresetsPanel() } label: { Label("Import…", systemImage: "square.and.arrow.down") }.buttonStyle(QPillButtonStyle())
                .help("Import recipes, or drop them here")
            let exporting = chosen.count > 1 ? presets.filter { chosen.contains($0.url) } : presets
            Button { model.exportRecipesPanel(exporting) } label: { Label(exporting.count > 1 ? "Export \(exporting.count)…" : "Export…", systemImage: "square.and.arrow.up") }
                .buttonStyle(QPillButtonStyle()).disabled(exporting.isEmpty)
                .help(chosen.count > 1 ? "The recipes chosen, as one bundle" : "The recipes shown, as one bundle (⌘-click to choose)")
                .help("Recipes from Qlick Lab or spektrafilm")
            Button { model.newPreset() } label: { Label(compact ? "Save" : "Save the Development", systemImage: "plus") }
                .buttonStyle(QPrimaryButtonStyle()).disabled(model.source == nil || !model.canChangePresets)
                .help("Save the open photograph’s development as a recipe")
        }
        .padding(.horizontal, compact ? 10 : 16)
    }

    var body: some View {
        let presets = ShelfRules.recipes(model.presets, filter: filter, query: query, sort: sort,
                                         favourite: lab.isFavourite(recipe:), hidden: lab.isHidden(recipe:)) { RecipeFacts.film(model, $0) }
        // The one chosen, else the one applied if it's shown, else the first shown.
        let current = selected.flatMap { url in model.presets.first { $0.url == url } } ?? model.appliedPreset.flatMap { url in presets.first { $0.url == url } } ?? presets.first
        VStack(spacing: 0) {
            // A narrow window closes the bar up, so that none of it is cut.
            ViewThatFits(in: .horizontal) {
                bar(presets, compact: false)
                bar(presets, compact: true)
            }
            .frame(maxWidth: .infinity).frame(height: 44)
            .background(Color(white: 0.04))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }

            if model.presets.isEmpty {
                VStack(spacing: 14) {
                    Image(systemName: "flask").font(.system(size: 36, weight: .light)).foregroundStyle(Theme.faint)
                    Text("No recipes yet").font(Theme.title(18)).foregroundStyle(Theme.paper)
                    Text("A recipe keeps a film, a paper and their settings, to use them on other photographs.\nDevelop a picture and save it as a recipe, or import spektrafilm's.")
                        .font(.system(size: 12.5)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HStack(spacing: 0) {
                    ScrollView(.vertical) {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 190, maximum: 260), spacing: 14, alignment: .top)], alignment: .leading, spacing: 18) {
                            ForEach(presets) { preset in
                                RecipeCard(model: model, preset: preset, selected: chosen.count > 1 ? chosen.contains(preset.url) : current?.url == preset.url, applied: model.appliedPreset == preset.url,
                                           renaming: renaming == preset.url, name: $name) {
                                    // ⌘-click adds to the recipes chosen, or takes it off.
                                    if NSEvent.modifierFlags.contains(.command) {
                                        if chosen.isEmpty, let current { chosen = [current.url] }
                                        if chosen.contains(preset.url) { chosen.remove(preset.url) } else { chosen.insert(preset.url) }
                                    } else { chosen = [] }
                                    selected = preset.url
                                } rename: {
                                    model.renamePreset(preset, to: name); renaming = nil
                                }
                                .contextMenu { menu(preset) }
                                // Custom Order, everything shown: drag a recipe to its place.
                                .onDrag {
                                    dragged = preset.url
                                    return NSItemProvider(object: preset.url.absoluteString as NSString)
                                } preview: { Text(preset.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.paper).padding(8) }
                                .onDrop(of: [.text], delegate: RecipeReorderDrop(model: model, target: preset.url, dragged: $dragged,
                                                                                 enabled: sort == .custom && filter == .all && query.isEmpty))
                            }
                        }
                        .padding(20)
                        if presets.isEmpty {
                            Text(filter == .hidden && query.isEmpty ? "No recipe is hidden." : "No recipe matches.")
                                .font(.system(size: 12.5)).foregroundStyle(Theme.dim).padding(.top, 60)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    if let current {
                        RecipeDetail(model: model, preset: current, edit: { model.editingRecipe = current }) { name = current.name; renaming = current.url }
                            .frame(width: 330)
                            .background(Color(white: 0.06))
                            .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.06)).frame(width: 1) }
                    }
                }
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if !model.lab.importer.phones.devices.isEmpty { PhoneRecipesPanel(model: model, recipes: phoneRecipes, dragged: $dragged) }
        }
        .background(Theme.bg)
        // Recipe files and bundles dropped anywhere in the room are imported.
        .overlay {
            if dropping { RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2).padding(8).allowsHitTesting(false) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            LabDrop.load(providers) { urls in
                // One of the iPhone's recipes, dragged from its section, is brought to the Mac by its rules.
                let phone = urls.filter(phoneRecipes.isPhoneCopy)
                for url in phone { phoneRecipes.dropOnMac(url, model: model) }
                let others = urls.filter { !phoneRecipes.isPhoneCopy($0) }
                if !others.isEmpty { model.importPresets(others) }
            }
        }
        .environment(\.colorScheme, .dark)
        .sheet(item: Binding(get: { model.editingRecipe }, set: { model.editingRecipe = $0 })) { preset in RecipeEditor(model: model, preset: preset) { model.editingRecipe = nil } }
        .task { await model.refreshPresets() }
    }

    @ViewBuilder private func menu(_ preset: PresetFile) -> some View {
        Button("Apply to the Open Photograph") { model.labApply(preset, to: model.sourceItem.map { [$0] } ?? []) }.disabled(model.source == nil)
        Button("Edit…") { model.editingRecipe = preset }.disabled(!model.canChangePresets)
        Button("Rename") { name = preset.name; renaming = preset.url }
        Button("Duplicate as a New Version") { model.labDuplicate(preset) }
        Button(lab.isFavourite(recipe: preset) ? "Remove from Favourites" : "Add to Favourites") { lab.toggleFavourite(recipe: preset) }
        Button(lab.isHidden(recipe: preset) ? "Show in the Lists" : "Hide from the Lists") { lab.setHidden(recipe: preset, !lab.isHidden(recipe: preset)) }
        if phoneRecipes.udid != nil, let row = phoneRecipes.rows.first(where: { $0.mac?.preset.url == preset.url }),
           [.onlyMac, .changedOnMac].contains(row.status) {
            Button("Send to the iPhone") { phoneRecipes.sendToPhone(row, model: model) }.disabled(phoneRecipes.busy != nil)
        }
        Divider()
        Button("Export…") { model.exportPresetPanel(preset) }
        if chosen.count > 1, chosen.contains(preset.url) {
            Button("Export the \(chosen.count) Chosen as a Bundle…") { model.exportRecipesPanel(model.presets.filter { chosen.contains($0.url) }) }
        }
        Button("Show Recipes Folder") { model.showPresetsFolder() }
        Divider()
        Button("Delete…") { model.deletePreset(preset) }
    }
}

private struct RecipeCard: View {
    let model: EditorModel
    let preset: PresetFile
    let selected: Bool
    let applied: Bool
    let renaming: Bool
    @Binding var name: String
    let select: () -> Void
    let rename: () -> Void
    @State private var image: CGImage?
    @State private var hovered = false
    @FocusState private var focused: Bool

    var body: some View {
        let lab = model.lab
        let favourite = lab.isFavourite(recipe: preset), hidden = lab.isHidden(recipe: preset)
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Color(white: 0.09)
                if let image { Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill) }
                else { Image(systemName: "flask").font(.system(size: 22, weight: .light)).foregroundStyle(Theme.faint) }
            }
            .aspectRatio(1.5, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(selected ? Theme.paper : Color.white.opacity(hovered ? 0.3 : 0.08), lineWidth: selected ? 1.5 : 1))
            .overlay(alignment: .topTrailing) {
                Button { lab.toggleFavourite(recipe: preset) } label: {
                    Image(systemName: favourite ? "star.fill" : "star").font(.system(size: 11.5)).foregroundStyle(favourite ? Theme.paper : Color.white.opacity(0.7))
                        .frame(width: 26, height: 26).contentShape(Rectangle()).shadow(color: .black.opacity(0.7), radius: 2)
                }
                .buttonStyle(.plain).opacity(favourite || hovered ? 1 : 0)
            }
            let stocks = RecipeFacts.stocks(model, preset)
            StockTitle(art: { if let film = stocks.film { StockArt(stock: film.stock, family: film.family, height: StockArt.onCard) } }) {
                if renaming {
                    TextField("Name", text: $name).textFieldStyle(.roundedBorder).font(.system(size: 12.5)).focused($focused)
                        .onSubmit(rename).onAppear { focused = true }
                } else {
                    HStack(spacing: 6) {
                        if applied { Circle().fill(Theme.accent).frame(width: 5, height: 5).help("Applied to the open photograph") }
                        Text(preset.name).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.paper).lineLimit(1)
                    }
                }
                Text((hidden ? "Hidden · " : "") + (stocks.film.map { StockFacts.title($0.stock) + " · " + (stocks.print.map { StockFacts.title($0.stock) } ?? "scanned") } ?? RecipeFacts.line(model, preset))).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
            }
        }
        .opacity(hidden ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .onHover { hovered = $0 }
        .task(id: "\(model.sourceItem?.absoluteString ?? "")|\(preset.modified.timeIntervalSince1970)") {
            image = nil
            guard let item = model.sourceItem, model.labPresetText(preset) != nil else { return }
            image = await model.lab.compareModel.developer.image(.init(item: item, recipe: preset.url, longSide: 480))
        }
    }
}

enum RecipeFacts {
    /// The recipe's film's name, for the search and the Film order.
    @MainActor static func film(_ model: EditorModel, _ preset: PresetFile) -> String {
        guard case .valid(let film, _, _) = model.presetStatus[preset] else { return "" }
        return model.films.first { $0.id == film }?.name ?? film
    }

    typealias Entry = (stock: Stock, family: StockFacts.Family)

    /// The recipe's film, and what it's printed on; a scan has no print.
    @MainActor static func stocks(_ model: EditorModel, _ preset: PresetFile) -> (film: Entry?, print: Entry?) {
        guard case .valid(let film, let paper, let scan) = model.presetStatus[preset] else { return (nil, nil) }
        let prints = Set(model.papers.filter(\.isMotionPicturePrint).map(\.id))
        func entry(_ stock: Stock) -> Entry { (stock, StockFacts.family(stock, cinemaPrints: prints)) }
        return (model.films.first { $0.id == film }.map(entry), scan ? nil : model.papers.first { $0.id == paper }.map(entry))
    }

    @MainActor static func line(_ model: EditorModel, _ preset: PresetFile) -> String {
        switch model.presetStatus[preset] {
        case .valid(let film, let paper, let scan):
            let filmName = model.films.first { $0.id == film }?.name ?? film
            return scan ? "\(filmName) · scanned" : "\(filmName) · \(model.papers.first { $0.id == paper }?.name ?? paper)"
        case .invalid(let reason): return reason
        default: return " "
        }
    }
}

private struct RecipeDetail: View {
    let model: EditorModel
    let preset: PresetFile
    let edit: () -> Void
    let rename: () -> Void
    @State private var image: CGImage?

    var body: some View {
        let lab = model.lab
        let targets = model.mode == .grid ? model.selection.ordered(model.shownPhotos.map(\.url)) : (model.sourceItem.map { [$0] } ?? [])
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                if let image {
                    Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fit).clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                let stocks = RecipeFacts.stocks(model, preset)
                if let film = stocks.film {
                    HStack(alignment: .bottom, spacing: 14) {
                        StockArt(stock: film.stock, family: film.family, height: 128, leader: 116, tape: preset.name)
                        if let print = stocks.print { StockArt(stock: print.stock, family: print.family, height: 88) }
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(preset.name).font(Theme.title(18)).foregroundStyle(Theme.paper).fixedSize(horizontal: false, vertical: true)
                    Text("Changed \(preset.modified.formatted(.dateTime.locale(.lab).day().month(.wide).year()))").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                }
                if case .valid(let film, let paper, let scan) = model.presetStatus[preset] {
                    VStack(alignment: .leading, spacing: 7) {
                        fact("Film", model.films.first { $0.id == film }?.name ?? film)
                        fact("Print", scan ? "Film scanned directly" : (model.papers.first { $0.id == paper }?.name ?? paper))
                        fact("Carries", "Film, paper, grain, halation, couplers, print, scan")
                        // The Develop settings saved with it, applied with the box ticked.
                        let develop = model.labPresetText(preset).flatMap(RecipeDevelop.read)
                        fact("Develop", develop.map { $0.summary.prefix(1).uppercased() + $0.summary.dropFirst() } ?? "Not saved")
                        fact("Kept", "Each photograph's crop, lens corrections and size")
                    }
                } else if case .invalid(let reason) = model.presetStatus[preset] {
                    Text(reason).font(.system(size: 12)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 8) {
                    // The parts of its Develop settings it applies, group by group (a recipe without its white balance…).
                    VStack(alignment: .leading, spacing: 6) {
                        CapsLabel("Also apply from Develop", size: 9.5)
                        RecipePartChips(model: model, carried: model.labPresetText(preset).flatMap(RecipeDevelop.read)?.groups ?? [])
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.bottom, 4)
                    Button(targets.count > 1 ? "Apply to the \(targets.count) Selected Frames" : "Apply to the Photograph") {
                        model.labApply(preset, to: targets)
                    }
                    .buttonStyle(QPrimaryButtonStyle()).disabled(targets.isEmpty || !model.canChangePresets)
                    .help("One undo puts every photograph back as it was")
                    Button("With Auto White Balance and Exposure") { model.labApply(preset, to: targets, adapting: true) }
                        .buttonStyle(QPillButtonStyle()).disabled(targets.isEmpty || !model.canChangePresets)
                        .help("The recipe’s look; each photograph keeps its own white balance and exposure")
                    Button("Compare with Other Recipes") {
                        var recipes = [preset.url]
                        for other in model.listedPresets where recipes.count < 3 && other.url != preset.url { recipes.append(other.url) }
                        lab.compare.recipes = recipes
                        lab.show(.compare); lab.compareModel.setKind(.recipes)
                    }
                    .buttonStyle(QPillButtonStyle()).disabled(model.source == nil || model.presets.count < 2)
                    HStack(spacing: 8) {
                        Button("Rename", action: rename).buttonStyle(QPillButtonStyle())
                        Button("Duplicate") { model.labDuplicate(preset) }.buttonStyle(QPillButtonStyle()).help("A copy of the recipe, to change without losing this one")
                        Button("Export…") { model.exportPresetPanel(preset) }.buttonStyle(QPillButtonStyle())
                            .help("In the spektrafilm format: it opens in spektrafilm too")
                    }
                    HStack(spacing: 8) {
                        Button("Edit…", action: edit).buttonStyle(QPillButtonStyle()).disabled(!model.canChangePresets)
                            .help("Edit the recipe")
                        Button(lab.isHidden(recipe: preset) ? "Show in the Lists" : "Hide from the Lists") { lab.setHidden(recipe: preset, !lab.isHidden(recipe: preset)) }
                            .buttonStyle(QPillButtonStyle())
                            .help("Hidden recipes stay here, under Hidden")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(18)
        }
        .task(id: "\(preset.url.path)|\(model.sourceItem?.absoluteString ?? "")") {
            image = nil
            guard let item = model.sourceItem, model.labPresetText(preset) != nil else { return }
            image = await model.lab.compareModel.developer.image(.init(item: item, recipe: preset.url, longSide: 900))
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            CapsLabel(label, size: 9.5).frame(width: 80, alignment: .leading)
            Text(value).font(Theme.value(12)).foregroundStyle(Color(white: 0.86)).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A recipe dragged onto another, in Custom Order with nothing filtered: it takes that one's place, and the order is
/// kept (`.order.json`), as everywhere the recipes are listed.
struct RecipeReorderDrop: DropDelegate {
    let model: EditorModel
    let target: URL
    @Binding var dragged: URL?
    let enabled: Bool

    func validateDrop(info: DropInfo) -> Bool { enabled && dragged != nil && dragged != target }
    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: validateDrop(info: info) ? .move : .forbidden) }

    func performDrop(info: DropInfo) -> Bool {
        defer { dragged = nil }
        guard enabled, let dragged, let move = Self.move(dragged, onto: target, in: model.presets.map(\.url)) else { return false }
        model.movePresets(from: [move.from], to: move.to)
        return true
    }

    /// Where `dragged` goes when dropped on `target`: before it going up, after it going down.
    static func move(_ dragged: URL, onto target: URL, in order: [URL]) -> (from: Int, to: Int)? {
        guard dragged != target, let from = order.firstIndex(of: dragged), let to = order.firstIndex(of: target) else { return nil }
        return (from, to > from ? to + 1 : to)
    }
}
