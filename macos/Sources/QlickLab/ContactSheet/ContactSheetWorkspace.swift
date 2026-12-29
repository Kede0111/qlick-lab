// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// The contact sheet's room: the sheet, a bar of tools over it and, floating at its foot, the counts that filter it.
struct ContactSheetWorkspace: View {
    let model: EditorModel
    private var lab: LabState { model.lab }

    var body: some View {
        let library = model.library
        ZStack(alignment: .bottom) {
            VStack(spacing: 0) {
                SheetToolbar(model: model)
                if model.source == nil && library.directory == nil {
                    SheetEmpty(model: model)
                } else {
                    ContactSheetHost(model: model)
                        .overlay { if lab.annotatesSheet { AnnotateHost(model: model, single: false) } }
                        .overlay {
                            if library.loading || library.filtering { ProgressView().controlSize(.small) }
                            else if library.failed { SheetMessage(text: library.unreadable) }
                            else if library.files.isEmpty { if lab.openShelf == nil { SheetMessage(text: "No readable photographs in this folder.") } }
                            else if lab.frames.isEmpty { SheetMessage(text: "No frame matches this filter.") }
                        }
                }
            }
            if lab.annotatesSheet, !lab.frames.isEmpty {
                AnnotatePalette(desk: lab.annotateDesk).padding(.bottom, 14)
            } else if library.directory != nil, lab.filterBarVisible {
                VStack(spacing: 8) {
                    LibraryFindBar(model: model)
                    LibraryFilterBar(model: model)
                }
                .padding(.bottom, 14)
            }
            if lab.wordsVisible, lab.loupe == nil, library.directory != nil {
                KeywordsPanel(model: model)
                    .fixedSize(horizontal: true, vertical: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, 54).padding(.trailing, 14).padding(.bottom, lab.filterBarVisible ? 66 : 14)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
            }
            if let loupe = lab.loupe {
                SheetLoupe(model: model, item: loupe)
                    .transition(.opacity)
            }
        }
        .animation(Theme.quick, value: lab.loupe)
        .animation(Theme.quick, value: lab.wordsVisible)
        .background(lab.sheet.lightTable ? Color(white: 0.9) : Color(white: 0.058))
        .environment(\.colorScheme, .dark)
    }
}

// MARK: Tools

/// The contact sheet's bar. The four views share it, Grid included (`GridSheet`), so the view switcher and the
/// tools never move.
struct SheetToolbar: View {
    let model: EditorModel
    private var lab: LabState { model.lab }

