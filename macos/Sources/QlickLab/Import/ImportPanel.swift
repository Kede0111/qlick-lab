// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The import's choices in three blocks (which photographs, where they go, with what), the folders they'll make shown
/// before anything is written. What is rarely changed stays folded, its value beside its name.
struct ImportPanel: View {
    let model: EditorModel
    @State private var profileName = ""
    @State private var askingName = false
    /// Custom chosen while its text is still one of the ready-made forms.
    @State private var customFolders = false
    @State private var customNames = false

    static let inPlaceLine = "The photographs stay where they are: nothing is copied or renamed. Only those checked join the Archive."

    var body: some View {
        @Bindable var session = model.lab.importer
        let options = session.options
        let structure = customFolders ? .custom : ImportStructure(template: options.folders)
        let naming = customNames ? .custom : ImportNaming(template: options.rename)
        ScrollViewReader { reader in
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 6) {
                        Menu {
                            if session.profiles.isEmpty { Text("No saved settings yet") }
                            ForEach(session.profiles.keys.sorted(), id: \.self) { name in
                                Button(name) { session.apply(profile: name) }
                            }
                            if !session.profiles.isEmpty {
                                Divider()
                                Menu("Delete") {
                                    ForEach(session.profiles.keys.sorted(), id: \.self) { name in Button(name) { session.deleteProfile(name) } }
                                }
                            }
                        } label: { Label(currentProfile(session) ?? "Saved Settings", systemImage: "chevron.down").font(Theme.caps(12)).labelStyle(.titleAndIcon) }
                            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                        Spacer()
                        Button("Save…") { profileName = currentProfile(session) ?? ""; askingName = true }.buttonStyle(QPillButtonStyle())
                            .help("Saves this panel’s choices under a name, to use again in one click.")
                    }
                    if askingName {
                        HStack(spacing: 6) {
                            PanelField("Name, e.g. Leica trip", text: $profileName)
                            Button("Save") { session.saveProfile(named: profileName); askingName = false }.buttonStyle(QPillButtonStyle())
                                .disabled(profileName.trimmingCharacters(in: .whitespaces).isEmpty)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 12)
                .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }

                // Three questions, in order: which photographs, where they go, and with what.
                PanelSection("From") {
                    ImportModeChoice(session: session, card: session.source?.kind == .card || session.source?.kind == .phone)
                    PanelToggle("Leave out what’s already imported", isOn: $session.options.skipDuplicates, help: "Photographs this catalog imported before")
                    PanelToggle("Leave out the frames crossed out", isOn: $session.options.skipRejected, help: "A cross here means the frame isn’t imported")
                    if session.frames.contains(where: { $0.companion != nil }) {
                        HStack {
                            Text("RAW + JPEG").font(.system(size: 11.5)).foregroundStyle(Color(white: 0.8))
                            Spacer()
                            Picker("", selection: $session.options.pairs) { ForEach(ImportPairs.allCases, id: \.self) { Text($0.title).tag($0) } }
                                .labelsHidden().controlSize(.small).fixedSize()
                        }
                    }
                }

                PanelSection("To") {
                    ArchiveChooser(model: model, session: session)
                    if options.mode != .add {
                        if options.mode == .move, session.source?.kind == .card {
                            PanelHint("Move isn’t offered for memory cards. Copy, check, then format the card in the camera.", warn: true)
                        }
                        FolderRow(title: "Folder", url: options.destination, placeholder: "Choose a folder…") { session.options.destination = $0 }
                        if let free = session.freeSpace {
                            let need = session.bytesNeeded
                            Text("\(LabNumbers.size(free)) free · this import needs \(LabNumbers.size(need))")
                                .font(Theme.value(10.5)).foregroundStyle(free < need ? Theme.warn : Theme.dim)
                        }
                        PanelToggle("Second copy", isOn: Binding(get: { options.secondCopy != nil }, set: { on in
                            if on { chooseFolder("Second Copy") { session.options.secondCopy = $0 } } else { session.options.secondCopy = nil }
                        }), help: "A second copy of every file, on another disk")
                        if let second = options.secondCopy {
                            FolderRow(title: "Also to", url: second, placeholder: "") { session.options.secondCopy = $0 }
                        }
                    }
                    // Always in sight; leaving the photographs where they are greys them (the tooltip says why).
                    Group {
                        PanelFold("Folders", summary: structure == .custom ? options.folders : structure.title, open: customFolders) {
                            ChoiceList(choices: ImportStructure.allCases.map { ($0, $0.title, $0.example) }, selection: Binding(
                                get: { customFolders ? .custom : ImportStructure(template: options.folders) },
                                set: { choice in
                                    customFolders = choice == .custom
                                    if let template = choice.template { session.options.folders = template }
                                }))
                            if customFolders || ImportStructure(template: options.folders) == .custom {
                                TemplateEditor(template: $session.options.folders, files: false, placeholder: "e.g. {yyyy}/{month}")
                            }
                            Stepper(value: Binding(get: { options.clockOffset / 60 }, set: { session.options.clockOffset = $0 * 60 }), in: -23...23) {
                                Text(options.clockOffset == 0 ? "Camera clock as it is" : "Camera clock \(options.clockOffset > 0 ? "+" : "−")\(abs(options.clockOffset) / 60) h")
                                    .font(.system(size: 11.5)).foregroundStyle(options.clockOffset == 0 ? Theme.dim : Theme.paper)
                            }
                            .controlSize(.small)
                            .help("Shifts capture times, for a camera left on another time zone")
                            Stepper(value: $session.options.dayStart, in: 0...8) {
                                Text(options.dayStart == 0 ? "A day starts at midnight" : "A day starts at 0\(options.dayStart):00")
                                    .font(.system(size: 11.5)).foregroundStyle(options.dayStart == 0 ? Theme.dim : Theme.paper)
                            }
                            .controlSize(.small)
                            .help("Frames taken before this hour count as the evening before")
                        }
                        // Asked for by the folders or the names chosen: in sight, whichever is folded.
                        if options.folders.contains("{job}") || options.rename.contains("{job}") {
                            PanelField("Job name", text: $session.options.job)
                        }
                        if options.mode != .add { PlanTree(session: session) }
                        PanelFold("File Names", summary: naming == .custom ? options.rename : naming.title, open: customNames) {
                            ChoiceList(choices: ImportNaming.allCases.map { ($0, $0.title, $0.example) }, selection: Binding(
                                get: { customNames ? .custom : ImportNaming(template: options.rename) },
                                set: { choice in
                                    customNames = choice == .custom
                                    if let template = choice.template { session.options.rename = template }
                                }))
                            if customNames || ImportNaming(template: options.rename) == .custom {
                                TemplateEditor(template: $session.options.rename, files: true, placeholder: "e.g. {date}_{camera}_{seq:4}")
                            }
                        }
                    }
                    .disabled(options.mode == .add)
                    .opacity(options.mode == .add ? 0.4 : 1)
                    .help(options.mode == .add ? Self.inPlaceLine : "")
                    if options.mode != .add, let example = session.exampleLine {
                        Text(example).font(Theme.value(10.5)).foregroundStyle(Theme.label)
                            .lineLimit(2).truncationMode(.middle).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 8).padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.black.opacity(0.25)))
                            .help("Where the photograph in view goes, and its new name")
                    }
                    if options.mode != .add {
                        PanelToggle("Check every copy", isOn: $session.options.verify, help: "Reads each copy back and compares it with its original. Slower, and safe.")
                        if session.source?.volume != nil {
                            PanelToggle("Eject when it’s done", isOn: $session.options.ejectAfter, help: "Ejects the card once the import is done")
                        }
                    }
                }

                PanelSection("With") {
                    RecipeChooser(model: model)
                    PanelToggle("Stack the bursts", isOn: Binding(get: { options.stackBursts == true }, set: { session.options.stackBursts = $0 ? true : nil }),
                                help: "Frames taken within 2 seconds become a stack")
                    PanelFold("Words", summary: Self.filled([options.keywords, options.creator, options.copyright, options.caption])) {
                        VStack(alignment: .leading, spacing: 8) {
                            PanelField("Keywords, separated by commas", text: $session.options.keywords)
                            PanelField("Author", text: $session.options.creator)
                            PanelField("Copyright", text: $session.options.copyright)
                            PanelField("Caption", text: $session.options.caption)
                        }
                        .help("Written in a standard .xmp file beside each photograph, where other programs read them.")
                    }
                    PanelFold("Folder Card", summary: Self.filled([options.film, options.camera, options.notes].map { $0 ?? "" })) {
                        VStack(alignment: .leading, spacing: 8) {
                            PanelField("Film loaded, e.g. Portra 400 pushed +1", text: optional($session.options.film))
                            PanelField("Camera", text: optional($session.options.camera))
                            PanelField("Notes", text: optional($session.options.notes))
                        }
                        .help(options.mode == .add ? "Written on the card of the Folder the photographs are added from: it travels with the folder."
                                                   : "Written on the card of each Folder the import makes: it travels with the folder.")
                    }
                }
                .id("recipe")
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.never)
        .onChange(of: session.panelSection) { _, section in
            guard let section else { return }
            withAnimation { reader.scrollTo(section, anchor: .top) }
            session.panelSection = nil
        }
        }
    }

    /// The filled fields of a fold, in its line: the only one's text, or how many.
    private static func filled(_ texts: [String]) -> String {
        let written = texts.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        return written.count > 1 ? "\(written.count) filled in" : written.first ?? "None"
    }

    /// An optional text as a field's text: empty is nil.
    private func optional(_ binding: Binding<String?>) -> Binding<String> {
        Binding(get: { binding.wrappedValue ?? "" }, set: { binding.wrappedValue = $0.isEmpty ? nil : $0 })
    }

    private func currentProfile(_ session: ImportSession) -> String? {
        session.profiles.first { $0.value == session.options }?.key
    }
}

