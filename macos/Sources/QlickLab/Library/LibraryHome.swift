// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// The library: every Archive and its folders on one page, then the Boxes, found again by name, film, camera, note or
/// file name. A folder is where it lies; nothing here copies, moves or changes a photograph.
struct LibraryHome: View {
    let model: EditorModel
    @State private var dropping = false
    @FocusState private var searching: Bool

    private var lab: LabState { model.lab }

    private var query: String { lab.libraryQuery }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.dim)
                    TextField("", text: Binding(get: { lab.libraryQuery }, set: { lab.libraryQuery = $0 })).quietPrompt("Search", empty: lab.libraryQuery.isEmpty)
                        .textFieldStyle(.plain).font(.system(size: 12.5)).focused($searching)
                    if !query.isEmpty {
                        Button { lab.libraryQuery = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.dim) }.buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 10).frame(width: 400, height: 28)
                .help(LibraryFindBar.searchHelp)
                .background(Capsule().fill(Color.white.opacity(0.07)))
                Spacer()
                if lab.overview == .boxes {
                    Button { lab.newBox() } label: { Label("New Box", systemImage: "plus") }
                        .buttonStyle(QPrimaryButtonStyle())
                } else {
                    Button { lab.importPanel() } label: { Label("Import a Folder…", systemImage: "square.and.arrow.down") }
                        .buttonStyle(QPillButtonStyle())
                    Button { lab.newArchive() } label: { Label("New Archive", systemImage: "plus") }
                        .buttonStyle(QPrimaryButtonStyle())
                }
            }
            .padding(.horizontal, 16)
            .frame(height: 44)
            .background(Color(white: 0.04))
            .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }

            // Fields (`rating:>=3 film:portra…`) look at the photographs themselves: the folders shown are those
            // holding photographs that match. Plain words also look at names, films, notes and files, as before.
            let parsed = PhotoQuery.parse(query, label: LabState.labelWord)
            let found = parsed.isEmpty ? [] : lab.smartFrames(parsed)
            let fielded = LibrarySearch.fielded(parsed)
            let results = fielded
                ? LibrarySearch.folders(holding: found, archives: lab.store.archives, roots: { lab.store.roots(of: $0) })
                : LibrarySearch.results(query, archives: lab.store.archives, stats: lab.store.stats, stocks: model.films,
                                        roots: { lab.store.roots(of: $0) })
            let boxes = fielded ? [] : LibrarySearch.boxes(query, in: lab.holderChoicesAll)
            if lab.store.archives.isEmpty && lab.store.boxes.isEmpty {
                LibraryEmpty(model: model)
            } else if results.isEmpty && boxes.isEmpty && found.isEmpty {
                VStack(spacing: 8) {
                    Text("Nothing matches “\(query)”").font(Theme.title(16)).foregroundStyle(Theme.paper)
                    Text("Search looks at Archive, folder and Box names, the film, the camera, the notes,\nthe films frames were developed on, and file names. Fields look at each photograph:\nrating:>=3  pick  label:red  film:portra  camera:m11  lens:35  iso:>800  date:2026-09  keyword:usa")
                        .font(.system(size: 12)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                // The sidebar's Archives and Boxes open here, on their part (`LabState.showOverview`).
                ScrollViewReader { scroller in
                    ScrollView(.vertical) {
                        LazyVStack(alignment: .leading, spacing: 34) {
                            Color.clear.frame(height: 0).id("archives")
                            if !found.isEmpty { FoundStrip(model: model, query: query, count: found.count, rules: parsed) }
                            // The Boxes' entry shows the Boxes and their Rolls only, the Archives' the
                            // Archives only; the Library's page (no entry chosen) shows both.
                            if lab.overview != .boxes {
                                ForEach(results) { result in
                                    ArchiveSection(model: model, archive: result.archive, entries: result.entries, reasons: result.reasons, whole: query.isEmpty)
                                }
                            }
                            if lab.overview != .archives, !boxes.isEmpty || lab.overview == .boxes {
                                BoxesShelf(model: model, boxes: boxes, drawn: query.isEmpty).id("boxes")
                            }
                        }
                        .padding(.horizontal, 28).padding(.vertical, 26)
                    }
                    .onAppear { scroll(scroller) }
                    .onChange(of: lab.overviewStamp) { _, _ in scroll(scroller) }
                }
            }
        }
        .background(Theme.bg)
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous).strokeBorder(Theme.accent, lineWidth: 2).padding(10).allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in LabDrop.load(providers) { lab.importFolders($0) } }
        .environment(\.colorScheme, .dark)
    }

    private func scroll(_ scroller: ScrollViewProxy) {
        guard let part = lab.overview else { return }
        DispatchQueue.main.async { scroller.scrollTo(part == .boxes ? "boxes" : "archives", anchor: .top) }
    }
}

