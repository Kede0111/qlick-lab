// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// The import room: on the left where photographs come from, in the middle the source's frames to look through and
/// mark, on the right where they go and how, and at the foot one sentence that says what Import will do.
/// While an import runs, the middle shows it instead.
struct ImportWorkspace: View {
    let model: EditorModel
    private var session: ImportSession { model.lab.importer }

    var body: some View {
        GeometryReader { proxy in room(narrow: proxy.size.width < Self.roomy) }
    }

    /// Narrower than this, the sources fold into a menu over the frames, which keep the room.
    static let roomy: CGFloat = 1080

    private func room(narrow: Bool) -> some View {
        let session = session
        return VStack(spacing: 0) {
            if let run = session.run {
                ImportProgressView(model: model, run: run)
            } else {
                HStack(spacing: 0) {
                    // Nothing chosen yet: the sources are the question, and the panel can wait.
                    if !narrow || session.source == nil { ImportSources(session: session, store: model.lab.store)
                        .frame(width: 208)
                        .background(Color(white: 0.045))
                        .overlay(alignment: .trailing) { Rectangle().fill(Color.white.opacity(0.06)).frame(width: 1) } }
                    VStack(spacing: 0) {
                        if session.source == nil {
                            ImportEmpty(session: session)
                        } else {
                            ImportToolbar(model: model, narrow: narrow)
                            ImportNotices(session: session)
                            ImportBrowser(model: model)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if !narrow || session.source != nil { ImportPanel(model: model)
                        .frame(width: 316)
                        .background(Color(white: 0.06))
                        .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.06)).frame(width: 1) } }
                }
                ImportFoot(session: session)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.058))
        .environment(\.colorScheme, .dark)
        .onAppear { session.refreshVolumes() }
    }
}

// MARK: Sources