/// Asks for a folder.
@MainActor func chooseFolder(_ title: String, then: @escaping @MainActor (URL) -> Void) {
    let panel = NSOpenPanel()
    panel.title = title
    panel.prompt = "Choose"
    panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true; panel.allowsMultipleSelection = false
    LabPanel.begin(panel) { response in
        guard response == .OK, let url = panel.url else { return }
        MainActor.assumeIsolated { then(url) }
    }
}

// MARK: Pieces

struct PanelSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CapsLabel(title)
            content
        }
        .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
    }
}

/// A line of a block that opens on its choices: its name, and what is chosen now. Remembered open or folded.
struct PanelFold<Content: View>: View {
    let title: String
    let summary: String
    /// Kept open: a choice inside is being written.
    var held = false
    @ViewBuilder var content: Content
    @AppStorage("importFoldsOpen") private var folds = ""

    init(_ title: String, summary: String, open held: Bool = false, @ViewBuilder content: () -> Content) {
        self.title = title; self.summary = summary; self.held = held; self.content = content()
    }

    private var names: [String] { folds.split(separator: ",").map(String.init) }

    var body: some View {
        let open = held || names.contains(title)
        VStack(alignment: .leading, spacing: 8) {
            Button { folds = (open ? names.filter { $0 != title } : names + [title]).joined(separator: ",") } label: {
                HStack(spacing: 6) {
                    Image(systemName: "chevron.right").font(.system(size: 8.5, weight: .semibold)).foregroundStyle(Theme.dim)
                        .rotationEffect(.degrees(open ? 90 : 0)).frame(width: 10)
                    Text(title).font(.system(size: 12)).foregroundStyle(Color(white: 0.8))
                    Spacer(minLength: 8)
                    Text(summary).font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                }
                .frame(height: 22).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(open ? "Open" : "Folded")
            if open { content }
        }
    }
}

struct PanelField: View {
    let prompt: String
    @Binding var text: String
    init(_ prompt: String, text: Binding<String>) { self.prompt = prompt; _text = text }
    var body: some View {
        TextField("", text: $text).quietPrompt(prompt, empty: text.isEmpty)
            .textFieldStyle(.plain).font(.system(size: 12)).foregroundStyle(Theme.paper)
            .padding(.horizontal, 8).frame(height: 26)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.07)))
    }
}