/// The library's search: every word must be found somewhere in the folder or its Archive.
enum LibrarySearch {
    struct Result: Identifiable {
        var archive: Archive
        var entries: [ArchiveFolder]
        /// Why a Folder was found, when it isn't by its own name: a film of its developments, a file.
        var reasons: [UUID: String]
        var id: UUID { archive.id }
    }

    /// Without words, each Archive with its Folders on top (`roots`); with words, every folder of the catalogue that
    /// matches, a folder under another included.
    static func results(_ query: String, archives: [Archive], stats: [UUID: FolderStats], stocks: [Stock],
                        roots: (Archive) -> [URL] = { $0.folders.map(\.url) }) -> [Result] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else {
            return archives.filter { !$0.archived }.map { archive in
                let top = Set(roots(archive).map(\.path))
                return Result(archive: archive, entries: archive.folders.filter { top.contains($0.folder) }, reasons: [:])
            }
        }
        let stockNames = Dictionary(stocks.map { ($0.id, $0.name) }) { first, _ in first }
        var results: [Result] = []
        for archive in archives {
            var entries: [ArchiveFolder] = [], reasons: [UUID: String] = [:]
            for entry in archive.folders {
                let stat = stats[entry.id]
                let films = (stat?.films ?? [:]).map { (name: stockNames[$0.key] ?? $0.key, count: $0.value) }
                let own = [archive.name, archive.notes, entry.name, entry.film, entry.camera, entry.notes].joined(separator: " ")
                var reason: String?
                let found = words.allSatisfy { word in
                    if own.localizedStandardContains(word) { return true }
                    if let film = films.first(where: { $0.name.localizedStandardContains(word) }) {
                        reason = "\(film.count) frame\(film.count > 1 ? "s" : "") developed on \(film.name)"
                        return true
                    }
                    if let name = stat?.names.first(where: { $0.localizedStandardContains(word) }) {
                        reason = name
                        return true
                    }
                    return false
                }
                if found { entries.append(entry); if let reason { reasons[entry.id] = reason } }
            }
            if !entries.isEmpty { results.append(Result(archive: archive, entries: entries, reasons: reasons)) }
        }
        return results
    }

    /// Whether a query asks the photographs themselves (a field, a mark, a minus), not only words.
    static func fielded(_ query: RuleGroup) -> Bool {
        !query.groups.isEmpty || query.rules.contains { $0.field != .text }
    }

    /// The Folders on top of each Archive holding photographs among `paths`, each with how many.
    static func folders(holding paths: [String], archives: [Archive], roots: (Archive) -> [URL]) -> [Result] {
        guard !paths.isEmpty else { return [] }
        var results: [Result] = []
        for archive in archives {
            var entries: [ArchiveFolder] = [], reasons: [UUID: String] = [:]
            for root in roots(archive) {
                let path = root.labStandardized.path
                let count = paths.reduce(0) { $0 + ($1.hasPrefix(path + "/") ? 1 : 0) }
                guard count > 0, let entry = archive.folders.first(where: { URL(fileURLWithPath: $0.folder, isDirectory: true).labStandardized.path == path }) else { continue }
                entries.append(entry)
                reasons[entry.id] = count == 1 ? "1 photograph matches" : "\(count) photographs match"
            }
            if !entries.isEmpty { results.append(Result(archive: archive, entries: entries, reasons: reasons)) }
        }
        return results
    }

    /// The Boxes and Rolls whose names (or their Boxes') hold every word; every Box on top without words.
    static func boxes(_ query: String, in choices: [(holder: Holder, name: String, depth: Int)]) -> [(holder: Holder, name: String, depth: Int)] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return choices }
        return choices.filter { choice in words.allSatisfy { choice.name.localizedStandardContains($0) } }
    }
}