    /// How far a narrow window closes the bar up: the words into menus, then the rarer tools into one.
    private enum Fit { case full, close, tight }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tools(.full)
            tools(.close)
            tools(.tight)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(Color(white: 0.04))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
    }

    private func tools(_ fit: Fit) -> some View {
        @Bindable var lab = model.lab
        return HStack(spacing: fit == .full ? 10 : 6) {
            // In the Lab, back to Develop in one click (or G).
            if lab.part == .lab { LabSheetToggle(lab: lab) }
            // The pointer selects, the pencil marks at a click, the loupe looks closer; the last draws on the film.
            QChoice(options: [(SheetOptions.Tool?.some(.pointer), "Pointer", "Select (\(ShortcutStore.display(lab.keys.key(.pencil))) for the pencil)"),
                                 (.pencil, "Pencil", "Click marks, ⌥-click the other mark, drag to mark a run"),
                                 (.loupe, "Loupe", "Magnifier (\(ShortcutStore.display(lab.keys.key(.loupeTool))))"),
                                 (nil, "Annotate", "Draw on the photographs (⌥⌘9)")],
                       selection: Binding { lab.annotating ? nil : lab.sheet.tool } set: { lab.annotating = $0 == nil; if let tool = $0 { lab.sheet.tool = tool } }, menu: fit != .full)
            if lab.sheet.tool == .pencil, !lab.annotating {
                HStack(spacing: 2) {
                    markButton(.ring, flag: .pick, help: "The pencil rings: picks")
                    markButton(.cross, flag: .reject, help: "The pencil crosses out: rejects")
                }
                .padding(2)
                .background(Capsule().fill(Color.white.opacity(0.07)))
            }
            Spacer(minLength: 8)
            BackgroundActivity(model: model)
            SheetStylePicker(lab: lab, menu: fit != .full)
            // Always in its place, so the view switcher never moves; only the strips have a film.
            let strips = lab.sheet.hasStrips
            if fit != .tight {
            FilmMenu(lab: lab).disabled(!strips).opacity(strips ? 1 : 0.35)
            QIconButton(symbol: "rectangle.split.3x1", help: "Vertical strips", active: strips && lab.sheet.runsDown) { lab.sheet.runsDown.toggle() }
                .disabled(!strips).opacity(strips ? 1 : 0.35) }
            HStack(spacing: 6) {
                Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(Theme.dim)
                Slider(value: $lab.sheet.frameWidth, in: SheetOptions.widths)
                    .controlSize(.mini).tint(Color(white: 0.75)).frame(width: fit == .full ? 110 : 64)
                    .help("Frame size (pinch on the trackpad)")
                Image(systemName: "photo").font(.system(size: 13)).foregroundStyle(Theme.dim)
            }
            Divider().frame(height: 16).overlay(Color.white.opacity(0.12))
            if fit == .tight {
                Menu {
                    Picker("Film", selection: $lab.sheet.filmDesign) { FilmMenu.choices }.pickerStyle(.menu).disabled(!strips)
                    Toggle("Vertical Strips", isOn: $lab.sheet.runsDown).disabled(!strips)
                    Toggle("Light Table", isOn: $lab.sheet.lightTable)
                    Toggle(strips && lab.sheet.runsDown ? "Wide Frames on Their Side" : "Upright Frames on Their Side", isOn: $lab.sheet.sidewaysVerticals)
                } label: {
                    Image(systemName: "ellipsis.circle").font(.system(size: 13, weight: .medium)).foregroundStyle(Color(white: 0.72)).frame(width: 28, height: 26)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("More")
            } else {
            QIconButton(symbol: lab.sheet.lightTable ? "lightbulb.fill" : "lightbulb", help: "Light table", active: lab.sheet.lightTable) { lab.sheet.lightTable.toggle() }
            QIconButton(symbol: "rectangle.portrait.rotate", help: strips && lab.sheet.runsDown ? "Wide frames on their side" : "Upright frames on their side", active: lab.sheet.sidewaysVerticals) { lab.sheet.sidewaysVerticals.toggle() }
            }
            QIconButton(symbol: "slider.horizontal.3", help: "Apply to the selection (⇧⌘Y)", active: lab.applying != nil) { model.chooseApplying(to: model.editTargets) }
                .disabled(!model.canChangeEdits || model.editTargets.isEmpty).opacity(model.editTargets.isEmpty ? 0.35 : 1)
            FileNamesMenu(lab: lab)
            QIconButton(symbol: "info.circle", help: "Information (⌘I)", active: lab.sheet.showInfo) { lab.sheet.showInfo.toggle() }
            QIconButton(symbol: "line.3.horizontal.decrease.circle", help: "Filters and sorting (\\)", active: lab.filterBarVisible) { lab.filterBarVisible.toggle() }
            Divider().frame(height: 16).overlay(Color.white.opacity(0.12))
            Button { lab.printing = true } label: {
                if fit == .full { Label("Print…", systemImage: "printer").labelStyle(.titleAndIcon) }
                else { Image(systemName: "printer") }
            }
            .accessibilityLabel("Print")
            .buttonStyle(QPillButtonStyle())
            .disabled(model.library.files.isEmpty)
            .help("Print the contact sheet (⌘P)")
        }
        .padding(.horizontal, fit == .full ? 16 : 10)
    }
}