struct PanelToggle: View {
    let title: String
    @Binding var isOn: Bool
    var help: String
    init(_ title: String, isOn: Binding<Bool>, help: String) { self.title = title; _isOn = isOn; self.help = help }
    var body: some View {
        Toggle(isOn: $isOn) { Text(title).font(.system(size: 11.5)).foregroundStyle(Color(white: 0.8)) }
            .toggleStyle(.checkbox).tint(Theme.accent).help(help)
    }
}

struct PanelHint: View {
    let text: String
    var warn = false
    init(_ text: String, warn: Bool = false) { self.text = text; self.warn = warn }
    var body: some View {
        Text(text).font(.system(size: 11)).foregroundStyle(warn ? Theme.warn : Theme.dim).fixedSize(horizontal: false, vertical: true)
    }
}

/// A folder, with the button that changes it.
private struct FolderRow: View {
    let title: String
    let url: URL?
    let placeholder: String
    let choose: @MainActor (URL) -> Void
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.system(size: 11.5)).foregroundStyle(Theme.dim).frame(width: 46, alignment: .leading)
            Button { chooseFolder(title == "Folder" ? "Import To" : "Second Copy", then: choose) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "folder").font(.system(size: 11))
                    Text(url.map { $0.lastPathComponent } ?? placeholder).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(url == nil ? Theme.accent : Theme.paper)
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.07)))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(url?.path ?? "Choose a folder")
        }
    }
}