private struct ImportSources: View {
    let session: ImportSession
    let store: CatalogStore
    @State private var dropping = false

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 2) {
                if let journal = session.unfinished {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("An import was interrupted").font(Theme.caps(12, weight: .semibold)).foregroundStyle(Theme.paper)
                        Text("\(journal.remaining) of \(journal.items.count) photographs from “\(journal.sourceName)” are still to copy. Nothing copied is lost.")
                            .font(.system(size: 11)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                        HStack(spacing: 6) {
                            Button("Resume") { session.resume() }.buttonStyle(QPrimaryButtonStyle())
                            Button("Forget") { session.discardUnfinished() }.buttonStyle(QPillButtonStyle())
                                .help("Forgets what was left to copy.")
                        }
                    }
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.white.opacity(0.06)))
                    .padding(.bottom, 10)
                }
                heading("Cards")
                let cards = session.volumes.filter { $0.kind == .card }
                if cards.isEmpty {
                    Text("No memory card. One appears here when it’s put in.").font(.system(size: 11)).foregroundStyle(Theme.dim)
                        .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.bottom, 6)
                }
                ForEach(cards) { card in row(card) { session.open(card) } }
                // QLab's folder on an iPhone plugged in.
                let phones = session.phones
                if !phones.devices.isEmpty {
                    heading("iPhone")
                    ForEach(phones.devices) { phone in
                        RoomButton(symbol: "iphone", title: phone.title, on: session.source?.uuid == phone.udid && session.source?.kind == .phone,
                                   trailing: phone.state == .ready ? nil : "…") { phones.open(phone, in: session) }
                            .help(phone.advice ?? "Imports QLab’s photographs with their development and recipes.")
                    }
                    if let activity = phones.activity {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(activity.text).font(.system(size: 11)).foregroundStyle(Theme.dim)
                            if let fraction = activity.fraction { ProgressView(value: fraction).controlSize(.small) }
                        }
                        .padding(.horizontal, 10).padding(.bottom, 6)
                    }
                    if let notice = phones.notice {
                        Text(notice).font(.system(size: 11)).foregroundStyle(Theme.paper)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10).padding(.bottom, 6)
                    }
                }
                heading("Disks")
                let disks = session.volumes.filter { $0.kind == .disk }
                ForEach(disks) { disk in row(disk, trailing: "…") { session.chooseFolder(startingAt: disk.root) } }
                RoomButton(symbol: "folder.badge.plus", title: "Choose a Folder…", on: false) { session.chooseFolder() }
                // Where the recent Archives' photographs live, to add what came in since.
                let places = recentPlaces
                if !places.isEmpty {
                    heading("Archives")
                    ForEach(places, id: \.folder) { place in
                        // The Archive's name beside a folder that doesn't bear it.
                        row(ImportVolumes.folder(place.folder), trailing: place.archive == place.folder.lastPathComponent ? nil : place.archive) {
                            session.open(ImportVolumes.folder(place.folder))
                        }
                    }
                }
            }
            .padding(.horizontal, 10).padding(.vertical, 12)
        }
        .scrollIndicators(.never)
        .overlay {
            if dropping { RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2).padding(5).allowsHitTesting(false) }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            LabDrop.load(providers) { urls in
                guard let folder = urls.first(where: { (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true }) else { return }
                session.open(ImportVolumes.folder(folder))
            }
        }
    }

    /// The Folders on top of the Archives most recently added to, newest first, those on a disk not connected left out.
    private var recentPlaces: [(folder: URL, archive: String)] {
        let archives = store.archives.sorted { ($0.folders.map(\.addedAt).max() ?? $0.createdAt) > ($1.folders.map(\.addedAt).max() ?? $1.createdAt) }
        var places: [(folder: URL, archive: String)] = []
        for archive in archives.prefix(6) {
            for root in store.roots(of: archive) where !places.contains(where: { $0.folder == root }) && FileManager.default.fileExists(atPath: root.path) {
                places.append((root, archive.name))
            }
        }
        return Array(places.prefix(8))
    }

    private func heading(_ text: String) -> some View {
        CapsLabel(text).padding(.leading, 10).padding(.top, 12).padding(.bottom, 5)
    }

    private func row(_ source: ImportSource, trailing: String? = nil, action: @escaping () -> Void) -> some View {
        RoomButton(symbol: source.symbol, title: source.name, on: session.source?.root == source.root, trailing: trailing, action: action)
            .help(source.kind == .disk ? "Choose a folder of “\(source.name)”" : source.root.path)
            .contextMenu {
                if source.volume != nil {
                    Button("Eject “\(source.name)”") { try? NSWorkspace.shared.unmountAndEjectDevice(at: source.volume!) }
                }
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([source.root]) }
            }
    }
}