private struct ArchiveSection: View {
    let model: EditorModel
    let archive: Archive
    let entries: [ArchiveFolder]
    let reasons: [UUID: String]
    /// Every Folder shown (no search): the card that adds one follows them.
    var whole = true
    @State private var renaming = false
    @State private var name = ""
    @State private var notes = ""
    @State private var editingNotes = false

    private var lab: LabState { model.lab }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                if renaming {
                    TextField("", text: $name).quietPrompt("Archive name", empty: name.isEmpty)
                        .textFieldStyle(.plain).font(Theme.title(20)).frame(maxWidth: 380)
                        .onSubmit { lab.store.update(archive.id) { $0.name = name.trimmingCharacters(in: .whitespaces).isEmpty ? $0.name : name }; renaming = false }
                        .onExitCommand { renaming = false }
                } else {
                    Text(archive.name).font(Theme.title(20)).foregroundStyle(Theme.paper)
                        .onTapGesture(count: 2) { name = archive.name; renaming = true }
                        .help("Double-click to rename")
                }
                Text(Self.summary(archive, roots: entries, stats: lab.store.stats)).font(Theme.value(11.5)).foregroundStyle(Theme.dim)
                Spacer()
                Menu {
                    ArchiveMenuItems(lab: lab, archive: archive) { notes = archive.notes; editingNotes = true }
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.dim).frame(width: 28, height: 24).contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
            }
            if editingNotes {
                TextField("", text: $notes, axis: .vertical).quietPrompt("Archive note", empty: notes.isEmpty)
                    .textFieldStyle(.plain).font(.system(size: 12.5)).foregroundStyle(Color(white: 0.8)).lineLimit(1...5)
                    .padding(9).background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.06))).frame(maxWidth: 560)
                    .onSubmit { lab.store.update(archive.id) { $0.notes = notes }; editingNotes = false }
                    .onExitCommand { editingNotes = false }
            } else if !archive.notes.isEmpty {
                Text(archive.notes).font(.system(size: 12.5)).foregroundStyle(Color(white: 0.62)).frame(maxWidth: 620, alignment: .leading)
                    .onTapGesture(count: 2) { notes = archive.notes; editingNotes = true }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 264, maximum: 340), spacing: 28, alignment: .top)], alignment: .leading, spacing: 24) {
                ForEach(entries) { entry in
                    FolderCard(model: model, archive: archive, entry: entry, reason: reasons[entry.id])
                }
                if whole {
                    Button { lab.importPanel(into: archive.id) } label: {
                        VStack(spacing: 6) {
                            Image(systemName: "plus").font(.system(size: 16, weight: .light))
                            Text("Add a folder").font(.system(size: 11.5))
                        }
                        .foregroundStyle(Theme.dim)
                        .frame(maxWidth: .infinity).frame(height: 96)
                        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    static func summary(_ archive: Archive, roots: [ArchiveFolder], stats: [UUID: FolderStats]) -> String {
        let all = roots.compactMap { stats[$0.id] }
        let total = all.reduce(0) { $0 + $1.total }, picks = all.reduce(0) { $0 + $1.picks }
        var parts = ["\(roots.count) folder\(roots.count == 1 ? "" : "s")"]
        if total > 0 { parts.append(total == 1 ? "1 frame" : "\(total) frames") }
        if picks > 0 { parts.append("\(picks) picked") }
        return parts.joined(separator: " · ")
    }
}

/// Over the library's results: how many photographs of the catalogue the search finds, to see them on the contact
/// sheet or keep the search as a Smart Roll.
private struct FoundStrip: View {
    let model: EditorModel
    let query: String
    let count: Int
    let rules: RuleGroup
    private var lab: LabState { model.lab }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "photo.on.rectangle.angled").font(.system(size: 14)).foregroundStyle(Theme.accent)
            Text(count == 1 ? "1 photograph matches" : "\(count) photographs match").font(Theme.title(15)).foregroundStyle(Theme.paper)
            Spacer()
            Button("Show on the Contact Sheet") { lab.openFound(query) }.buttonStyle(QPrimaryButtonStyle())
            Button { lab.newSmartRoll(rules: rules, name: query) } label: { Label("Save as Smart Roll…", systemImage: SmartRollEditor.symbol) }
                .buttonStyle(QPillButtonStyle())
        }
        .padding(.horizontal, 16).frame(height: 52)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.05)))
    }
}