/// The Archive the import's folders join (required): one that's there, or a new one, pre-named after the card or
/// the folder and the day. Under it, a Box or a Roll the photographs also go in, if wanted.
private struct ArchiveChooser: View {
    let model: EditorModel
    @Bindable var session: ImportSession
    /// The name of the Box being made here, while its field is shown.
    @State private var newBox: String?

    var body: some View {
        let store = model.lab.store
        let chosen = session.chosenArchive
        let typed = session.options.archive.trimmingCharacters(in: .whitespaces)
        let isNew = chosen == nil && !typed.isEmpty
        let suggested = session.suggestedArchiveName
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("Archive").font(.system(size: 11.5)).foregroundStyle(Theme.dim).frame(width: 46, alignment: .leading)
                Menu {
                    Button("New Archive “\(suggested)”") { session.chooseNewArchive(named: suggested) }
                    if !store.archives.isEmpty {
                        Divider()
                        ForEach(recent(store)) { archive in Button(archive.name) { session.choose(archive: archive) } }
                    }
                } label: {
                    PanelRowLabel(symbol: "archivebox", text: chosen?.name ?? (isNew ? typed : "Choose an Archive…"), placeholder: chosen == nil && !isNew,
                                  trailing: isNew ? "NEW" : nil)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .help(chosen.map { "The folders join “\($0.name)”, as they are on the disk." }
                      ?? (isNew ? "A new Archive, made when the import starts." : "The Archive the import joins"))
            }
            if isNew {
                PanelField("Name of the new Archive", text: Binding(get: { session.options.archive }, set: { session.chooseNewArchive(named: $0) }))
            }

            HStack(spacing: 8) {
                Text("Also in").font(.system(size: 11.5)).foregroundStyle(Theme.dim).frame(width: 46, alignment: .leading)
                Menu {
                    Button("No Box") { setHolder(nil); newBox = nil }
                    Button("New Box…") { newBox = store.uniqueBoxName("New Box") }
                    if !store.boxes.isEmpty { Divider() }
                    ImportBoxItems(boxes: store.boxes, choose: { setHolder($0); newBox = nil })
                } label: {
                    PanelRowLabel(symbol: session.chosenHolder.map { if case .roll = $0 { "film" } else { "shippingbox" } } ?? "shippingbox",
                                  text: session.chosenHolder.flatMap(store.name(of:)) ?? "No Box", placeholder: session.chosenHolder == nil, quiet: true)
                }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
                .disabled(!store.isOpen)
                .help("Also put the photographs in a Box or a Roll")
            }
            if let name = newBox {
                // The Box is made here and now (one undo step, as in the sidebar), and chosen.
                HStack(spacing: 6) {
                    PanelField("Name of the new Box", text: Binding(get: { name }, set: { newBox = $0 }))
                        .onSubmit(makeBox)
                    Button("Make") { makeBox() }.buttonStyle(QPillButtonStyle())
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button { newBox = nil } label: { Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(Theme.dim) }
                        .buttonStyle(.plain).help("Make no Box")
                }
                .padding(.leading, 54)
            }
        }
    }

    private func makeBox() {
        guard let name = newBox?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
        let lab = model.lab
        var made: LabBox?
        lab.undoable("New Box") {
            made = lab.store.createBox(named: name)
            return made != nil
        }
        if let made { setHolder(.box(made.id)) }
        newBox = nil
    }

    private func setHolder(_ holder: Holder?) {
        switch holder {
        case .box(let id): session.options.boxID = id; session.options.rollID = nil
        case .roll(let id, let box): session.options.boxID = box; session.options.rollID = id
        case nil: session.options.boxID = nil; session.options.rollID = nil
        }
    }

    /// The Archives most recently added to first.
    private func recent(_ store: CatalogStore) -> [Archive] {
        store.archives.sorted { ($0.folders.map(\.addedAt).max() ?? $0.createdAt) > ($1.folders.map(\.addedAt).max() ?? $1.createdAt) }
    }
}

/// The Boxes as nested menus: each Box itself, its Rolls (not the Smart ones: rules fill them), the Boxes inside.
private struct ImportBoxItems: View {
    let boxes: [LabBox]
    let choose: (Holder?) -> Void

    var body: some View {
        ForEach(boxes) { box in
            let rolls = box.rolls.filter { !$0.isSmart }
            if rolls.isEmpty && box.boxes.isEmpty {
                Button(box.name) { choose(.box(box.id)) }
            } else {
                Menu(box.name) {
                    Button("In “\(box.name)” Itself") { choose(.box(box.id)) }
                    Divider()
                    ForEach(rolls) { roll in Button(roll.name) { choose(.roll(roll.id, box: box.id)) } }
                    AnyView(ImportBoxItems(boxes: box.boxes, choose: choose))
                }
            }
        }
    }
}