private struct ImportEmpty: View {
    let session: ImportSession
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "sdcard").font(.system(size: 38, weight: .light)).foregroundStyle(Theme.faint)
            Text("Put in a card, or choose a folder").font(Theme.title(19)).foregroundStyle(Theme.paper)
            Text("Its photographs show here at once, as the camera rendered them. Look through them, mark them, choose a recipe and where they go. Nothing is copied, and nothing on the source is ever changed, until you press Import.")
                .font(.system(size: 12.5)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                .frame(maxWidth: 620).padding(.horizontal, 24)
            HStack(spacing: 8) {
                ForEach(session.cards) { card in
                    Button { session.open(card) } label: { Label(card.name, systemImage: "sdcard") }.buttonStyle(QPrimaryButtonStyle())
                }
                Button { session.chooseFolder() } label: { Label("Choose a Folder…", systemImage: "folder") }.buttonStyle(QPillButtonStyle())
            }
            .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: The bar over the frames

private struct ImportToolbar: View {
    let model: EditorModel
    /// The sources are folded into the bar's first button.
    let narrow: Bool
    @State private var choosing = false

    var body: some View {
        ViewThatFits(in: .horizontal) {
            tools(compact: false)
            tools(compact: true)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 44)
        .background(Color(white: 0.04))
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
        .popover(isPresented: $choosing, attachmentAnchor: .point(.bottomLeading), arrowEdge: .bottom) {
            ImportSources(session: model.lab.importer, store: model.lab.store).frame(width: 230, height: 360).environment(\.colorScheme, .dark)
        }
        .onChange(of: model.lab.importer.source) { choosing = false }
    }

    private func tools(compact: Bool) -> some View {
        @Bindable var session = model.lab.importer
        return HStack(spacing: compact ? 6 : 10) {
            if narrow, let source = session.source {
                Button { choosing.toggle() } label: {
                    Label(source.name, systemImage: source.symbol).lineLimit(1).truncationMode(.middle).frame(maxWidth: 110)
                }
                .buttonStyle(QPillButtonStyle()).help("Choose another source")
            }
            QChoice(options: [(ImportView.grid, "Grid", "Every frame of the source (G)"),
                                 (ImportView.loupe, "Loupe", "One frame large, under its recipe when it has one (Space)"),
                                 (ImportView.compare, "Compare", "The selected frames side by side (C)")], selection: $session.view, menu: compact)
                .fixedSize()
            Menu {
                ForEach(ImportFilter.allCases, id: \.self) { filter in
                    Button { session.filter = filter } label: {
                        if session.filter == filter { Label(filter.title, systemImage: "checkmark") } else { Text(filter.title) }
                    }
                    .help(filter.help)
                }
            } label: {
                Label("Show: \(session.filter.title)", systemImage: "line.3.horizontal.decrease").font(Theme.caps(12))
                    .barLabel(compact)
            }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            .help("Which frames are shown")
            // The kinds of file, when the source holds more than one: show one kind, or import it alone.
            if session.fileTypes.count > 1 {
                Menu {
                    Section("Show") {
                        typeButton("All Types", on: session.fileType == nil) { session.fileType = nil }
                        ForEach(session.fileTypes, id: \.type) { entry in
                            typeButton("\(entry.type.title) · \(entry.count)", on: session.fileType == entry.type) { session.fileType = entry.type }
                        }
                    }
                    Section("Import") {
                        ForEach(session.fileTypes, id: \.type) { entry in
                            Button("\(entry.type.title) Only") { session.importOnly(entry.type) }
                                .help("Check only the \(entry.type.title) files")
                        }
                        Button("Every Type") { session.importOnly(nil) }
                            .help("Check every frame again")
                    }
                } label: {
                    Label("Type: \(session.fileType?.title ?? "All")", systemImage: "doc.on.doc").font(Theme.caps(12))
                        .barLabel(compact)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("The kinds of file in the source")
            }
            // The foot counts what is taken; here, only what the grid itself doesn't say. Whole, or not at all.
            if !compact, let counts = counts(session) { Text(counts).font(Theme.value(11.5)).foregroundStyle(Theme.dim).lineLimit(1).fixedSize() }
            if !compact, !session.datesReady, !session.scanning {
                HStack(spacing: 5) {
                    ProgressView().controlSize(.mini)
                    Text("Reading dates \(session.factsRead) / \(session.frames.count)").lineLimit(1).font(Theme.value(11)).foregroundStyle(Theme.dim)
                }
            }
            Spacer(minLength: 8)
            let several = session.selected.count > 1
            QIconButton(symbol: "checkmark.circle", help: several ? "Check the selection: the frames selected are imported" : "Check all: every frame shown is imported") {
                session.setIncluded(true, session.checkAllTargets)
            }
            QIconButton(symbol: "circle", help: several ? "Uncheck the selection: the frames selected are left out" : "Uncheck all: no frame shown is imported, check those you want") {
                session.setIncluded(false, session.checkAllTargets)
            }
            if !session.bursts.isEmpty {
                QIconButton(symbol: "square.stack.3d.down.right", help: "Keep only the first frame of each burst") { session.keepFirstOfBursts() }
            }
            Divider().frame(height: 16).overlay(Color.white.opacity(0.12))
            if !compact { HStack(spacing: 6) {
                Image(systemName: "photo").font(.system(size: 9)).foregroundStyle(Theme.dim)
                Slider(value: $session.cellSize, in: 110...420).controlSize(.mini).tint(Color(white: 0.75)).frame(width: 96).help("Frame size")
                Image(systemName: "photo").font(.system(size: 13)).foregroundStyle(Theme.dim)
            } }
            FileNamesMenu(lab: model.lab)
            if session.source?.volume != nil {
                QIconButton(symbol: "eject", help: "Eject “\(session.source?.name ?? "")”") { session.eject() }
            }
        }
        .padding(.horizontal, compact ? 10 : 14)
    }

    private func typeButton(_ title: String, on: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { if on { Label(title, systemImage: "checkmark") } else { Text(title) } }
    }

    private func counts(_ session: ImportSession) -> String? {
        if session.scanning { return "Reading…" }
        var parts: [String] = []
        if session.shown.count != session.frames.count { parts.append("\(session.shown.count) shown") }
        if session.selected.count > 1 { parts.append("\(session.selected.count) selected") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

private extension View {
    /// A menu's name in the bar: its symbol alone when there's no room for the words.
    @ViewBuilder func barLabel(_ compact: Bool) -> some View {
        if compact { labelStyle(.iconOnly) } else { labelStyle(.titleAndIcon) }
    }
}

/// Under the bar, when there's something to know about the source before importing it: photographs found twice
/// in it, files that can't be read. Each count shows them (the filter) on a click.
private struct ImportNotices: View {
    let session: ImportSession

    var body: some View {
        let twins = session.twins.count, unreadable = session.unreadable.count
        if twins > 0 || unreadable > 0 {
            HStack(spacing: 14) {
                if twins > 0 {
                    notice("square.on.square", twins == 1 ? "1 photograph is in the source twice" : "\(twins) photographs are in the source twice",
                           detail: session.options.skipDuplicates ? "the second is left out" : "both are imported", filter: .twins)
                }
                if unreadable > 0 {
                    notice("exclamationmark.triangle", unreadable == 1 ? "1 file can’t be read" : "\(unreadable) files can’t be read",
                           detail: "uncheck to leave out", filter: .unreadable, warn: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14).frame(height: 28)
            .background(Color(white: 0.05))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
        }
    }

    private func notice(_ symbol: String, _ text: String, detail: String, filter: ImportFilter, warn: Bool = false) -> some View {
        Button { session.filter = session.filter == filter ? .all : filter } label: {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 10.5)).foregroundStyle(warn ? Theme.warn : Theme.label)
                Text(text).font(.system(size: 11.5)).foregroundStyle(session.filter == filter ? Theme.paper : Theme.label)
                Text("· \(detail)").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(session.filter == filter ? "Shows every frame again" : "Shows them alone")
    }
}

// MARK: The frames

/// The middle of the room: the grid, the loupe or the comparison, with the keys of the sort.
struct ImportBrowser: View {
    let model: EditorModel
    @FocusState private var focused: Bool
    @State private var columns = 4

    private var session: ImportSession { model.lab.importer }

    var body: some View {
        let session = session
        ZStack {
            switch session.view {
            case .grid: grid
            case .loupe: ImportLoupe(model: model)
            case .compare: ImportCompare(model: model)
            }
            if session.scanning { ProgressView().controlSize(.small) }
            else if session.frames.isEmpty { Text("No readable photographs in “\(session.source?.name ?? "")”.").font(.system(size: 12.5)).foregroundStyle(Theme.dim) }
            else if session.shown.isEmpty { Text("No frame matches this filter.").font(.system(size: 12.5)).foregroundStyle(Theme.dim) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear { focused = true }
        .onChange(of: session.source) { focused = true }
        .onKeyPress(phases: [.down, .repeat]) { press in ImportKeys.handle(press, model: model, columns: columns) ? .handled : .ignored }
        .simultaneousGesture(TapGesture().onEnded { focused = true })
    }

    private var grid: some View { ImportGrid(session: session, names: model.lab.sheet.fileNames, columns: $columns) }
}

/// The source's frames, laid out as they were taken.
private struct ImportGrid: View {
    let session: ImportSession
    let names: SheetOptions.FileNames
    @Binding var columns: Int

    var body: some View {
        let size = CGFloat(session.cellSize)
        GeometryReader { geometry in
            ScrollViewReader { proxy in
                ScrollView(.vertical) { cells(size) }
                    .onChange(of: session.current) { _, current in
                        if let current { withAnimation(Theme.quick) { proxy.scrollTo(current) } }
                    }
            }
            .onChange(of: geometry.size.width, initial: true) { _, width in columns = Self.count(width, size) }
            .onChange(of: size) { _, size in columns = Self.count(geometry.size.width, size) }
        }
    }

    private static func count(_ width: CGFloat, _ size: CGFloat) -> Int { max(Int((width - 18) / (size + 10)), 1) }

    private func cells(_ size: CGFloat) -> some View {
        let columns = [GridItem(.adaptive(minimum: size, maximum: size * 1.6), spacing: 10)]
        return LazyVGrid(columns: columns, spacing: 10) {
            ForEach(session.shown) { frame in cell(frame, size) }
        }
        .padding(14)
    }

    private func cell(_ frame: ImportFrame, _ size: CGFloat) -> some View {
        ImportCell(session: session, frame: frame, side: size, names: names)
            .id(frame.id)
            .onTapGesture {
                let flags = NSEvent.modifierFlags
                session.click(frame.id, command: flags.contains(.command), shift: flags.contains(.shift))
            }
            .simultaneousGesture(TapGesture(count: 2).onEnded { session.view = .loupe })
            .contextMenu {
                let ids = session.checkTargets(clicked: frame.id).filter(ScanKind.suits)
                if !ids.isEmpty { Menu("Treat As" + (ids.count > 1 ? " (\(ids.count) frames)" : "")) { TreatAsItems(session: session, ids: ids) } }
            }
    }
}

/// The room's keys: the lab's own for the marks, the arrows, and a few of the import's. From SwiftUI (the grid) and
/// from AppKit (the loupe's and the comparison's canvas, once clicked).
enum ImportKeys {
    enum Key { case left, right, up, down, space, escape, other }

    @MainActor static func handle(_ press: KeyPress, model: EditorModel, columns: Int) -> Bool {
        let key: Key = switch press.key {
        case .leftArrow: .left
        case .rightArrow: .right
        case .upArrow: .up
        case .downArrow: .down
        case .space, .return: .space
        case .escape: .escape
        default: .other
        }
        return handle(key, characters: press.characters, shift: press.modifiers.contains(.shift), command: press.modifiers.contains(.command),
                      model: model, columns: columns)
    }

    @MainActor static func handle(_ event: NSEvent, model: EditorModel) -> Bool {
        guard !event.modifierFlags.contains(.control) else { return false }
        let key: Key = switch event.keyCode {
        case 123: .left
        case 124: .right
        case 126: .up
        case 125: .down
        case 49, 36: .space
        case 53: .escape
        default: .other
        }
        return handle(key, characters: event.charactersIgnoringModifiers ?? "", shift: event.modifierFlags.contains(.shift),
                      command: event.modifierFlags.contains(.command), model: model, columns: 1)
    }

    @MainActor private static func handle(_ key: Key, characters: String, shift: Bool, command: Bool, model: EditorModel, columns: Int) -> Bool {
        let session = model.lab.importer, keys = model.lab.keys
        if command {
            if characters == "a" { session.selectAll(); return true }
            if characters == "d" { session.selectNone(); return true }
            return false
        }
        switch key {
        case .left: session.move(by: -1, extend: shift); return true
        case .right: session.move(by: 1, extend: shift); return true
        case .up: session.move(by: session.view == .grid ? -columns : -1, extend: shift); return true
        case .down: session.move(by: session.view == .grid ? columns : 1, extend: shift); return true
        case .space: session.view = session.view == .loupe ? .grid : .loupe; return true
        case .escape:
            if session.view != .grid { session.view = .grid; return true }
            if !session.selected.isEmpty { session.selectNone(); return true }
            return false
        case .other: break
        }
        let character = characters.lowercased()
        if character == keys.key(.pick) { session.toggle(flag: "pick"); return true }
        if character == keys.key(.reject) { session.toggle(flag: "reject"); return true }
        if character == keys.key(.unmark) { session.unmark(); return true }
        // The colour labels, by the keys the lab gives them everywhere (6–9 unless changed).
        for label in ColorLabel.allCases where ColorLabel.inInterface {
            if let action = label.action, character == keys.key(action) { session.toggle(label: label); return true }
        }
        switch character {
        case "0", "1", "2", "3", "4", "5": session.rate(Int(character) ?? 0); return true
        case "i": session.toggleIncluded(); return true
        case "g": session.view = .grid; return true
        case "c": session.view = session.view == .compare ? .grid : .compare; return true
        case "]": session.rotate(by: 1); return true
        case "[": session.rotate(by: -1); return true
        case "\\": session.splitBefore.toggle(); return true
        default: return false
        }
    }
}

/// One frame of the grid: the camera's own preview, with what the import will do with it. Qlick Lab: a frame QLab
/// developed shows that development (`ImportSession.developed`) once it's made here, the camera's preview meanwhile.
struct ImportCell: View {
    let session: ImportSession
    let frame: ImportFrame
    let side: CGFloat
    var names = SheetOptions.FileNames.under
    @State private var image: CGImage?

    var body: some View {
        let id = frame.id
        let marks = session.marks(for: id)
        let present = session.present[id]
        let included = session.included(id) && present == nil, known = session.known.contains(id)
        let selected = session.selected.contains(id), current = session.current == id
        let development = session.developments[id]
        VStack(spacing: 5) {
            ZStack {
                RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color(white: current ? 0.13 : 0.085))
                if let image = session.developed[id] ?? image {
                    TurnedPicture(image: image, rotation: marks.rotation)
                        .padding(7)
                        .opacity(included ? (marks.flag == "reject" ? 0.45 : 1) : 0.28)
                        .overlay {
                            if let flag = marks.flag.flatMap(PhotoSidecar.Flag.init(rawValue:)) { ImportMark(flag: flag, seed: frame.file.name).padding(7) }
                        }
                }
            }
            .frame(height: side * 0.72)
            .overlay(alignment: .topLeading) {
                // Part of a selection of several: the whole selection, and only it.
                Button { session.clickCheck(id) } label: {
                    // Checked but not taken: the check is there, empty.
                    Image(systemName: included ? "checkmark.circle.fill" : present != nil ? "checkmark.circle" : "circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(included ? Theme.accent : Color(white: 0.5), .white)
                        .symbolRenderingMode(included ? .palette : .monochrome)
                        .shadow(color: .black.opacity(0.6), radius: 1.5)
                        .padding(6).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(present != nil ? "Not copied again: the same file is already in the destination" : included ? "Imported. Click to leave it out (I)" : known ? "Already imported by this catalog. Click to import it again (I)" : "Left out. Click to import it (I)")
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 4) {
                    if frame.companion != nil { badge("R+J", help: "A RAW with its JPEG: one photograph") }
                    if session.bursts[id] != nil { badge("BURST", help: "Taken within two seconds of another") }
                    if let first = session.twins[id] { badge("TWICE", help: "The same photograph as \(first.lastPathComponent) in \(first.deletingLastPathComponent().lastPathComponent)") }
                    if session.unreadable.contains(id) { badge("UNREADABLE", help: "Can’t be read: the file may be damaged", warn: true) }
                    if let present { badge("ALREADY THERE", help: "The same file is in \(present.isEmpty ? "the destination" : present)") }
                    if known { badge("IMPORTED", help: "This catalog imported it before") }
                }
                .padding(6)
            }
            .overlay(alignment: .bottomLeading) {
                HStack(spacing: 5) {
                    if ColorLabel.inInterface, let label = marks.label.flatMap(ColorLabel.init(word:)) { LabelDot(label: label, size: 10) }
                    if marks.rating > 0 {
                        Text(String(repeating: "★", count: marks.rating)).font(.system(size: 10)).foregroundStyle(Theme.paper)
                            .shadow(color: .black, radius: 1.5)
                    }
                }
                .padding(.leading, 8).padding(.bottom, 6)
            }
            .overlay(alignment: .bottomTrailing) {
                if let recipe = marks.recipe {
                    Label(recipe, systemImage: "flask").font(.system(size: 9.5, weight: .medium)).labelStyle(.titleAndIcon).lineLimit(1)
                        .foregroundStyle(Theme.paper).padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill(Color.black.opacity(0.62))).padding(5)
                        .frame(maxWidth: side * 0.7, alignment: .trailing)
                        .help("Developed with the recipe “\(recipe)” once it’s imported")
                } else if let scan = marks.scan {
                    Text(scan.title).font(.system(size: 9.5, weight: .medium)).lineLimit(1)
                        .foregroundStyle(Theme.paper).padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill(Color.black.opacity(0.62))).padding(5)
                        .help("Finished by a lab: retouched only, never developed. Right-click to change it.")
                } else if let development {
                    Label(development.recipe ?? development.name ?? "QLab", systemImage: development.recipe == nil ? "iphone" : "flask")
                        .font(.system(size: 9.5, weight: .medium)).labelStyle(.titleAndIcon).lineLimit(1)
                        .foregroundStyle(Theme.paper).padding(.horizontal, 6).frame(height: 17)
                        .background(Capsule().fill(Color.black.opacity(0.62))).padding(5)
                        .frame(maxWidth: side * 0.7, alignment: .trailing)
                        .help(development.recipe.map { "Developed in QLab with “\($0)”" }
                              ?? "Developed in QLab: it’s imported with this development")
                }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(selected ? Color.white : current ? Color.white.opacity(0.45) : .clear, lineWidth: selected ? 2 : 1)
            }
            // File Names, as everywhere: faint on the edge, plain under the frame.
            switch names {
            case .off: EmptyView()
            case .edge:
                Text((frame.file.name as NSString).deletingPathExtension).font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(current || selected ? Theme.label : Color(white: 0.45)).lineLimit(1).truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 2)
            case .under:
                Text(frame.file.name).font(Theme.value(10.5)).foregroundStyle(current || selected ? Theme.paper : Theme.dim).lineLimit(1).truncationMode(.middle)
            }
        }
        .contentShape(Rectangle())
        .help(tooltip)
        .onAppear { session.wantDevelopment(id) }
        .onChange(of: development) { if development != nil { session.wantDevelopment(id) } }
        .task(id: id) {
            let file = PhotoFile(url: id)
            let large = side > 190
            let loaded = await PhotoThumbnails.shared.image(for: file, size: large ? .large : .medium)
            if !Task.isCancelled { image = loaded }
        }
    }

    private func badge(_ text: String, help: String, warn: Bool = false) -> some View {
        Text(text).font(.system(size: 8.5, weight: .bold)).tracking(0.5).foregroundStyle(warn ? Theme.warn : Color(white: 0.9))
            .padding(.horizontal, 5).frame(height: 15).background(Capsule().fill(Color.black.opacity(0.62))).help(help)
    }

    private var tooltip: String {
        var lines = [frame.file.name]
        if let time = frame.time { lines.append(time.text + (frame.dateFromFile ? " (the file’s date: the photograph says none)" : "")) } else { lines.append("No date") }
        if let camera = frame.camera { lines.append([camera, frame.lens].compactMap { $0 }.joined(separator: " · ")) }
        if let planned = session.plan.frames.first(where: { $0.id == frame.id }) {
            switch planned.status {
            case .new: lines.append("→ " + planned.files.map(\.destination.path).joined(separator: "\n→ "))
            case .duplicate: lines.append("Already imported: \(planned.earlier ?? "")")
            case .present: lines.append("Already at the destination")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// A picture turned by quarter turns, fitted to the room it's given whichever way it stands.
struct TurnedPicture: View {
    let image: CGImage
    /// Clockwise quarter turns.
    let rotation: Int
    var interpolation = Image.Interpolation.medium

    var body: some View {
        GeometryReader { geometry in
            let turned = rotation % 2 != 0
            let box = turned ? CGSize(width: geometry.size.height, height: geometry.size.width) : geometry.size
            Image(decorative: image, scale: 1).resizable().interpolation(interpolation).aspectRatio(contentMode: .fit)
                .frame(width: box.width, height: box.height)
                .rotationEffect(.degrees(Double(rotation) * 90))
                .position(x: geometry.size.width / 2, y: geometry.size.height / 2)
        }
    }
}

/// The grease pencil's ring or cross over a frame.
struct ImportMark: View {
    let flag: PhotoSidecar.Flag
    let seed: String
    var body: some View {
        Canvas { context, size in
            let frame = CGRect(origin: .zero, size: size).insetBy(dx: size.width * 0.07, dy: size.height * 0.09)
            let weight = GreasePencil.weight(forFrameWidth: frame.width) * 1.3
            let strokes = flag == .pick ? GreasePencil.ring(in: frame, seed: seed, weight: weight) : GreasePencil.cross(in: frame, seed: seed, weight: weight)
            for stroke in strokes { context.fill(Path(stroke.path()), with: .color(Theme.accent.opacity(stroke.opacity))) }
        }
        .allowsHitTesting(false)
    }
}

// MARK: The foot

/// One sentence for what Import will do, and the room's one red button.
private struct ImportFoot: View {
    let session: ImportSession

    var body: some View {
        let blocker = session.blocker
        HStack(spacing: 12) {
            if session.source != nil {
                VStack(alignment: .leading, spacing: 2) {
                    Text(sentence).font(Theme.value(12)).foregroundStyle(Theme.paper).lineLimit(1).truncationMode(.middle)
                    // What stops the import, then why some frames stay behind.
                    HStack(spacing: 8) {
                        if let blocker { Text(blocker).foregroundStyle(Theme.warn).layoutPriority(1) }
                        if let note = blocker == nil ? note : reasons { Text(note).foregroundStyle(Theme.dim) }
                    }
                    .font(.system(size: 11)).lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button { session.start() } label: {
                Label("Import", systemImage: "square.and.arrow.down").labelStyle(.titleAndIcon)
            }
            .buttonStyle(QPrimaryButtonStyle())
            .disabled(blocker != nil)
            .keyboardShortcut(.return, modifiers: .command)
            .help(blocker ?? "Starts the import (⌘↩)")
        }
        .padding(.horizontal, 16)
        .frame(height: 50)
        .background(Color(white: 0.04))
        .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
    }

    private var sentence: String {
        let plan = session.plan, options = session.options, tally = session.tally
        var parts = ["\(tally.taken) of \(tally.total) \(tally.total == 1 ? "photograph" : "photographs")"]
        if options.mode != .add, plan.bytes > 0 { parts.append(LabNumbers.size(plan.bytes)) }
        switch options.mode {
        case .add: parts.append("Added where they are")
        case .copy, .move:
            if let destination = options.destination {
                let first = plan.folders.first.map { " › " + $0.path.replacingOccurrences(of: "/", with: " › ") } ?? ""
                parts.append("\(options.mode.short) to \(destination.lastPathComponent)\(plan.folders.count == 1 ? first : "")")
            }
        }
        if plan.folders.count > 1 { parts.append("\(plan.folders.count) folders") }
        return parts.joined(separator: " · ")
    }

    private var reasons: String? {
        let reasons = session.tally.reasons
        return reasons.isEmpty ? nil : reasons.joined(separator: " · ")
    }

    private var note: String? {
        var parts = session.tally.reasons
        let recipes = session.recipesInUse
        if !recipes.isEmpty { parts.append(recipes.count == 1 ? "recipe “\(recipes.keys.first!)”" : "\(recipes.count) recipes") }
        if session.options.secondCopy != nil { parts.append("with a second copy") }
        if !session.options.verify { parts.append("copies not checked") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