/// The Boxes on the library's page: each a chip that opens it, with its count.
private struct BoxesShelf: View {
    let model: EditorModel
    let boxes: [(holder: Holder, name: String, depth: Int)]
    /// Without a search, the Boxes on top drawn as on a shelf, as an open Box shows its own (a classic tree: what's
    /// inside a Box is seen by opening it); with one, every match as a chip.
    var drawn = true
    private var lab: LabState { model.lab }

    /// The Boxes on top as shelf objects.
    private var shelf: [BoxShelfItem] {
        lab.store.listedBoxes.map { box in
            BoxShelfItem(kind: .box, target: .box(box.id), name: box.name, count: lab.store.frames(of: .box(box.id)).count,
                         boxes: box.boxes.count, rolls: box.rolls.count)
        } + lab.store.looseRolls.map { roll in
            // The Rolls at the top, in no Box, as their canisters.
            let list = lab.store.frames(of: .roll(roll.id, box: CatalogStore.looseID))
            return BoxShelfItem(kind: roll.isSmart ? .smartRoll : .roll, target: .roll(roll.id, box: CatalogStore.looseID), name: roll.name,
                                count: list.count, leader: Array(list.prefix(2)))
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text("Boxes").font(Theme.title(20)).foregroundStyle(Theme.paper)
                Text("Photographs gathered from any Archive").font(Theme.value(11.5)).foregroundStyle(Theme.dim)
                Spacer()
                Button { lab.newBox() } label: { Image(systemName: "plus").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.dim).frame(width: 28, height: 24).contentShape(Rectangle()) }
                    .buttonStyle(.plain).help("New Box")
            }
            if drawn {
                let art = CGSize(width: 200, height: 150)
                let boxes = shelf.filter { $0.kind == .box }, rolls = shelf.filter { $0.kind != .box }
                LazyVGrid(columns: [GridItem(.adaptive(minimum: art.width, maximum: art.width + 20), spacing: 28, alignment: .topLeading)],
                          alignment: .leading, spacing: 22) {
                    ForEach(boxes) { item in
                        ShelfObject(lab: lab, item: item, size: CGSize(width: art.width, height: art.height + BoxShelfLayout.nameBand), art: art, ink: .dark)
                    }
                }
                // A Roll is twice as wide as a Box: its film runs out of the cartridge, as wide as the cartridge's body.
                if !rolls.isEmpty {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: art.width * 2 + 28, maximum: art.width * 2 + 48), spacing: 28, alignment: .topLeading)],
                              alignment: .leading, spacing: 22) {
                        ForEach(rolls) { item in
                            ShelfObject(lab: lab, item: item, size: CGSize(width: art.width * 2 + 28, height: art.height + BoxShelfLayout.nameBand), art: art, ink: .dark)
                        }
                    }
                }
            } else if !boxes.isEmpty {
                // Each Box on its line, what it holds (its Boxes and Rolls, at any depth) under it, one step in.
                VStack(alignment: .leading, spacing: 18) {
                    ForEach(Array(Self.groups(boxes).enumerated()), id: \.offset) { _, group in
                        VStack(alignment: .leading, spacing: 8) {
                            BoxChip(lab: lab, holder: group.top.holder, name: group.top.name).frame(maxWidth: 280)
                            if !group.inside.isEmpty {
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 200, maximum: 280), spacing: 10, alignment: .leading)], alignment: .leading, spacing: 10) {
                                    ForEach(Array(group.inside.enumerated()), id: \.offset) { _, choice in
                                        BoxChip(lab: lab, holder: choice.holder, name: lab.store.shortName(choice.holder) ?? choice.name)
                                    }
                                }
                                .padding(.leading, 22)
                            }
                        }
                    }
                }
            }
            EmptyCanisterDrop(lab: lab)
        }
    }
}