/// What a menu row of the panel shows: a symbol, its text, and a short word at the end.
private struct PanelRowLabel: View {
    let symbol: String
    let text: String
    var placeholder = false
    var trailing: String? = nil
    var quiet = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 11))
            Text(text).font(.system(size: 12)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing).font(.system(size: 8.5, weight: .bold)).tracking(0.5).foregroundStyle(Theme.dim)
            }
            Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim)
        }
        .foregroundStyle(placeholder ? (quiet ? Theme.dim : Theme.accent) : Theme.paper)
        .padding(.horizontal, 8).frame(height: 26)
        .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.07)))
        .contentShape(Rectangle())
    }
}

/// A list of choices, one line each: a red dot for the one chosen, its name, and an example of what it makes.
private struct ChoiceList<T: Hashable>: View {
    let choices: [(value: T, title: String, example: String)]
    @Binding var selection: T

    var body: some View {
        VStack(spacing: 1) {
            ForEach(Array(choices.enumerated()), id: \.offset) { _, choice in
                let on = choice.value == selection
                Button { selection = choice.value } label: {
                    HStack(spacing: 8) {
                        ZStack {
                            Circle().strokeBorder(on ? Theme.accent : Color.white.opacity(0.28), lineWidth: 1.2)
                            if on { Circle().fill(Theme.accent).padding(3) }
                        }
                        .frame(width: 12, height: 12)
                        Text(choice.title).font(.system(size: 12)).foregroundStyle(on ? Theme.paper : Color(white: 0.8))
                        Spacer(minLength: 6)
                        Text(choice.example).font(Theme.value(10.5)).foregroundStyle(on ? Theme.label : Theme.dim).lineLimit(1)
                    }
                    .padding(.horizontal, 8).frame(height: 24)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(on ? Color.white.opacity(0.07) : .clear))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

/// One's own template: the text, small buttons that put a tag where the cursor is, and a line when a tag is unknown.
private struct TemplateEditor: View {
    @Binding var template: String
    let files: Bool
    let placeholder: String
    @State private var handle = TemplateFieldHandle()

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            TemplateField(text: $template, placeholder: placeholder, handle: handle)
                .padding(.horizontal, 8).frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.07)))
            FlowLayout(spacing: 4) {
                ForEach(ImportTemplate.tags(forFiles: files), id: \.token) { tag in
                    Button { handle.insert(tag.token, into: $template) } label: {
                        Text(tag.title).font(.system(size: 10.5, weight: .medium)).foregroundStyle(Theme.label)
                            .padding(.horizontal, 7).frame(height: 18)
                            .background(Capsule().fill(Color.white.opacity(0.09)))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Puts \(tag.token) where the cursor is")
                }
            }
            if let problem = ImportTemplate.problem(template, folders: !files) { PanelHint(problem, warn: true) }
        }
    }
}

/// The text field of a template, which keeps where its cursor was so a tag button can insert there.
@MainActor final class TemplateFieldHandle {
    weak var field: NSTextField?
    /// The selection when the field last changed or lost the keyboard.
    var range: NSRange?

    func insert(_ token: String, into text: Binding<String>) {
        let editor = field?.currentEditor() as? NSTextView
        let at = editor?.selectedRange() ?? range ?? NSRange(location: (text.wrappedValue as NSString).length, length: 0)
        let (new, caret) = ImportTemplate.insert(token, into: text.wrappedValue, at: at)
        text.wrappedValue = new
        field?.stringValue = new
        range = NSRange(location: caret, length: 0)
        // The keyboard back in the field, the cursor after the tag, to go on typing.
        if let field, field.window?.makeFirstResponder(field) == true, let editor = field.currentEditor() {
            editor.selectedRange = NSRange(location: caret, length: 0)
        }
    }
}

private struct TemplateField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    let handle: TemplateFieldHandle

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField(string: text)
        field.isBordered = false; field.drawsBackground = false; field.focusRingType = .none
        field.font = .monospacedSystemFont(ofSize: 11.5, weight: .regular)
        field.textColor = Theme.NS.paper
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.foregroundColor: Theme.NS.quiet, .font: NSFont.systemFont(ofSize: 11.5)])
        field.cell?.lineBreakMode = .byTruncatingTail
        field.delegate = context.coordinator
        handle.field = field
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        context.coordinator.parent = self
        handle.field = field
        if field.stringValue != text, field.currentEditor() == nil { field.stringValue = text }
    }

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: TemplateField
        init(parent: TemplateField) { self.parent = parent }
        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.text = field.stringValue
            parent.handle.range = (field.currentEditor() as? NSTextView)?.selectedRange()
        }
        func controlTextDidEndEditing(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            parent.handle.range = (field.currentEditor() as? NSTextView)?.selectedRange() ?? parent.handle.range
            parent.text = field.stringValue
        }
    }
}