extension SheetToolbar {
    fileprivate func markButton(_ mark: SheetOptions.Mark, flag: PhotoSidecar.Flag, help: String) -> some View {
        let on = model.lab.sheet.pencilMark == mark
        return Button { model.lab.sheet.pencilMark = mark } label: {
            MarkGlyph(flag: flag).frame(width: 16, height: 12).opacity(on ? 1 : 0.45)
                .frame(width: 30, height: 22)
                .background(Capsule().fill(on ? Color.white.opacity(0.14) : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain).help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The sheet's four views: strips of film, tight strips, large frames with their facts, and the editor's grid.
struct SheetStylePicker: View {
    let lab: LabState
    var menu = false
    var body: some View {
        @Bindable var lab = lab
        QChoice(options: [(SheetOptions.Style.classic, "Classic", "Strips of film, with perforations, numbers and names"),
                             (SheetOptions.Style.compact, "Compact", "Tight strips, no names"),
                             (SheetOptions.Style.detail, "Detail", "Large frames with date and exposure"),
                             (SheetOptions.Style.grid, "Grid", "Every photograph side by side at its own proportions")],
                   selection: $lab.sheet.style, menu: menu)
    }
}

// MARK: Filters

/// The pencil's two marks, small: for filters, menus and legends.
struct MarkGlyph: View {
    let flag: PhotoSidecar.Flag
    var body: some View {
        Canvas { context, size in
            let rect = CGRect(origin: .zero, size: size).insetBy(dx: 1, dy: 1)
            let strokes = flag == .pick ? GreasePencil.ring(in: rect, seed: "glyph", weight: 1.7) : GreasePencil.cross(in: rect.insetBy(dx: -2, dy: -1), seed: "glyph", weight: 1.9)
            for stroke in strokes { context.fill(Path(stroke.path()), with: .color(Theme.accent.opacity(stroke.opacity))) }
        }
        .accessibilityHidden(true)
    }
}

struct SheetMessage: View {
    let text: String
    var body: some View { Text(text).font(.system(size: 13)).foregroundStyle(Theme.dim) }
}

struct SheetEmpty: View {
    let model: EditorModel
    var body: some View {
        VStack(spacing: 16) {
            // The 135 cartridge and its leader, in a grey hairline (provisional, until the lab's own drawing).
            LabGlyphView(glyph: .canister, size: 112, color: Theme.faint)
            Text("Select a box to view its photographs").font(Theme.title(19)).foregroundStyle(Theme.paper)
            Text("Or an Archive's folder, or drop a folder of photographs on the window.")
                .font(.system(size: 13)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            Button("Import a Folder…") { model.lab.importPanel() }.buttonStyle(QPillButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: Information

/// What the file says of the current frame, on glass at the sheet's corner.
struct FrameInfoPanel: View {
    let model: EditorModel
    let item: URL
    /// Its own glass card; false inside the information card, where the words are edited above it.
    var card = true

    var body: some View {
        let facts = model.lab.facts.get(item)
        let summary = model.library.summary(for: item)
        VStack(alignment: .leading, spacing: 7) {
            Text(model.library.name(of: item)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.paper).lineLimit(1)
            if let facts {
                if let date = facts.dateLine { row("Date", date) }
                if let camera = facts.camera { row("Camera", camera) }
                if let lens = facts.lens { row("Lens", lens) }
                if !facts.exposureLine.isEmpty { row("Exposure", facts.exposureLine) }
                if let pixels = facts.pixels { row("Pixels", "\(Int(pixels.width)) × \(Int(pixels.height))") }
            }
            row("Film", summary.scan != .off ? scanLine(summary.scan) : summary.edited ? filmName : "\(model.films.first { $0.id == model.newPhotoFilm }?.name ?? model.newPhotoFilm) (default)")
            if summary.rating > 0 { row("Rating", String(repeating: "★", count: summary.rating)) }
            if card {
                if ColorLabel.inInterface, let label = summary.label { row("Label", LabelNames.name(label)) }
                if !summary.words.title.isEmpty { row("Title", summary.words.title) }
                if !summary.words.keywords.isEmpty { row("Keywords", summary.words.keywords.joined(separator: ", ")) }
            }
            if let problem = summary.problem { Text(problem).font(.system(size: 11)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true) }
        }
        .padding(card ? 14 : 0)
        .frame(width: card ? 270 : nil, alignment: .leading)
        .background { if card { Color.clear.glass(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)) } }
    }

    /// A lab's scan, on the film of its folder's card if it names one.
    private func scanLine(_ kind: ScanKind) -> String {
        let loaded = model.lab.record(for: item).filmLoaded
        return loaded.isEmpty ? kind.name : "\(loaded) · \(kind.name)"
    }

    /// The film an edited frame was developed on, from its sidecar.
    private var filmName: String {
        let state = model.labEdits(for: item).state
        return model.films.first { $0.id == state.film }?.name ?? state.film
    }

    private func row(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            CapsLabel(label, size: 9.5).frame(width: 74, alignment: .leading)
            Text(value).font(Theme.value(11.5)).foregroundStyle(Color(white: 0.86)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// The film under the frames: Realistic or Normal.
struct FilmMenu: View {
    let lab: LabState

    @ViewBuilder static var choices: some View {
        ForEach(SheetOptions.FilmDesign.allCases, id: \.self) { Text($0.title).tag($0) }
    }

    var body: some View {
        @Bindable var lab = lab
        Menu {
            Picker("", selection: $lab.sheet.filmDesign) { Self.choices }.pickerStyle(.inline).labelsHidden()
        } label: {
            Image(systemName: "film")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(Color(white: 0.72))
                .frame(width: 28, height: 26)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("Film: \(lab.sheet.filmDesign.title)")
    }
}

/// File Names: Off, On the Edge (printed on the film, like a frame's number) or Under the Frame (on the sheet). One
/// setting for every view that shows the photographs: the contact sheet's four, Develop's film strip, Compare, and
/// Import's grid and comparison. Where a view has no film edge (the Grid, Import) the edge's name is the fainter one.
struct FileNamesMenu: View {
    let lab: LabState
    var body: some View {
        Menu {
            ForEach(SheetOptions.FileNames.allCases, id: \.self) { choice in
                Button { lab.sheet.fileNames = choice } label: {
                    if lab.sheet.fileNames == choice { Label(choice.title, systemImage: "checkmark") } else { Text(choice.title) }
                }
            }
        } label: {
            Image(systemName: "textformat.size.smaller")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(lab.sheet.fileNames != .off ? Theme.accent : Color(white: 0.72))
                .frame(width: 28, height: 26)
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        .help("File Names: \(lab.sheet.fileNames.title)")
    }
}