extension BoxesShelf {
    typealias Choice = (holder: Holder, name: String, depth: Int)
    /// The choices in tree order, gathered under each Box on top; a search's matches, at any depth, each stand alone.
    static func groups(_ choices: [Choice]) -> [(top: Choice, inside: [Choice])] {
        var groups: [(top: Choice, inside: [Choice])] = []
        for choice in choices {
            if choice.depth > 0, !groups.isEmpty, choice.depth > groups[groups.count - 1].top.depth {
                groups[groups.count - 1].inside.append(choice)
            } else {
                groups.append((choice, []))
            }
        }
        return groups
    }
}

/// The place to drop Rolls, folders or photographs: an empty cartridge drawn in a hairline, waiting to be
/// loaded. What's dropped makes a new Box, as on the Boxes' entry of the sidebar (`SidebarTarget.boxes`).
private struct EmptyCanisterDrop: View {
    let lab: LabState
    @State private var plan: DropPlan?

    var body: some View {
        let lit = plan != nil && plan?.operation != .refused
        VStack(spacing: 12) {
            LabGlyphView(glyph: .dropCanister, size: 120, color: lit ? Theme.accent : Color(white: 0.62))
            Text(plan.map { "\($0.verb) \($0.rest)" } ?? "Drop Rolls here")
                .font(.system(size: 14, weight: .medium)).foregroundStyle(lit ? Theme.paper : Color(white: 0.72))
            Text("Drop a folder, a Roll or photographs to make a new Box. Nothing moves on the disk.")
                .font(.system(size: 12)).foregroundStyle(Theme.dim)
        }
        .frame(maxWidth: .infinity, minHeight: 240)
        .background(RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
            .strokeBorder(lit ? Theme.accent : Color.white.opacity(0.1), style: StrokeStyle(lineWidth: 1, dash: [4, 4])))
        .padding(.top, 14)
        .contentShape(Rectangle())
        .onDrop(of: [LabDragItem.type], delegate: ShelfDrop(lab: lab, target: .boxes, plan: $plan))
        .accessibilityLabel("Drop Rolls here to make a new Box")
    }
}

private struct BoxChip: View {
    let lab: LabState
    let holder: Holder
    let name: String
    @State private var hovered = false

    var body: some View {
        let glyph: LabGlyph = switch holder { case .box(let id): lab.store.holdsDevelopedFilm(id) ? .filmBox : .box; case .roll: .canister }
        let view: LabView = switch holder { case .box(let id): .box(id); case .roll(let id, let box): .roll(id, box: box) }
        Button { lab.open(view) } label: {
            HStack(spacing: 8) {
                LabGlyphView(glyph: glyph, size: 15, color: Theme.dim)
                Text(name).font(.system(size: 12.5, weight: .medium)).foregroundStyle(Theme.paper).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 4)
                Text("\(lab.store.frames(of: holder).count)").font(Theme.value(11.5)).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 12).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(hovered ? 0.08 : 0.05)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
    }
}

/// A folder as a short strip of its first frames, with its counts (the folders under it included).
private struct FolderCard: View {
    let model: EditorModel
    let archive: Archive
    let entry: ArchiveFolder
    let reason: String?
    @State private var hovered = false
    @State private var editing = false

    private var lab: LabState { model.lab }