/// The folders the import will make or fill, with how many photographs each takes: seen before anything is written.
private struct PlanTree: View {
    let session: ImportSession
    var body: some View {
        let plan = session.plan
        if !plan.folders.isEmpty {
            VStack(alignment: .leading, spacing: 3) {
                ForEach(plan.folders.prefix(40)) { folder in
                    HStack(spacing: 6) {
                        Image(systemName: folder.isNew ? "folder.badge.plus" : "folder").font(.system(size: 10.5)).foregroundStyle(folder.isNew ? Theme.paper : Theme.dim)
                        Text(folder.path.isEmpty ? (session.options.destination?.lastPathComponent ?? "") : folder.path).font(Theme.value(11)).foregroundStyle(Theme.paper)
                            .lineLimit(1).truncationMode(.head)
                        Spacer(minLength: 4)
                        Text("\(folder.count)").font(Theme.value(11)).foregroundStyle(Theme.dim)
                        Text(LabNumbers.size(folder.bytes)).font(Theme.value(10.5)).foregroundStyle(Theme.faint)
                            .frame(width: 62, alignment: .trailing)
                    }
                    .help(folder.isNew ? "A new folder" : "This folder is already there")
                }
                if plan.folders.count > 40 { Text("and \(plan.folders.count - 40) more folders").font(.system(size: 10.5)).foregroundStyle(Theme.dim) }
                let renamed = plan.frames.filter(\.renamed).count
                if renamed > 0 { PanelHint("\(renamed) \(renamed == 1 ? "name is" : "names are") taken there: numbered, nothing is written over.", warn: true) }
                let undated = session.includedFrames.filter { $0.time == nil }.count, fromFile = session.includedFrames.filter(\.dateFromFile).count
                if undated > 0 { PanelHint("\(undated) without any date: filed under “Undated”.", warn: true) }
                if fromFile > 0 { PanelHint("\(fromFile) say no date themselves: filed by their file’s date.") }
            }
            .padding(8)
            .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black.opacity(0.25)))
        }
    }
}

/// The recipe the photographs are developed with once they're imported: for all that's checked, or for the selection.
/// Under it, the film for those without a recipe, and Auto Exposure and Auto WB for every photograph the
/// import develops. Nothing ticked and no film chosen, the photographs arrive undeveloped, as shot.
private struct RecipeChooser: View {
    let model: EditorModel

    var body: some View {
        @Bindable var session = model.lab.importer
        let favourites = Set(model.listedPresets.filter(model.lab.isFavourite(recipe:)).map(\.name))
        let presets = model.listedPresets.sorted { (favourites.contains($0.name) ? 0 : 1, $0.name.lowercased()) < (favourites.contains($1.name) ? 0 : 1, $1.name.lowercased()) }
        let inUse = session.recipesInUse
        let checked = session.developedFrames.count
        let withRecipe = inUse.values.reduce(0, +)
        if !session.finishedFrames.isEmpty { ImportTreatRow(session: session) }
        if session.onlyScans {
            EmptyView()
        } else if presets.isEmpty {
            PanelHint("No recipes yet.")
                .help("Save a development as a recipe in Recipes, and it can be given to photographs as they’re imported.")
        } else {
            recipeRow(presets: presets, favourites: favourites, inUse: inUse, checked: checked, withRecipe: withRecipe)
            if !inUse.isEmpty {
                // Several recipes on the checked frames: which, and on how many.
                if inUse.count > 1 || withRecipe < checked {
                    ForEach(inUse.keys.sorted(), id: \.self) { name in
                        HStack(spacing: 6) {
                            Image(systemName: "flask").font(.system(size: 10.5)).foregroundStyle(Theme.accent)
                            Text(name).font(.system(size: 12)).foregroundStyle(Theme.paper).lineLimit(1)
                            Spacer(minLength: 4)
                            Text("\(inUse[name] ?? 0)").font(Theme.value(11)).foregroundStyle(Theme.dim)
                        }
                        .padding(.leading, 54)
                    }
                }
                // The recipes' Develop settings, as wherever a recipe is applied (remembered).
                VStack(alignment: .leading, spacing: 5) {
                    Text("Also apply from Develop").font(.system(size: 11.5)).foregroundStyle(Color(white: 0.8))
                    RecipePartChips(model: model)
                }
            }
        }
        let allHaveRecipes = checked > 0 && withRecipe >= checked
        // A recipe that applies its white balance or brightness leaves no room for the auto ones.
        let recipeExposure = allHaveRecipes && model.recipeApplyGroups.contains(.brightness)
        let recipeBalance = allHaveRecipes && model.recipeApplyGroups.contains(.whiteBalance)
        // A lab's scans take no film and no meter: their rows are away with the recipe's.
        if !session.onlyScans {
        ImportFilmRow(model: model, session: session, allHaveRecipes: allHaveRecipes)
        HStack(spacing: 14) {
            PanelToggle("Auto Exposure", isOn: Binding(get: { !recipeExposure && session.options.autoExposure == true },
                                                       set: { session.options.autoExposure = $0 ? true : nil }),
                        help: recipeExposure ? "The recipe’s brightness is applied." : "Automatic exposure for each photograph.")
                .disabled(recipeExposure)
            PanelToggle("Auto WB", isOn: Binding(get: { !recipeBalance && session.options.balanceEach },
                                                 set: { session.options.balanceEach = $0 }),
                        help: recipeBalance ? "The recipe’s white balance is applied." : "Auto white balance for each RAW.")
                .disabled(recipeBalance)
            Spacer(minLength: 0)
        }
        }
    }

    /// One menu, as the film's: the recipe every checked frame is developed with. The frames selected can be given
    /// another one from the same menu, at its end.
    private func recipeRow(presets: [PresetFile], favourites: Set<String>, inUse: [String: Int], checked: Int, withRecipe: Int) -> some View {
        let session = model.lab.importer
        let all = session.developedFrames.map(\.id)
        let selection = session.targets.filter { session.marks(for: $0).scan == nil }
        let one = inUse.count == 1 && withRecipe == checked ? inUse.keys.first : nil
        let text = one ?? (withRecipe == 0 ? "None" : "Mixed")
        return HStack(spacing: 8) {
            Text("Recipe").font(.system(size: 11.5)).foregroundStyle(Theme.dim).frame(width: 46, alignment: .leading)
            Menu {
                Button("None") { session.assign(recipe: nil, to: all) }
                Divider()
                recipeItems(presets: presets, favourites: favourites) { session.assign(recipe: $0, to: all) }
                if !selection.isEmpty && selection.count < checked {
                    Divider()
                    Menu(selection.count == 1 ? "Only the Selected Frame" : "Only the \(selection.count) Selected Frames") {
                        Button("None") { session.assign(recipe: nil, to: selection) }
                        Divider()
                        recipeItems(presets: presets, favourites: favourites) { session.assign(recipe: $0, to: selection) }
                    }
                }
            } label: {
                PanelRowLabel(symbol: "flask", text: text, placeholder: withRecipe == 0, quiet: true)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .disabled(checked == 0)
            .help(withRecipe == 0 ? "The recipe for the checked photographs. None: they arrive as shot, and those already developed keep their development."
                                  : "The recipe for the checked photographs; the Loupe shows a frame with it. The end of the menu sets one for the selected frames.")
        }
    }

    @ViewBuilder private func recipeItems(presets: [PresetFile], favourites: Set<String>, assign: @escaping (String?) -> Void) -> some View {
        ForEach(presets) { preset in
            Button { assign(preset.name) } label: {
                if favourites.contains(preset.name) { Label(preset.name, systemImage: "star.fill") } else { Text(preset.name) }
            }
        }
    }
}

/// What the finished pictures of the source are, a TIFF or a JPEG saying nothing of it: photographs to develop on a
/// film, or a lab's scans, retouched only. The lab sorts them by itself; one menu changes them all, or the selected
/// frames alone, as the recipe's. When the source holds several kinds, each says how many it has.
private struct ImportTreatRow: View {
    let session: ImportSession