    var body: some View {
        let stats = lab.store.stats[entry.id]
        let open = lab.current?.entry.folder == entry.folder
        VStack(alignment: .leading, spacing: 8) {
            FolderStrip(folder: entry.url, names: Array((stats?.names ?? []).prefix(6)))
                .frame(height: 64)
                .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(Color.white.opacity(hovered ? 0.28 : 0.08), lineWidth: 1))
                .opacity(stats?.missing == true ? 0.35 : 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    if open { Circle().fill(Theme.accent).frame(width: 5, height: 5) }
                    Text(entry.name).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.paper).lineLimit(1)
                    Spacer(minLength: 4)
                    Button { editing = true } label: { Image(systemName: "pencil").font(.system(size: 10.5)).foregroundStyle(Theme.dim).frame(width: 20, height: 18).contentShape(Rectangle()) }
                        .buttonStyle(.plain).opacity(hovered || editing ? 1 : 0)
                        .help("The folder's film, camera and notes")
                        .popover(isPresented: $editing, arrowEdge: .bottom) { FolderCardEditor(lab: lab, archive: archive.id, entry: entry) }
                }
                if !entry.film.isEmpty || !entry.camera.isEmpty {
                    Text([entry.film, entry.camera].filter { !$0.isEmpty }.joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(Color(white: 0.68)).lineLimit(1)
                }
                if let stats {
                    if stats.missing {
                        HStack(spacing: 8) {
                            Text(VolumeReach.offline(entry.folder) ? "Offline: “\(VolumeReach.volumeName(of: entry.folder))” \(VolumeReach.isSilent(entry.folder) ? "isn’t answering" : "isn’t connected")" : "Folder not found").font(.system(size: 11.5)).foregroundStyle(Theme.warn)
                                .lineLimit(1)
                            // Where it is now (another disk holding the copy).
                            Button("Locate…") { lab.locateFolderPanel(entry.folder, archive: archive.id) }
                                .buttonStyle(.plain).font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Theme.paper)
                                .help("Point the Archive at this folder’s new place")
                        }
                    } else {
                        HStack(spacing: 9) {
                            Text(stats.total == 1 ? "1 frame" : "\(stats.total) frames").font(Theme.value(11.5)).foregroundStyle(Theme.dim)
                            if stats.picks > 0 { count(.pick, stats.picks) }
                            if stats.rejects > 0 { count(.reject, stats.rejects) }
                            if stats.edited > 0 { Text("\(stats.edited) developed").font(Theme.value(11.5)).foregroundStyle(Theme.dim) }
                        }
                    }
                }
                if let reason { Text(reason).font(.system(size: 11)).foregroundStyle(Theme.paper.opacity(0.8)).lineLimit(1) }
                if !entry.notes.isEmpty { Text(entry.notes).font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(2) }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { lab.open(.folder(entry.folder, archive: archive.id)) }
        // A folder card drags as its sidebar row does: onto a Box it makes a Roll, onto an Archive it joins it.
        .onDrag { lab.provider(dragging: .folder(entry.folder, archive: archive.id)) } preview: {
            SidebarDragPreview(symbol: LabGlyph.archive.symbol, name: entry.name)
        }
        .onHover { hovered = $0 }
        .contextMenu {
            Button("Open on the Contact Sheet") { lab.open(.folder(entry.folder, archive: archive.id)) }
            Button("Film, Camera and Notes…") { editing = true }
            Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([entry.url]) }
            FolderMoveMenu(lab: lab, archive: archive, entry: entry)
            Divider()
            Button("Remove the Folder from the Archive") { lab.removeFolder(entry, from: archive.id) }
        }
        .help(entry.folder)
    }

    private func count(_ flag: PhotoSidecar.Flag, _ value: Int) -> some View {
        HStack(spacing: 3) {
            MarkGlyph(flag: flag).frame(width: 13, height: 10)
            Text("\(value)").font(Theme.value(11.5)).foregroundStyle(Color(white: 0.75))
        }
    }
}

/// A folder's first frames on a piece of film.
private struct FolderStrip: View {
    let folder: URL
    let names: [String]
    @State private var images: [String: CGImage] = [:]

    var body: some View {
        GeometryReader { geometry in
            let perforation: CGFloat = 7
            let height = geometry.size.height - 2 * perforation
            let width = height * 1.5, gap: CGFloat = 4
            let count = max(Int(((geometry.size.width - gap) / (width + gap)).rounded(.up)), 1)
            ZStack(alignment: .topLeading) {
                Color.black
                Canvas { context, size in
                    // Perforations along both edges.
                    var x: CGFloat = 4
                    while x + 5 < size.width {
                        for y in [1.5, size.height - perforation + 1.5] {
                            context.fill(Path(roundedRect: CGRect(x: x, y: y, width: 5, height: 4), cornerRadius: 1), with: .color(Color(white: 0.16)))
                        }
                        x += 8.6
                    }
                }
                HStack(spacing: gap) {
                    ForEach(0..<count, id: \.self) { index in
                        ZStack {
                            Color(white: 0.07)
                            if names.indices.contains(index), let image = images[names[index]] {
                                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
                            }
                        }
                        .frame(width: width, height: height).clipped()
                    }
                }
                .padding(.leading, gap).padding(.top, perforation)
            }
            // Held to the card's width, so a strip never runs into the next folder's.
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .clipped()
        }
        .task(id: names) {
            for name in names where images[name] == nil {
                let file = PhotoFile(url: folder.appendingPathComponent(name))
                let image = await PhotoThumbnails.shared.image(for: file, size: .medium)
                guard !Task.isCancelled else { return }
                if let image { images[name] = image }
            }
        }
    }
}

/// A folder's card: its name in the lab, the film, camera and notes, edited in place (the library's cards and the
/// sidebar).
struct FolderCardEditor: View {
    let lab: LabState
    let archive: UUID
    @State var entry: ArchiveFolder

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CapsLabel("Folder")
            field("Name", $entry.name)
            field("Film loaded", $entry.film, prompt: "Portra 400, pushed +1…")
                .help("Printed along the edge of the contact sheet’s strips. The folder and its photographs aren’t changed.")
            field("Camera", $entry.camera, prompt: "Leica M6, 35 mm")
            VStack(alignment: .leading, spacing: 4) {
                Text("Notes").font(.system(size: 11)).foregroundStyle(Theme.dim)
                TextField("Place, light, development…", text: $entry.notes, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(2...5)
            }
        }
        .padding(16)
        .frame(width: 320)
        .onChange(of: entry) { _, entry in
            lab.store.updateFolder(entry.id, in: archive) { stored in
                stored.name = entry.name.trimmingCharacters(in: .whitespaces).isEmpty ? stored.name : entry.name
                stored.film = entry.film; stored.camera = entry.camera; stored.notes = entry.notes
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>, prompt: String = "") -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 11)).foregroundStyle(Theme.dim)
            TextField(prompt, text: text).textFieldStyle(.roundedBorder)
        }
    }
}

private struct LibraryEmpty: View {
    let model: EditorModel
    var body: some View {
        VStack(spacing: 16) {
            QMark(size: 54)
            Text("Your lab is empty").font(Theme.title(19)).foregroundStyle(Theme.paper)
            Text("Drop a folder of photographs here: it becomes the first folder of an Archive.\nNothing is copied or moved.")
                .font(.system(size: 13)).foregroundStyle(Theme.dim).multilineTextAlignment(.center)
            Button("Import a Folder…") { model.lab.importPanel() }.buttonStyle(QPrimaryButtonStyle())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Moves a Folder to another Archive, with its card (nothing moves on disk): the library's cards and the sidebar.
struct FolderMoveMenu: View {
    let lab: LabState
    let archive: Archive
    let entry: ArchiveFolder

    var body: some View {
        let others = lab.store.ordinary.filter { $0.id != archive.id }
        Menu("Move to Archive") {
            ForEach(others) { other in
                Button(other.name) { lab.store.moveFolder(entry.id, from: archive.id, to: other.id) }
            }
        }
        .disabled(others.isEmpty)
    }
}