    var body: some View {
        let all = session.finishedFrames.map(\.id)
        let selection = session.targets.filter(ScanKind.suits)
        let kind = session.treatment(of: all)
        HStack(spacing: 8) {
            Text("Treat as").font(.system(size: 11.5)).foregroundStyle(Theme.dim).lineLimit(1).fixedSize().frame(width: 46, alignment: .leading)
            Menu {
                TreatAsItems(session: session, ids: all)
                if !selection.isEmpty && selection.count < all.count {
                    Divider()
                    Menu(selection.count == 1 ? "Only the Selected Frame" : "Only the \(selection.count) Selected Frames") { TreatAsItems(session: session, ids: selection) }
                }
            } label: {
                PanelRowLabel(symbol: "photo", text: kind.map { $0.title + (all.count == 1 ? "" : "s") } ?? "Mixed", placeholder: false, quiet: true)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .help("What the TIFF and JPEG files are. A photograph is developed on film, with every setting. A lab scan is finished already: it’s retouched only.")
        }
        let groups = Self.groups(session)
        if groups.count > 1 {
            ForEach(groups, id: \.title) { group in
                HStack(spacing: 6) {
                    Text(group.title).font(.system(size: 12)).foregroundStyle(Theme.paper).lineLimit(1)
                    Spacer(minLength: 4)
                    Text("\(group.does) · \(group.count)").font(Theme.value(11)).foregroundStyle(Theme.dim)
                }
                .padding(.leading, 54)
            }
        }
    }

    private static func groups(_ session: ImportSession) -> [(title: String, does: String, count: Int)] {
        let finished = session.finishedFrames.map { session.marks(for: $0.id).scan ?? .off }
        let kinds = ScanKind.allCases.map { kind in (title: kind.title + "s", does: kind == .off ? "Film" : "Retouch", count: finished.filter { $0 == kind }.count) }
        return ([(title: "RAWs", does: "Film", count: session.includedFrames.count - finished.count)] + kinds).filter { $0.count > 0 }
    }
}

/// The three answers of Treat As, for `ids`.
struct TreatAsItems: View {
    let session: ImportSession
    let ids: [URL]

    var body: some View {
        let current = session.treatment(of: ids)
        ForEach(ScanKind.allCases, id: \.self) { kind in
            Button { session.treat(ids, as: kind) } label: {
                if current == kind { Label(kind.choice, systemImage: "checkmark") } else { Text(kind.choice) }
            }
        }
    }
}

/// The film stock the photographs without a recipe are developed on, grouped as everywhere films are
/// chosen. Its first line is the film new photographs open with (Settings › Photographs), which leaves them as
/// they are; a recipe's own film wins over it.
private struct ImportFilmRow: View {
    let model: EditorModel
    @Bindable var session: ImportSession
    let allHaveRecipes: Bool

    var body: some View {
        let chosen = session.options.developFilm.flatMap { id in model.films.first { $0.id == id } }
        let standard = model.films.first { $0.id == model.newPhotoFilm }?.name ?? model.newPhotoFilm
        HStack(spacing: 8) {
            Text("Film").font(.system(size: 11.5)).foregroundStyle(Theme.dim).frame(width: 46, alignment: .leading)
            Menu {
                Button("Default · \(standard)") { session.options.developFilm = nil }
                Divider()
                ForEach(StockGroup.films(model.listedFilms(keeping: [session.options.developFilm].compactMap { $0 }), papers: model.papers)) { group in
                    Section(group.title) {
                        ForEach(group.stocks) { stock in Button(stock.name) { session.options.developFilm = stock.id } }
                    }
                }
            } label: {
                PanelRowLabel(symbol: "film", text: chosen?.name ?? standard, placeholder: chosen == nil, trailing: chosen == nil ? "DEFAULT" : nil, quiet: true)
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
            .disabled(model.films.isEmpty || allHaveRecipes)
            .opacity(allHaveRecipes ? 0.45 : 1)
            .help(allHaveRecipes ? "Every checked frame has a recipe, with its own film."
                                 : "The film for photographs without a recipe.")
        }
    }
}

/// The counter's first question: copy the photographs to this Mac, move them, or leave them where they are. One
/// segmented choice, what each does in its tooltip; the rest of the panel follows from it.
struct ImportModeChoice: View {
    @Bindable var session: ImportSession
    let card: Bool

    var body: some View {
        let mode = session.options.mode
        VStack(alignment: .leading, spacing: 8) {
            QSegmented(options: card ? [(ImportMode.copy, ImportMode.copy.short,
                                         session.source?.kind == .phone ? "An iPhone’s photographs are copied, and checked."
                                             : "A card’s photographs are copied. Format the card in the camera afterwards.")]
                                     : ImportMode.allCases.map { ($0, $0.short, $0.help) },
                       selection: $session.options.mode)
            // Move takes the originals away: that is said in sight.
            if mode == .move && !card { PanelHint(mode.help, warn: true) }
            if session.source?.kind == .phone {
                // QLab deletes them itself, once the Mac's copies are checked (docs/q-formats.md).
                Toggle("Delete from the iPhone after import", isOn: Binding(get: { session.phones.deleteAfterImport },
                                                                         set: { session.phones.deleteAfterImport = $0 }))
                    .toggleStyle(.checkbox).font(.system(size: 12))
                    .help("Once each copy is checked, QLab deletes the photograph from the iPhone.")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
