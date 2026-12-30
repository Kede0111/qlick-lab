// Qlick Lab — GPL-3.0-only.
#if DEBUG
import AppKit

/// A development aid: drives the lab from a named pipe, so its rooms and gestures can be exercised and captured
/// without the mouse, the keyboard or the front of the screen (`scripts/drive.sh`). In development builds only, and off
/// unless the `QLICK_AUTOMATION` environment variable names the pipe.
///
/// One command a line, e.g. `room contactSheet`, `click 4`, `drag 6 11 alt`, `sheet style=compact`, `winid /tmp/id`.
@MainActor final class LabAutomation {
    static var shared: LabAutomation?
    static var pipe: String? { ProcessInfo.processInfo.environment["QLICK_AUTOMATION"] }
    /// The window is kept off screen and never comes to the front.
    static var offscreen: Bool { ProcessInfo.processInfo.environment["QLICK_OFFSCREEN"] == "1" }

    private let model: EditorModel
    private weak var window: NSWindow?
    private var source: DispatchSourceRead?
    private var pending = Data()

    static func start(model: EditorModel, window: NSWindow?) {
        guard let pipe, shared == nil else { return }
        let automation = LabAutomation(model: model, window: window)
        guard automation.listen(pipe) else { return }
        shared = automation
    }

    private init(model: EditorModel, window: NSWindow?) {
        self.model = model
        self.window = window
    }

    private func listen(_ path: String) -> Bool {
        if !FileManager.default.fileExists(atPath: path) { mkfifo(path, 0o600) }
        let descriptor = open(path, O_RDWR | O_NONBLOCK)
        guard descriptor >= 0 else { return false }
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .main)
        source.setEventHandler { [weak self] in
            var buffer = [UInt8](repeating: 0, count: 4096)
            let count = read(descriptor, &buffer, buffer.count)
            guard count > 0 else { return }
            MainActor.assumeIsolated { self?.received(Data(buffer[0..<count])) }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        return true
    }

    private func received(_ data: Data) {
        pending.append(data)
        while let newline = pending.firstIndex(of: 10) {
            let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self).trimmingCharacters(in: .whitespaces)
            pending.removeSubrange(pending.startIndex...newline)
            if !line.isEmpty { run(line) }
        }
    }

    private var lab: LabState { model.lab }
    private var sheet: ContactSheetView? { lab.sheetView }

    /// A Box by its names from the top.
    private func box(_ names: [String]) -> LabBox? {
        guard let first = names.first, var box = lab.store.boxes.first(where: { $0.name == first }) else { return nil }
        for name in names.dropFirst() {
            guard let inner = box.boxes.first(where: { $0.name == name }) else { return nil }
            box = inner
        }
        return box
    }

    /// What `drop` drags: `sel`, `box:<path>`, `roll:<box path>|<roll>`, `archive:<name>`, `folder:<path>`, `finder`.
    private func dragItem(_ text: String) -> LabDragItem? {
        if text == "sel" { return .photos(lab.selectionTargets, from: lab.openHolder) }
        if text == "finder" { return .finder }
        switch sidebarTarget(text) {
        case .box(let id)?: return .box(id)
        case .roll(let id, let box)?: return .roll(id, box: box)
        case .archive(let id)?: return .archive(id)
        case .folder(let path, let archive)?: return .folder(path, archive: archive)
        case .archives?, .boxes?, nil: return nil
        }
    }

    private func sidebarTarget(_ text: String) -> SidebarTarget? {
        // The Archives' and the Boxes' headings, as drop targets.
        if text == "archives" { return .archives }
        if text == "boxes" { return .boxes }
        let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        let path = parts[1].split(separator: "|").map(String.init)
        switch parts[0] {
        case "box": return box(path).map { .box($0.id) }
        case "roll":
            guard path.count > 1, let box = box(Array(path.dropLast())), let roll = box.rolls.first(where: { $0.name == path.last! }) else { return nil }
            return .roll(roll.id, box: box.id)
        case "archive": return lab.store.archive(named: parts[1]).map { .archive($0.id) }
        case "folder":
            let folder = URL(fileURLWithPath: parts[1], isDirectory: true).labStandardized.path
            return lab.store.place(of: folder).map { .folder(folder, archive: $0.archive.id) }
        default: return nil
        }
    }

    private func run(_ line: String) {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        let command = parts[0], rest = parts.count > 1 ? parts[1] : ""
        let words = rest.split(separator: " ").map(String.init)
        func modifiers(_ words: [String]) -> NSEvent.ModifierFlags {
            var flags: NSEvent.ModifierFlags = []
            if words.contains("alt") { flags.insert(.option) }
            if words.contains("cmd") { flags.insert(.command) }
            if words.contains("shift") { flags.insert(.shift) }
            return flags
        }
        switch command {
        case "room": if let room = Workspace(rawValue: rest) { lab.show(room) }
        // part <library|lab|print>: a press on the title band's selector, sent through the window as the mouse would.
        case "part":
            guard let part = LabPart(rawValue: rest), let window, let selector = (window.contentViewController as? LabShellController)?.editorBand?.selector,
                  let point = selector.centre(of: part) else { break }
            if let event = NSEvent.mouseEvent(with: .leftMouseDown, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(event) }
        case "togglesheet": lab.toggleSheet()
        // stripclick <index> [cmd|shift]: what a click on the film strip's frame does (`model.click`), modifiers given.
        case "stripclick":
            guard let index = words.first.flatMap(Int.init), model.shownPhotos.indices.contains(index) else { break }
            model.click(model.shownPhotos[index].url, command: words.contains("cmd"), shift: words.contains("shift"))
        // clickmod <cmd|shift|alt…> <x> <y>: a click with modifiers, through the window.
        case "clickmod":
            guard words.count == 3, let x = Double(words[1]), let y = Double(words[2]), let window else { break }
            let flags = modifiers(words[0].split(separator: "+").map(String.init))
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(event) }
            }
        // dragfrom <x> <y>: the mouse goes down there and moves 40 pt away, through the window, as a drag would start;
        // `state` then says what the lab is dragging (`dragging=`). The drop itself needs the window server.
        case "dragfrom":
            guard words.count == 2, let x = Double(words[0]), let y = Double(words[1]), let window else { break }
            lab.dragging = nil
            var events: [NSEvent] = []
            if let down = NSEvent.mouseEvent(with: .leftMouseDown, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                             windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { events.append(down) }
            for step in 1...8 {
                if let drag = NSEvent.mouseEvent(with: .leftMouseDragged, location: CGPoint(x: x + Double(step) * 5, y: y - Double(step) * 2),
                                                 modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { events.append(drag) }
            }
            for event in events { window.sendEvent(event) }
        case "strip": if (rest == "off") == model.filmstripOpen { model.toggleFilmstrip() }
        // gamut on|off, outspace <name>, proof on|off: Print's colour.
        case "gamut": lab.showGamut = rest != "off"
        case "outspace": model.choosePreviewSpace(rest)
        case "proof": model.proofing = rest != "off"
        // crumb <index>: a click on a word of the window's title, sent through the window as the mouse would.
        case "crumb":
            guard let index = Int(rest), let window, let band = (window.contentViewController as? LabShellController)?.editorBand,
                  let point = band.centre(ofCrumb: index) else { break }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(event) }
            }
        // clickat <x> <y>: a click at a point of the window (from its bottom left), or of the sheet over it, through that window.
        case "clickat":
            guard words.count == 2, let x = Double(words[0]), let y = Double(words[1]), let window = window?.attachedSheet ?? window else { break }
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                if let event = NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: y), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                  windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(event) }
            }
        // archive new <name> | open <name> | rename <name>|<new name> | addfolder <name>|<folder path>
        case "archive":
            let name = words.dropFirst().joined(separator: " ")
            switch words.first {
            case "new": lab.store.create(named: name)
            case "addfolder":
                let fields = name.split(separator: "|").map(String.init)
                if fields.count == 2, let archive = lab.store.archive(named: fields[0]) {
                    lab.store.addFolders([URL(fileURLWithPath: fields[1], isDirectory: true)], to: archive.id)
                }
            case "removefolder":
                // archive removefolder <archive>|<folder path>: Remove the Folder from the Archive, as its menu does.
                let fields = name.split(separator: "|").map(String.init)
                if fields.count == 2, let archive = lab.store.archive(named: fields[0]),
                   let entry = archive.folders.first(where: { $0.folder == URL(fileURLWithPath: fields[1], isDirectory: true).labStandardized.path }) {
                    lab.removeFolder(entry, from: archive.id)
                }
            case "open": if let archive = lab.store.archive(named: name) { lab.open(.archive(archive.id)) }
            case "rename":
                let fields = name.split(separator: "|").map(String.init)
                if fields.count == 2, let archive = lab.store.archive(named: fields[0]) { lab.store.rename(archive.id, to: fields[1]) }
            default: break
            }
        // box new <path> | add <path> | open <path> | remove | delete <path> | rename <path>|<new name> | ask <path>:
        // a Box by the names from the top, separated by `|` (`Spain|Madrid`); add puts the sheet's selected frames in it.
        case "box":
            let path = words.dropFirst().joined(separator: " ").split(separator: "|").map(String.init)
            switch words.first {
            case "new": lab.store.createBox(named: path.last ?? "", in: path.count > 1 ? box(Array(path.dropLast()))?.id : nil)
            case "add": if let box = box(path) { lab.add(lab.selectionTargets, to: .box(box.id)) }
            case "open": if let box = box(path) { lab.open(.box(box.id)) }
            case "remove": lab.removeFromOpenHolder(lab.selectionTargets)
            case "delete": if let box = box(path) { lab.store.deleteBox(box.id) }
            case "rename": if path.count > 1, let box = box(Array(path.dropLast())) { lab.store.renameBox(box.id, to: path.last!) }
            case "ask": lab.newBox(in: box(path)?.id, with: lab.selectionTargets)
            default: break
            }
        // boxroll new <box path>|<roll> | add … | open …: a Roll of a Box.
        case "boxroll":
            let path = words.dropFirst().joined(separator: " ").split(separator: "|").map(String.init)
            guard path.count > 1, let box = box(Array(path.dropLast())) else { break }
            let roll = box.rolls.first { $0.name == path.last! }
            switch words.first {
            case "new": lab.store.createRoll(named: path.last!, in: box.id)
            case "add": if let roll { lab.add(lab.selectionTargets, to: .roll(roll.id, box: box.id)) }
            case "open": if let roll { lab.open(.roll(roll.id, box: box.id)) }
            default: break
            }
        // folder <path>: a folder of an Archive, with those under it, as a click in the sidebar opens it.
        case "folder":
            let path = URL(fileURLWithPath: rest, isDirectory: true).labStandardized.path
            if let place = lab.store.place(of: path) { lab.open(.folder(path, archive: place.archive.id)) }
        // unfold archive <name> | folder <path> | box <path>: a row of the sidebar.
        // locatefolder <path>: Locate Folder… on that Folder of its Archive, as from its menu.
        case "locatefolder":
            if let place = lab.store.place(of: rest) { lab.locateFolderPanel(place.entry.folder, archive: place.archive.id) }
        case "unfold":
            let argument = words.dropFirst().joined(separator: " ")
            switch words.first {
            case "archive": if let archive = lab.store.archive(named: argument) { lab.sidebarFold.unfold(.archive(archive.id)) }
            case "folder": lab.sidebarFold.unfold(.folder(URL(fileURLWithPath: argument, isDirectory: true).labStandardized.path))
            case "box": if let box = box(argument.split(separator: "|").map(String.init)) { lab.sidebarFold.unfold(.box(box.id)) }
            case "date": lab.sidebarFold.unfold(.date(argument))
            default: break
            }
        // Qlick Lab, R5. fixed all|lastimport|picks | day <2026-09-19>: the sidebar's fixed entries.
        case "fixed":
            switch rest {
            case "all": lab.open(.all)
            case "lastimport": lab.open(.lastImport)
            case "picks": lab.open(.picks)
            default: break
            }
        case "day": lab.open(.day(rest))
        // search <query>: the find bar's search; findfilter period|film|camera|lens|type <value|off>; savesmart: Save as Smart Roll….
        case "search": model.library.filter.search = rest
        case "findfilter":
            let value = words.dropFirst().joined(separator: " ")
            let set: String? = value == "off" || value.isEmpty ? nil : value
            switch words.first {
            case "period": model.library.filter.period = set
            case "film": model.library.filter.film = set
            case "camera": model.library.filter.camera = set
            case "lens": model.library.filter.lens = set
            case "type": model.library.filter.source = set
            default: break
            }
        case "savesmart": lab.saveFilterAsSmartRoll()
        // libsearch <query>: the library page's search. found <query>: its photographs on the sheet.
        case "libsearch": lab.libraryQuery = rest
        case "found": lab.openFound(rest)
        // smartroll new <box path>|<name>|<query> | ask [<box path>] | query <query> | edit <box path>|<roll> | open … | done | cancel
        case "smartroll":
            let fields = words.dropFirst().joined(separator: " ").split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            switch words.first {
            case "new":
                guard fields.count >= 3 else { break }
                let boxPath = fields.dropLast(2).flatMap { $0.split(separator: "/").map(String.init) }
                guard let box = box(boxPath) else { break }
                lab.store.createSmartRoll(named: fields[fields.count - 2], in: box.id, rules: PhotoQuery.parse(fields.last!, label: LabState.labelWord))
            case "ask": lab.newSmartRoll(in: fields.first.flatMap { $0.isEmpty ? nil : box($0.split(separator: "/").map(String.init))?.id })
            case "query":
                let query = words.dropFirst().joined(separator: " ")
                lab.newSmartRoll(rules: PhotoQuery.parse(query, label: LabState.labelWord), name: query)
            case "edit", "open":
                guard fields.count >= 2, let box = box(fields.dropLast().flatMap { $0.split(separator: "/").map(String.init) }),
                      let roll = box.rolls.first(where: { $0.name == fields.last! }) else { break }
                if words.first == "edit" { lab.editSmartRoll(roll.id, in: box.id) } else { lab.open(.roll(roll.id, box: box.id)) }
            case "done": if let draft = lab.smartRollDraft { lab.finishSmartRoll(draft) }
            case "cancel": lab.smartRollDraft = nil
            default: break
            }
        // rollsbyday archive:<name> | folder:<path> | box:<path>: New Rolls by Day.
        case "rollsbyday":
            switch sidebarTarget(rest) {
            case .archive(let id)?: lab.newRollsByDay(for: .archive(id))
            case .folder(let path, let archive)?: lab.newRollsByDay(for: .folder(path, archive: archive))
            case .box(let id)?: lab.newRollsByDay(for: .box(id))
            default: note("rollsbyday: \(rest)")
            }
        // indexinfo <file>: what the catalogue's index holds, for a check.
        case "indexinfo":
            let tree = lab.dateTree.years.map { "\($0.key) \($0.count): " + $0.children.map { "\($0.key)=\($0.count)" }.joined(separator: " ") }
            let lines = ["photos \(lab.catalog.order.count) ready \(lab.catalog.ready) building \(lab.catalog.building)",
                         "picks \(lab.picksCount ?? -1) lastimport \(lab.lastImportCount)"] + tree
                + lab.allRecords().prefix(5).map { "\($0.name) \($0.camera ?? "-") \($0.lens ?? "-") iso \($0.iso ?? 0) f \($0.aperture ?? 0) \($0.captured.map { "\($0)" } ?? "-") film \($0.filmLoaded) dev \($0.filmNames)" }
                + ["shown \(model.shownPhotos.count) of \(model.library.items.count)"]
            try? lines.joined(separator: "\n").write(toFile: rest.isEmpty ? "/tmp/qlick-index.txt" : rest, atomically: true, encoding: .utf8)
        // drop <what> ; <row> [; alt show at=0.2]: the drop the sidebar's delegate makes (`LabState.perform`), without
        // the mouse. <what>: sel (the photographs selected, from the Box or Roll open), box:<path>, roll:<box path>|<roll>,
        // archive:<name>, folder:<path>, finder. <row>: box:, roll:, archive:, folder:. `show` only shows the label and
        // the row lit or the line, as the drag would (for a capture); `end` takes them away.
        case "drop":
            let fields = rest.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            if fields.first == "end" { lab.sidebarDrop.end(); break }
            guard fields.count >= 2, let item = dragItem(fields[0]), let target = sidebarTarget(fields[1]) else { note("drop: \(rest)"); break }
            let options = fields.count > 2 ? fields[2].split(separator: " ").map(String.init) : []
            let fraction = options.first { $0.hasPrefix("at=") }.flatMap { Double($0.dropFirst(3)) } ?? 0.5
            let plan = lab.store.plan(item, onto: target, at: fraction, copying: options.contains("alt"))
            if options.contains("show") {
                lab.dragging = item
                if let row = lab.sidebarDrop.rows.first(where: { $0.target == target }) { lab.sidebarDrop.hover = .init(row: row, plan: plan) }
            } else if let plan {
                lab.perform(plan, finder: item == .finder ? options.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) } : [])
            }
        // editcopy / editpaste: Edit › Copy and Paste, through the responder chain as ⌘C and ⌘V go.
        // (From the window's first responder up: the window is off screen, never key.)
        case "editcopy": _ = (window?.firstResponder ?? window)?.tryToPerform(#selector(NSText.copy(_:)), with: nil)
        case "editpaste": _ = (window?.firstResponder ?? window)?.tryToPerform(#selector(NSText.paste(_:)), with: nil)
        // boxtree <file>: the Boxes and Rolls with their photographs' names, and the Archives in their order.
        case "boxtree":
            var lines = ["archives: " + lab.store.archives.map(\.name).joined(separator: ", ")]
            func walk(_ box: LabBox, _ indent: String) {
                lines.append(indent + "[" + box.name + "] " + box.frames.map { ($0 as NSString).lastPathComponent }.joined(separator: " "))
                for inner in box.boxes { walk(inner, indent + "  ") }
                for roll in box.rolls { lines.append(indent + "  (" + roll.name + ") " + roll.frames.map { ($0 as NSString).lastPathComponent }.joined(separator: " ")) }
            }
            for box in lab.store.boxes { walk(box, "") }
            lines.append("undo=\(window?.undoManager?.undoActionName ?? "-") redo=\(window?.undoManager?.redoActionName ?? "-") open=\(lab.trail.joined(separator: " > "))")
            try? lines.joined(separator: "\n").write(toFile: rest, atomically: true, encoding: .utf8)
        // dragimage <file>: the picture a drag of the selection carries, as a PNG.
        case "dragimage":
            let targets = lab.selectionTargets
            let image = targets.first.flatMap { sheet?.heldImage($0) }
            let picture = PhotoDragPreview.image(image, count: targets.count, scale: 2)
            if let tiff = picture.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: rest))
            }
        // sheetmenu <file>: the contact sheet's right-click menu on the current frame, written out.
        case "sheetmenu":
            guard let sheet, let current = model.selection.current else { break }
            try? Self.menuLines(SheetMenu(sheet: sheet, item: current).menu).joined(separator: "\n").write(toFile: rest, atomically: true, encoding: .utf8)
        // menubar <file>: the menu bar, written out as it stands.
        case "menubar":
            guard let bar = NSApp.mainMenu else { break }
            try? Self.menuLines(bar).joined(separator: "\n").write(toFile: rest, atomically: true, encoding: .utf8)
        // developmenu <file>: Develop's right-click menu on the photograph, written out.
        case "developmenu":
            guard let menu = lab.developCommands.menu(at: nil) else { break }
            try? Self.menuLines(menu).joined(separator: "\n").write(toFile: rest, atomically: true, encoding: .utf8)
        // showmenu develop|sheet [<drawer>] <file>: pops that right-click menu (or one of its drawers) on screen for a few
        // seconds and writes its window's number to <file>, for `screencapture -l`.
        case "showmenu":
            guard words.count >= 2, let file = words.last else { break }
            var menu: NSMenu?
            if words[0] == "develop" { menu = lab.developCommands.menu(at: nil) }
            else if let sheet, let current = model.selection.current { menu = SheetMenu(sheet: sheet, item: current).menu }
            let drawer = words.dropFirst().dropLast().joined(separator: " ")
            if !drawer.isEmpty { menu = menu?.items.first { $0.title == drawer }?.submenu }
            guard let menu, let screen = NSScreen.main else { break }
            // Timers in the common modes: they fire while the menu tracks the pointer.
            let note = Timer(timeInterval: 1, repeats: false) { _ in
                let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[CFString: Any]] ?? []
                let ids = windows.filter { ($0[kCGWindowOwnerPID] as? Int32) == getpid() && ($0[kCGWindowLayer] as? Int ?? 0) >= Int(CGWindowLevelForKey(.popUpMenuWindow)) }
                    .compactMap { $0[kCGWindowNumber] as? Int }
                try? ids.map(String.init).joined(separator: "\n").write(toFile: file, atomically: true, encoding: .utf8)
            }
            nonisolated(unsafe) let shown = menu
            let close = Timer(timeInterval: 4, repeats: false) { _ in MainActor.assumeIsolated { shown.cancelTracking() } }
            for timer in [note, close] { RunLoop.main.add(timer, forMode: .common) }
            menu.popUp(positioning: nil, at: NSPoint(x: screen.visibleFrame.minX + 80, y: screen.visibleFrame.maxY - 40), in: nil)
        case "back": lab.goBack()
        case "forward": lab.goForward()
        // import <what> …: the import room without the mouse.
        case "import":
            let session = lab.importer, argument = words.dropFirst().joined(separator: " ")
            switch words.first ?? "" {
            case "source": session.open(ImportVolumes.folder(URL(fileURLWithPath: argument, isDirectory: true)))
            case "dest": session.options.destination = URL(fileURLWithPath: argument, isDirectory: true)
            case "second": session.options.secondCopy = argument.isEmpty ? nil : URL(fileURLWithPath: argument, isDirectory: true)
            case "mode": if let mode = ImportMode(rawValue: argument) { session.options.mode = mode }
            case "folders": session.options.folders = argument
            case "rename": session.options.rename = argument
            case "project": session.options.archive = argument
            // import archive <name>|new: an Archive there by name, or the new one offered; box <Box › Roll>|none;
            // film|camera|notes <text>; label <colour|none>.
            case "archive":
                if argument == "new" { session.chooseNewArchive(named: session.suggestedArchiveName) }
                else if argument.isEmpty { session.choose(archive: nil) }
                else if let found = lab.store.archive(named: argument) { session.choose(archive: found) }
                else { session.chooseNewArchive(named: argument) }
            case "box":
                let store = lab.store
                var holder: Holder?
                for box in store.allBoxes {
                    if store.name(of: .box(box.id)) == argument { holder = .box(box.id) }
                    for roll in box.rolls where store.name(of: .roll(roll.id, box: box.id)) == argument { holder = .roll(roll.id, box: box.id) }
                }
                switch holder {
                case .box(let id): session.options.boxID = id; session.options.rollID = nil
                case .roll(let id, let box): session.options.boxID = box; session.options.rollID = id
                case nil: session.options.boxID = nil; session.options.rollID = nil
                }
            case "film": session.options.film = argument.isEmpty ? nil : argument
            case "camera": session.options.camera = argument.isEmpty ? nil : argument
            case "notes": session.options.notes = argument.isEmpty ? nil : argument
            case "label": session.toggle(label: ColorLabel(word: argument))
            case "keywords": session.options.keywords = argument
            case "card": if let card = session.cards.first(where: { argument.isEmpty || $0.name == argument }) { session.open(card) }
            // import phone [<udid>]: the first iPhone plugged in (or that one), as the room's source.
            case "phone": if let phone = session.phones.devices.first(where: { argument.isEmpty || $0.udid == argument }) { session.phones.open(phone, in: session) }
            case "skipdup": session.options.skipDuplicates = argument != "0"
            case "balance": session.options.balanceEach = argument != "0"
            // import autoexposure 1|0, import stock <film id> (empty: the default film): Import › Recipe's choices.
            case "autoexposure": session.options.autoExposure = argument != "0" ? true : nil
            case "stock": session.options.developFilm = argument.isEmpty ? nil : argument
            // import scan off|color|black_and_white: Treat As, for the frames selected or all.
            case "scan": if let kind = ScanKind(rawValue: argument) { session.treat(session.selected.isEmpty ? session.finishedFrames.map(\.id) : session.targets, as: kind) }
            case "panel": session.panelSection = argument
            case "verify": session.options.verify = argument != "0"
            case "eject": session.options.ejectAfter = argument != "0"
            case "view": if let view = ImportView(rawValue: argument) { session.view = view }
            case "filter": if let filter = ImportFilter(rawValue: argument) { session.filter = filter }
            // import type raw|jpeg|…|all: the grid shows that kind alone; import only raw|jpeg|…|all checks it alone.
            case "type": session.fileType = ImportFileType(rawValue: argument)
            case "only": session.importOnly(ImportFileType(rawValue: argument))
            case "style": if let style = ImportProgressStyle(rawValue: argument) { session.progressStyle = style }
            case "click": if let index = Int(argument), session.shown.indices.contains(index) { session.click(session.shown[index].id, command: words.contains("cmd"), shift: words.contains("shift")) }
            case "select": if words.count == 3, let from = Int(words[1]), let to = Int(words[2]), session.shown.indices.contains(from), session.shown.indices.contains(to) {
                session.click(session.shown[from].id); session.click(session.shown[to].id, shift: true)
            }
            case "pick": session.toggle(flag: "pick")
            case "reject": session.toggle(flag: "reject")
            case "rate": session.rate(Int(argument) ?? 0)
            case "rotate": session.rotate(by: Int(argument) ?? 1)
            case "toggle": session.toggleIncluded()
            case "recipe": session.assign(recipe: argument.isEmpty ? nil : argument, to: session.selected.isEmpty && session.current == nil ? session.includedFrames.map(\.id) : nil)
            case "recipeall": session.assign(recipe: argument.isEmpty ? nil : argument, to: session.includedFrames.map(\.id))
            case "save": session.saveProfile(named: argument)
            case "start": session.start()
            case "stop": session.stop()
            case "pause": session.togglePause()
            case "resume": session.resume()
            case "open": session.openImported()
            case "done": session.dismissRun()
            // import recipes read|bring|send|both|delete <name>, and import recipes state <file>: the Recipes room's
            // iPhone section without the mouse (delete without asking).
            case "recipes":
                let recipes = session.phones.recipes, what = words.dropFirst().first ?? "", name = words.dropFirst(2).joined(separator: " ")
                let row = recipes.rows.first { $0.name == name || $0.mac?.name == name }
                switch what {
                case "read": recipes.refresh(session.phones.devices.first, model: model)
                case "bring": if let row { recipes.bringToMac(row, model: model) }
                case "send": if let row { recipes.sendToPhone(row, model: model) }
                case "both": if let row { recipes.keepBoth(row, model: model) }
                case "delete": if let row { recipes.removeFromPhone(row, model: model, ask: false) }
                case "state":
                    let lines = ["busy=\(recipes.busy ?? "-")", "notice=\(recipes.notice ?? "-")"]
                        + recipes.rows.map { "\($0.name)\t\($0.status)\tmac=\($0.mac?.name ?? "-")\tiphone=\($0.phone?.fileName ?? "-")" }
                    try? (lines.joined(separator: "\n") + "\n").write(toFile: name, atomically: true, encoding: .utf8)
                default: break
                }
            case "state":
                // import state <file>: what the room holds, for a test to read.
                let run = session.run
                let lines = ["source=\(session.source?.name ?? "-")", "frames=\(session.frames.count)", "shown=\(session.shown.count)", "dates=\(session.datesReady)",
                             "included=\(session.frames.count { session.included($0.id) })", "known=\(session.known.count)", "plan=\(session.plan.toCopy.count)", "bytes=\(session.plan.bytes)",
                             "folders=\(session.plan.folders.map { "\($0.path):\($0.count)" }.joined(separator: ","))", "blocker=\(session.blocker ?? "-")",
                             "run=\(run.map { "\($0.done)/\($0.total) failed=\($0.failed) finished=\($0.finished) stopped=\($0.stopped)" } ?? "-")",
                             "figures=\(run?.figures ?? "-")", "notes=\(run?.notes.joined(separator: " | ") ?? "-")", "unfinished=\(session.unfinished?.remaining ?? 0)",
                             "archive=\(session.chosenArchive?.name ?? (session.options.archive.isEmpty ? "-" : "new:" + session.options.archive))",
                             "holder=\(session.chosenHolder.flatMap(lab.store.name(of:)) ?? "-")", "twins=\(session.twins.count)",
                             "unreadable=\(session.unreadable.count)", "example=\(session.exampleLine ?? "-")"]
                try? (lines.joined(separator: "\n") + "\n").write(toFile: argument, atomically: true, encoding: .utf8)
            default: break
            }
        case "open": model.open(URL(fileURLWithPath: rest))
        case "roll": lab.open(folder: URL(fileURLWithPath: rest, isDirectory: true))
        case "project":
            // project <name>|<folder>|<folder>…
            let fields = rest.split(separator: "|").map(String.init)
            guard let name = fields.first else { break }
            let archive = lab.store.archives.first { $0.name == name } ?? lab.store.create(named: name)
            lab.add(fields.dropFirst().map { URL(fileURLWithPath: $0, isDirectory: true) }, to: archive.id)
        case "removeproject": if let archive = lab.store.archives.first(where: { $0.name == rest }) { lab.removeArchive(archive) }
        case "modelanswer": model.answerAlert(Int(rest) ?? 0)
        // removeask [rejected]: the Remove dialog for the selection, or Remove Rejected Photos…; restore <archive>.
        // label <colour|none>; keyword add <a, b> | remove <word> | set <slot 1-9> | ask; words on|off (the sheet's panel);
        // labelfilter <colour…|none|off>; keywordfilter <word|off>; title <text>|<caption>.
        case "label": lab.menuLabel(ColorLabel(word: rest))
        case "keyword":
            let argument = words.dropFirst().joined(separator: " ")
            switch words.first {
            case "add": model.addKeywords(PhotoWords.typed(argument))
            case "remove": model.removeKeyword(argument)
            case "ask": lab.askKeyword()
            default: break
            }
        case "words": lab.wordsVisible = rest != "off"
        case "labelfilter":
            var filter = model.library.filter
            filter.labels = Set(words.compactMap(ColorLabel.init(word:))); filter.unlabelled = words.contains("none")
            model.library.filter = filter
        case "keywordfilter": model.library.filter.keyword = rest == "off" ? nil : rest
        case "title":
            let fields = rest.components(separatedBy: "|")
            if let photo = model.ratingTargets.first { model.setTitle(fields[0], caption: fields.count > 1 ? fields[1] : "", of: photo) }
        case "sort": if let key = LibrarySort.Key(rawValue: rest) { lab.sort.key = key }
        // Qlick Lab, R7. stack | unstack | stackopen | stackbursts; reorder <i,j,…> <slot> (photographs shown, by index);
        // markadvance <key> (⇧ with a mark key); raise | lower (] and [); autoadvance on|off.
        case "stack": lab.stackSelection()
        case "unstack": lab.unstackSelection()
        case "stackopen": lab.toggleStackOpen()
        case "stackbursts": lab.stackBursts()
        case "reorder":
            let shown = model.shownPhotos.map(\.url)
            guard words.count == 2, let slot = Int(words[1]) else { break }
            let moving = words[0].split(separator: ",").compactMap { Int($0) }.filter(shown.indices.contains).map { shown[$0] }
            lab.reorderOpen(moving, slot: slot, shown: shown)
        case "markadvance": lab.markAndAdvance(rest.lowercased())
        case "raise": model.changeRating(by: 1)
        case "lower": model.changeRating(by: -1)
        case "autoadvance": model.advanceAfterRating = rest == "on"
        case "removeask": if rest == "rejected" { lab.requestRemoveRejected() } else { lab.requestRemove() }
        case "restoreremoved": if let archive = lab.store.archive(named: rest) { lab.restoreRemoved(in: archive) }
        case "wholeproject": if let archive = lab.store.archives.first(where: { $0.name == rest }) { lab.openWhole(archive) }
        case "catalog":
            // catalog new <path> | open <path> | saveas <path> | close
            if words == ["close"] { lab.closeCatalog(); break }
            guard words.count == 2 else { break }
            let url = URL(fileURLWithPath: words[1], isDirectory: true)
            switch words[0] { case "saveas": lab.saveCatalog(as: url); default: lab.openCatalog(url) }
        case "canvasinfo": try? model.canvasScale.debugDescription.write(toFile: rest, atomically: true, encoding: .utf8)
        case "export":
            // export <path> [sharpen] [nogps]: Reference export of the open photograph.
            guard let path = words.first else { break }
            var save = SaveSettings(bitDepth: SaveSettings.bitDepth(for: path.hasSuffix(".heic") ? .heif : .jpeg), colorSpace: 1, jpegQuality: 90)
            if words.contains("sharpen") { save.sharpening = .screen }
            if words.contains("nogps") { save.metadata = .noLocation }
            Task {
                await model.export(to: URL(fileURLWithPath: path), engine: .reference, size: ExportSize(edge: .long, pixels: 3000), save: save)
                self.note("exported \(path): \(model.status) \(model.error ?? "")")
            }
        case "exportas":
            // exportas <path> [fast]: the open photograph as Print's File section and Image Size set it.
            guard let path = words.first else { break }
            let engine: ExportEngine = words.contains("fast") ? .fast : .reference
            Task {
                await model.export(to: URL(fileURLWithPath: path), engine: engine, size: ExportSize.last, save: SaveSettings.remembered)
                self.note("exported \(path): \(model.status) \(model.error ?? "")")
            }
        case "order":
            // order proof|scan|print: one of the lab's orders, as Print's File › Order does.
            guard let order = LabOrder(rawValue: rest) else { break }
            order.remember()
            if model.previewSpace != order.colorSpace { model.choosePreviewSpace(order.colorSpace) }
        case "rollinfo":
            // rollinfo <film>|<camera>|<notes>
            let fields = rest.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            if let current = lab.current {
                lab.store.updateFolder(current.entry.id, in: current.archive.id) {
                    $0.film = fields.first ?? ""; $0.camera = fields.count > 1 ? fields[1] : ""; $0.notes = fields.count > 2 ? fields[2] : ""
                }
            }
        case "click":
            guard let index = words.first.flatMap(Int.init), let sheet, let point = sheet.centre(of: index) else { break }
            sheet.press(at: point, modifiers: modifiers(words), clicks: words.contains("double") ? 2 : 1)
            sheet.release()
        case "drag":
            guard words.count >= 2, let from = Int(words[0]), let to = Int(words[1]), let sheet,
                  let start = sheet.centre(of: from), let end = sheet.centre(of: to) else { break }
            sheet.press(at: start, modifiers: modifiers(words))
            for step in 1...12 {
                let t = CGFloat(step) / 12
                sheet.drag(to: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t))
            }
            sheet.release()
        case "hover":
            // hover <index> [u v]: the pointer over a frame, at a place in it (0…1).
            guard let index = words.first.flatMap(Int.init), let sheet, let centre = sheet.centre(of: index) else { break }
            let u = words.count > 2 ? Double(words[1]) ?? 0.5 : 0.5, v = words.count > 2 ? Double(words[2]) ?? 0.5 : 0.5
            let frame = sheet.layout.frame
            sheet.hover(at: CGPoint(x: centre.x + (u - 0.5) * frame.width * 0.9, y: centre.y + (v - 0.5) * frame.height * 0.9))
        case "default": if words.count >= 2 { UserDefaults.standard.set(words.dropFirst().joined(separator: " "), forKey: words[0]) }
        case "action": if let action = SheetAction(rawValue: rest) { sheet?.perform(action) }
        // The background work: stop it all or one piece, build thumbnails for the selection or all.
        case "stopall": BackgroundWork.stopAll(model)
        case "workpanel": lab.workPanelAsked += 1
        case "stopwork": BackgroundWork.tasks(model).first { $0.kind.rawValue == rest }?.stop?()
        case "rate": if let stars = Int(rest) { model.setRating(stars) }
        case "flag": model.setFlag(rest == "pick" ? .pick : rest == "reject" ? .reject : nil)
        // retouch spotting|dodge|off | shape <card…> | brush heal|spot — the retouching tools.
        case "retouch":
            let retouch = model.retouch
            switch words.first ?? "" {
            case "spotting": if retouch.tool != .spotting { retouch.take(.spotting) }
            case "dodge": if retouch.tool != .dodgeBurn { retouch.take(.dodgeBurn) }
            case "shape": if words.count > 1, let shape = MaskShape(rawValue: words[1]) { retouch.shape = shape; if shape == .edges { retouch.addEdges() } }
            case "brush": retouch.brush = SpotBrush(rawValue: words.dropFirst().first ?? "") ?? .heal
            case "close": retouch.closeCard()
            case "overlay": retouch.maskOverlay = words.dropFirst().first != "off"
            case "view": if let view = MaskView(rawValue: words.dropFirst().first ?? "") { retouch.maskView = view; retouch.maskOverlay = true }
            case "select": retouch.selectedMask = words.dropFirst().first.flatMap(Int.init)
            case "point":
                // point u v: the pointer resting over the photograph there.
                let at = words.dropFirst().compactMap(Double.init)
                if at.count == 2 { retouch.markMoved(to: CGPoint(x: at[0], y: at[1])) }
            case "heals": try? JSONEncoder().encode(model.heals).write(to: URL(fileURLWithPath: words.dropFirst().joined(separator: " ")))
            case "masks": try? JSONEncoder().encode(model.masks).write(to: URL(fileURLWithPath: words.dropFirst().joined(separator: " ")))
            case "dump": try? JSONEncoder().encode(["masks": model.masks.count, "spots": model.spots.count, "draft": retouch.draft.count, "can": model.canChangeEdits ? 1 : 0]).write(to: URL(fileURLWithPath: words.dropFirst().joined(separator: " ")))
            default: retouch.tool = nil
            }
        // teststrip open|close | step <stops> | mark <band> | choose <band> | key <code> — the test strip.
        case "teststrip":
            let strip = lab.testStrip, number = words.dropFirst().first.flatMap(Double.init)
            switch words.first ?? "" {
            case "open": strip.open()
            case "step": if let step = number.flatMap(TestStrip.Step.init) { strip.step = step }
            case "mark": strip.marked = number.map(Int.init)
            case "choose": if let number { strip.choose(Int(number)) }
            case "key": if let number { _ = strip.key(UInt16(number)) }
            default: strip.close()
            }
        // mark u v [u v…] [shift|alt]: a press on the photograph at the first place (fractions from its
        // top left), dragged through the others, as real mouse events on the canvas.
        case "mark":
            let numbers = words.compactMap(Double.init)
            guard numbers.count >= 2, numbers.count.isMultiple(of: 2), let window,
                  let photo = model.canvasScale.view?.documentView as? PhotographView else { break }
            let points = stride(from: 0, to: numbers.count, by: 2).compactMap { photo.windowPoint(forFraction: CGPoint(x: numbers[$0], y: numbers[$0 + 1])) }
            guard let first = points.first, let last = points.last else { break }
            let flags = modifiers(words)
            // Straight to the canvas: an off-screen window that isn't key lets no first click through.
            func event(_ type: NSEvent.EventType, _ at: CGPoint) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: words.contains("double") ? 2 : 1, pressure: 1)
            }
            // Each mark its own undo step, as a real press is: an event through the loop closes
            // the group its registrations open (the events above went straight to the canvas).
            defer {
                if let nudge = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                  windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) {
                    NSApp.postEvent(nudge, atStart: false)
                }
            }
            if let down = event(.leftMouseDown, first) { photo.mouseDown(with: down) }
            for (a, b) in zip(points, points.dropFirst()) {
                for step in 1...8 {
                    let t = CGFloat(step) / 8
                    if let moved = event(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) { photo.mouseDragged(with: moved) }
                }
            }
            if let up = event(.leftMouseUp, last) { photo.mouseUp(with: up) }
        // annotate on|off | tool <kind|pointer|eraser> [version|varied] | set ink=white size=0.8 sizing=1 tray=1 | hover <frame> u v [alt|cmd] | type <text>
        // | key <code> <character> | press <frame> u v [u v…] [shift|double] (fractions of the picture from its top left, as real
        // mouse events on the glass) | state <file>
        case "annotate":
            let desk = lab.annotateDesk
            switch words.first {
            case "tool":
                guard words.count > 1 else { break }
                desk.tool = words[1] == "pointer" ? .pointer : words[1] == "eraser" ? .eraser : SheetMark.Kind(rawValue: words[1]).map(AnnotateTool.draw) ?? desk.tool
                if words.count > 2, let kind = desk.tool.kind { desk.hold(Int(words[2]), of: kind) }
            case "set":
                for word in words.dropFirst() {
                    let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                    guard pair.count == 2 else { continue }
                    switch pair[0] {
                    case "ink": if let ink = SheetMark.Ink(rawValue: pair[1]) { desk.dip(ink) }
                    case "size": if let size = Double(pair[1]) { desk.thickness(size) }
                    case "sizing": desk.size(pair[1] == "1")
                    case "tray": desk.showsVersions = pair[1] == "1"
                    default: break
                    }
                }
            case "on": lab.annotating = true
            case "off": lab.annotating = false
            case "press":
                let numbers = words.compactMap(Double.init)
                guard let window, let canvas = desk.canvas, numbers.count >= 3 else { break }
                let points = stride(from: 1, to: numbers.count - 1, by: 2).compactMap { canvas.windowPoint(frame: Int(numbers[0]), numbers[$0], numbers[$0 + 1]) }
                guard let first = points.first, let last = points.last else { break }
                let flags = modifiers(words), clicks = words.contains("double") ? 2 : 1
                var time = ProcessInfo.processInfo.systemUptime
                func event(_ type: NSEvent.EventType, _ at: CGPoint) -> NSEvent? {
                    time += 0.008
                    return NSEvent.mouseEvent(with: type, location: at, modifierFlags: flags, timestamp: time, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: clicks, pressure: 1)
                }
                defer {
                    if let nudge = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0,
                                                      windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(nudge, atStart: false) }
                }
                if let down = event(.leftMouseDown, first) { canvas.mouseDown(with: down) }
                for (a, b) in zip(points, points.dropFirst()) {
                    let steps = max(Int(hypot(b.x - a.x, b.y - a.y) / 7), 2)
                    for step in 1...steps {
                        let t = CGFloat(step) / CGFloat(steps)
                        if let moved = event(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)) { canvas.mouseDragged(with: moved) }
                    }
                }
                if !words.contains("hold"), let up = event(.leftMouseUp, last) { canvas.mouseUp(with: up) }
            case "hover":
                let numbers = words.compactMap(Double.init)
                guard numbers.count >= 3, let canvas = desk.canvas, let point = canvas.windowPoint(frame: Int(numbers[0]), numbers[1], numbers[2]) else { break }
                canvas.hover(at: point, modifiers(words))
            case "type": desk.canvas?.type(words.dropFirst().joined(separator: " ").replacingOccurrences(of: "\\n", with: "\n"))
            case "key":
                // key <code> <character> [shift|cmd]: a key on the canvas, or on the words being typed.
                guard let window, words.count > 1, let code = UInt16(words[1]) else { break }
                let typed = [36: "\r", 48: "\t", 49: " ", 51: "\u{7f}", 53: "\u{1b}"][code] ?? (words.count > 2 ? words[2] : "")
                window.makeFirstResponder(window.firstResponder as? InkField ?? desk.canvas)
                for type in [NSEvent.EventType.keyDown, .keyUp] {
                    guard let event = NSEvent.keyEvent(with: type, location: .zero, modifierFlags: modifiers(words), timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                       context: nil, characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: code) else { continue }
                    if type == .keyDown, window.performKeyEquivalent(with: event) { break }
                    if type == .keyDown { window.firstResponder?.keyDown(with: event) } else { window.firstResponder?.keyUp(with: event) }
                }
            case "state":
                guard words.count > 1 else { break }
                let marks = lab.store.annotations
                var lines = ["annotating \(lab.annotating) tool \(desk.tool.title) selected \(desk.selected.count) undo \(window?.undoManager?.undoActionName ?? "")"]
                for (key, list) in marks.sorted(by: { $0.key < $1.key }) {
                    lines.append((key as NSString).lastPathComponent + ": " + list.map { "\($0.kind.rawValue)/\($0.variant) \($0.ink.rawValue) \($0.points.count)pt \($0.text) [\($0.points.prefix(2).map { String(format: "%.3f %.3f", $0.x, $0.y) }.joined(separator: " "))] w\(String(format: "%.4f", $0.line)) t\(String(format: "%.2f", $0.turn))" }.joined(separator: ", "))
                }
                try? lines.joined(separator: "\n").write(toFile: words[1], atomically: true, encoding: .utf8)
            default: break
            }
        // event: one passes through the app, as the mouse's do, which ends an undo step: two commands without one between them are undone together.
        case "event":
            if let event = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                              windowNumber: 0, context: nil, subtype: 0, data1: 0, data2: 0) { NSApp.postEvent(event, atStart: false) }
        case "undo": window?.undoManager?.undo()
        case "redo": window?.undoManager?.redo()
        case "filter":
            switch rest { case "picks": lab.markFilter = .picks; case "rejects": lab.markFilter = .rejects; case "unmarked": lab.markFilter = .unmarked; default: lab.markFilter = .all }
        case "sheet":
            for word in words {
                let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                guard pair.count == 2 else { continue }
                switch pair[0] {
                case "style": if let style = SheetOptions.Style(rawValue: pair[1]) { lab.sheet.style = style }
                case "width": if let width = Double(pair[1]) { lab.sheet.frameWidth = width }
                case "tool": if let tool = SheetOptions.Tool(rawValue: pair[1]) { lab.sheet.tool = tool }
                case "mark": if let mark = SheetOptions.Mark(rawValue: pair[1]) { lab.sheet.pencilMark = mark }
                case "design": if let design = SheetOptions.FilmDesign(rawValue: pair[1]) { lab.sheet.filmDesign = design }
                case "light": lab.sheet.lightTable = pair[1] == "1"
                case "names": lab.sheet.fileNames = SheetOptions.FileNames(rawValue: pair[1]) ?? (pair[1] == "1" ? .edge : .off)
                case "info": lab.sheet.showInfo = pair[1] == "1"
                case "marks": lab.sheet.showMarks = pair[1] == "1"
                case "down": lab.sheet.runsDown = pair[1] == "1"
                case "sideways": lab.sheet.sidewaysVerticals = pair[1] == "1"
                default: break
                }
            }
        case "scroll": if let y = Double(rest), let sheet { sheet.scroll(CGPoint(x: 0, y: y)) }
        case "sheetbench": try? (sheet?.benchmark() ?? "no sheet").write(toFile: rest, atomically: true, encoding: .utf8)
        case "loupe": lab.loupe = rest == "off" ? nil : model.selection.current
        case "compare":
            if rest.isEmpty || rest == "selection" { lab.compareSelection() }
            else if let kind = CompareSetup.Kind(rawValue: rest) { lab.show(.compare); lab.compareModel.setKind(kind) }
        case "comparefilms":
            lab.compare.films = words
            lab.show(.compare); lab.compareModel.setKind(.films)
        case "zoom":
            if rest == "fit" { lab.compareModel.canvas?.zoomToFit() } else { lab.compareModel.canvas?.zoomToActual() }
        case "split": if let value = Double(rest) { lab.compareModel.split = value; lab.compareModel.push() }
        case "film": model.chooseFilm(rest)
        // scan off|color|black_and_white: what the photographs selected are, as the Treat As menu declares them.
        case "scan": if let kind = ScanKind(rawValue: rest) { model.declareScan(kind, of: model.editTargets) }
        // Develop's information: the panel, the caption's choice, and its right-click menu written out or used.
        case "crop": if rest == "done" { model.endCrop(apply: true) } else if rest == "cancel" { model.endCrop(apply: false) } else { model.beginCrop() }
        case "straighten":
            // straighten auto | straighten <degrees> | straighten note <file>
            if rest == "auto" { model.autoStraighten() }
            else if words.first == "note", words.count == 2 { try? "\(model.cropSession?.angle ?? .nan) \(model.cropSession?.levelNote ?? "")".write(toFile: words[1], atomically: true, encoding: .utf8) }
            else if let degrees = Double(rest), let session = model.cropSession { session.beginStraightening(); session.straighten(to: degrees); session.endStraightening() }
        // filmedges: Crop to Film Edges, on or off | filmedges margin <hundredths> | filmedges note <file>, while cropping.
        case "filmedges":
            if words.first == "margin", words.count == 2, let margin = Double(words[1]) { model.cropSession?.filmMargin = margin }
            else if words.first == "note", words.count == 2 {
                let crop = model.cropSession?.settings ?? model.crop
                try? "\(crop.rect.minX) \(crop.rect.minY) \(crop.rect.width) \(crop.rect.height) \(crop.angle) film=\(crop.film != nil) \(model.cropSession?.levelNote ?? "")".write(toFile: words[1], atomically: true, encoding: .utf8)
            } else { model.toggleFilmEdges(model.editTargets) }
        // pad on|off | classic|frontier | <key codes…> [hold] [settings]: the numeric keypad as the Frontier's keys, pressed as real keys.
        case "pad":
            if rest == "on" || rest == "off" { lab.frontierPad.active = rest == "on"; break }
            if rest == "classic" || rest == "frontier" { lab.frontierPad.classic = rest == "classic"; break }
            guard let main = window else { break }
            let words = rest.split(separator: " ")
            // settings: pressed in the Settings window.
            let window = words.contains("settings") ? NSApp.windows.first { $0 is SettingsWindow } ?? main : main.attachedSheet ?? main
            for code in words.compactMap({ UInt16($0) }) {
                let cap = FrontierPad.layout.first { $0.id == code }?.cap ?? ""
                for kind in words.contains("hold") ? [NSEvent.EventType.keyDown] : [.keyDown, .keyUp] {
                    if let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: .numericPad, timestamp: ProcessInfo.processInfo.systemUptime,
                                                    windowNumber: window.windowNumber, context: nil, characters: cap, charactersIgnoringModifiers: cap, isARepeat: false, keyCode: code) {
                        NSApp.postEvent(event, atStart: false)
                    }
                }
            }
        case "settings": if !rest.isEmpty { UserDefaults.standard.set(rest, forKey: "settingsTab") }; lab.openSettings()
        case "annotations": lab.developAnnotations = rest != "off"
        case "info": lab.infoVisible = rest != "off"
        case "caption":
            if rest == "off" { lab.caption.visible = false }
            else if rest == "usual" { lab.caption = CaptionOptions() }
            else { lab.caption = CaptionOptions(visible: true, fields: Set(rest.split(separator: ",").compactMap { CaptionField(rawValue: String($0)) })) }
        case "developmenu-do":
            func find(_ menu: NSMenu) -> NSMenuItem? {
                for item in menu.items { if item.title == rest, item.action != nil { return item }; if let hit = item.submenu.flatMap(find) { return hit } }
                return nil
            }
            if let item = lab.developCommands.menu(at: nil).flatMap(find), item.isEnabled, let action = item.action { NSApp.sendAction(action, to: item.target, from: item) }
        case "set":
            // set <path> <number>
            if words.count == 2, let value = Double(words[1]) { model.set(words[0], .number(value)) }
        // shiftdrag <dx>: Shift-drag on the photograph from its middle, dx points to the right (left if negative).
        case "shiftdrag":
            guard let dx = Double(rest), let scroll = model.canvasScale.view, let photo = scroll.documentView, let window = scroll.window else { break }
            let visible = scroll.contentView.bounds
            let start = photo.convert(CGPoint(x: visible.midX, y: visible.midY), to: nil)
            func event(_ type: NSEvent.EventType, _ x: CGFloat) -> NSEvent? {
                NSEvent.mouseEvent(with: type, location: CGPoint(x: x, y: start.y), modifierFlags: .shift, timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
            }
            if let down = event(.leftMouseDown, start.x) { photo.mouseDown(with: down) }
            for step in 1...10 { if let drag = event(.leftMouseDragged, start.x + dx * Double(step) / 10) { photo.mouseDragged(with: drag) } }
            if let up = event(.leftMouseUp, start.x + dx) { photo.mouseUp(with: up) }
        // cursorimage <file.png>: the eyedropper pointer's picture.
        case "cursorimage":
            if let tiff = PhotographView.eyedropper.image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
               let png = bitmap.representation(using: .png, properties: [:]) { try? png.write(to: URL(fileURLWithPath: rest)) }
        // setjson <path> <json>: any value, an array or null among them.
        case "setjson":
            if words.count >= 2, let data = words.dropFirst().joined(separator: " ").data(using: .utf8),
               let value = try? JSONDecoder().decode(JSONValue.self, from: data) { model.set(words[0], value) }
        case "wb":
            // wb asshot-as-custom | auto: the panel's own arithmetic.
            guard let source = model.source else { break }
            // The engine's own As Shot and Auto, once it prepared the balance.
            if let known = rest == "auto" ? lab.asShot.autos[source] : lab.asShot.values[source] {
                note("wb \(rest) (engine): \(known)")
                model.setParams([("io.raw_white_balance.mode", .string("custom")), ("io.raw_white_balance.temperature", .number(known.temperature)),
                                 ("io.raw_white_balance.tint", .number(known.tint))])
                break
            }
            Task {
                let pair = await Task.detached { () -> (temperature: Double, tint: Double)? in
                    guard let asShot = WhiteBalanceMath.asShot(of: source) else { return nil }
                    return rest == "auto" ? WhiteBalanceMath.auto(of: source, asShot: asShot) : asShot
                }.value
                self.note("wb \(rest): \(String(describing: pair))")
                if let pair {
                    model.setParams([("io.raw_white_balance.mode", .string("custom")), ("io.raw_white_balance.temperature", .number(pair.temperature)),
                                     ("io.raw_white_balance.tint", .number(pair.tint))])
                }
            }
        case "setstr": if words.count == 2 { model.set(words[0], .string(words[1])) }
        // autoprint: Tone's Auto on the print, as its button runs it.
        case "autoprint": model.autoPrint()
        case "setbool": if words.count == 2 { model.set(words[0], .bool(words[1] == "true")) }
        case "drag-set":
            // drag-set <path> <from> <to>: a slider dragged over a second, then let go.
            guard words.count == 3, let from = Double(words[1]), let to = Double(words[2]) else { break }
            model.beginInteraction()
            Task {
                for step in 0...20 {
                    model.set(words[0], .number(from + (to - from) * Double(step) / 20))
                    try? await Task.sleep(for: .milliseconds(50))
                }
                model.endInteraction()
            }
        case "drag-wb":
            // drag-wb <from K> <to K>: the Temperature slider dragged over a second, as the panel sets it, then let go.
            guard words.count == 2, let from = Double(words[0]), let to = Double(words[1]) else { break }
            model.beginInteraction()
            Task {
                for step in 0...20 {
                    model.setParams([("io.raw_white_balance.mode", .string("custom")),
                                     ("io.raw_white_balance.temperature", .number(from + (to - from) * Double(step) / 20)),
                                     ("io.raw_white_balance.tint", .number(1))])
                    try? await Task.sleep(for: .milliseconds(50))
                }
                model.endInteraction()
            }
        case "pane": model.inspectorPane = .adjustments
        case "applypreset": if let preset = model.presets.first(where: { $0.name == rest }) { model.applyPreset(preset) }
        // applyselected <name>: the preset on every selected frame, as the right-click menu does.
        case "applyselected": if let preset = model.presets.first(where: { $0.name == rest }) { model.labApply(preset, to: model.ratingTargets) }
        case "applyauto": if let preset = model.presets.first(where: { $0.name == rest }) { model.labApply(preset, to: model.ratingTargets, adapting: true) }
        case "newpreset": model.newPreset(named: rest.isEmpty ? nil : rest)
        // sectionsave grain|halation|scan_color|scan_black_and_white <name>: the open photograph's grain or halation as a preset of the user's.
        // sectionapply grain|halation <name>: that preset on the photographs selected, as its list in Develop does.
        case "sectionsave", "sectionapply":
            guard words.count >= 2, let section = PresetSection(rawValue: words[0]) else { break }
            let name = words.dropFirst().joined(separator: " ")
            if command == "sectionsave" { SectionPresets.shared.save(name, values: model.sectionValues(section), in: section) }
            else if let preset = SectionPresets.shared.list(section).first(where: { $0.name == name }) { model.labApplySection(preset, section, to: model.editTargets) }
        case "sectiondelete": if words.count >= 2, let section = PresetSection(rawValue: words[0]) { SectionPresets.shared.delete(words.dropFirst().joined(separator: " "), in: section) }
        // halationmask on|off: Halation › Show mask.
        case "halationmask": model.halationMask = rest != "off"
        // applydevelop on|off: recipes apply their Develop part too. developgroups tone,color…: what New Preset saves of it.
        case "applydevelop": model.recipesApplyDevelop = rest != "off"
        // applygroups whiteBalance,tone…: the groups recipes apply, one by one. autowb / autoexposure / asshot: on the targets.
        case "applygroups": model.recipeApplyGroups = Set(rest.split(separator: ",").compactMap { DevelopGroup(rawValue: String($0)) })
        // editrecipe <name>: Edit Recipe's sheet on it; editrecipe alone closes it.
        case "editrecipe": model.editingRecipe = model.presets.first { $0.name == rest }
        case "resetedits": model.resetEdits()
        case "autowb": model.labAuto(whiteBalance: true, exposure: nil, to: model.editTargets)
        case "autoexposure": model.labAuto(whiteBalance: false, exposure: .auto, to: model.editTargets)
        case "asshot": model.labAuto(whiteBalance: false, exposure: .asShot, to: model.editTargets)
        // applyto: Apply's window on the targets; applyto black,white,wb,auto,asshot,copied,previous,grainoff,recipe=<name>,film=<id>,paper=<id>,wb=daylight,straighten,filmedges…: applied
        // without it, or with `show`, the window open with those chosen.
        case "applyto":
            guard !rest.isEmpty else { model.chooseApplying(to: model.editTargets); break }
            var edits = BatchEdits(), shown = false
            for word in rest.split(separator: ",").map(String.init) {
                switch word {
                case "black": edits.blackPoint = true
                case "white": edits.whitePoint = true
                case "filmedges": edits.filmEdges = true
                case "straighten": edits.straighten = true
                case "wb": edits.balance = .auto
                case "auto": edits.exposure = .auto
                case "asshot": edits.exposure = .asShot
                case "show": shown = true
                case "copied": edits.pasted = .copied
                case "previous": edits.pasted = .previous
                case "grainoff": edits.grain = model.batchPresets(.grain)[1]
                case "halationoff": edits.halation = model.batchPresets(.halation)[1]
                case "asscanned": edits.scanPresets = model.batchScanPresets(for: model.editTargets)[0].presets
                case "match": edits.exposure = .matched
                default:
                    let pair = word.split(separator: "=", maxSplits: 1).map(String.init)
                    guard pair.count == 2 else { break }
                    switch pair[0] {
                    case "recipe": edits.recipe = model.presets.first { $0.name == pair[1] }
                    case "film": edits.stock = pair[1]
                    case "paper": edits.paper = pair[1]
                    case "wb": edits.balance = BatchBalance(rawValue: pair[1])
                    default: break
                    }
                }
            }
            if shown { model.chooseApplying(to: model.editTargets, edits: edits) } else { model.labApply(edits, to: model.editTargets) }
        case "developgroups": DevelopGroup.saved = Set(rest.split(separator: ",").compactMap { DevelopGroup(rawValue: String($0)) })
        case "selectall": model.selectAll()
        // type <text>, or type ⏎ / ⎋ / ↑ / ↓: keys through the event queue, as typed.
        case "type": type(rest)
        // edit <text>: replaces what the field being typed in holds, as typing would, and leaves it (Return).
        case "edit":
            guard let window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor else { break }
            editor.selectAll(nil); editor.insertText(rest, replacementRange: editor.selectedRange())
            window.makeFirstResponder(nil)
        // answer <text>: fills the sheet's text field and presses its first button (Save, OK…).
        case "answer":
            guard let sheet = window?.attachedSheet, let content = sheet.contentView else { break }
            func views(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(views) }
            let all = views(content)
            if let field = all.compactMap({ $0 as? NSTextField }).first(where: { $0.isEditable }) { field.stringValue = rest }
            if let button = all.compactMap({ $0 as? NSButton }).first(where: { $0.keyEquivalent == "\r" }) { button.performClick(nil) }
            else { window?.endSheet(sheet, returnCode: .alertFirstButtonReturn) }
        case "pickwb":
            // pickwb <x> <y>: the eyedropper's click, as fractions of the photograph from its top left.
            if words.count == 2, let x = Double(words[0]), let y = Double(words[1]) { model.pickWhiteBalance(at: CGPoint(x: x, y: y)) }
        case "scanpoint":
            // scanpoint black|white [<x> <y>]: a scan's point, read by the lab or clicked there.
            let target: LabState.Eyedropper = words.first == "white" ? .white : .black
            if words.count == 3, let x = Double(words[1]), let y = Double(words[2]) { model.readScanPoint(target, at: CGPoint(x: x, y: y)) } else { model.readScanPoint(target) }
        case "zoomto":
            // zoomto <screen pixels per photograph pixel> | fit
            if rest == "fit" { model.canvasScale.zoom(to: nil) } else if let ratio = Double(rest) { model.canvasScale.zoom(to: CGFloat(ratio)) }
        case "devzoom": model.zoom(fit: rest != "100")
        case "original": model.holdOriginal(rest != "off")
        case "pan":
            // pan <dx> <dy>: scrolls the photograph by this many points of the canvas.
            if words.count == 2, let dx = Double(words[0]), let dy = Double(words[1]), let scroll = model.canvasScale.view {
                var point = scroll.contentView.bounds.origin
                point.x += dx / scroll.magnification; point.y += dy / scroll.magnification
                scroll.contentView.scroll(to: point); scroll.reflectScrolledClipView(scroll.contentView)
            }
        case "sidebar": lab.sidebarVisible = rest != "off"
        // rolllook <box path>|<roll> ; <film:id | recipe:name>: a Roll's look from its menu.
        case "rolllook":
            let fields = rest.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) }
            if fields.count == 2, case .roll(let id, let box)? = sidebarTarget("roll:" + fields[0]) { lab.setRollLook(fields[1], of: .roll(id, box: box)) }
        // exportpanel: Export… as the button does; exportdir <path>: the open save panel moves to a folder.
        case "exportpanel": model.exportPanel()
        // panel cancel: the open lab panel is cancelled; panel <file>: writes where it is ("none", or "sheet on <window>").
        case "panel": if rest == "cancel" { LabPanel.cancel() } else { try? LabPanel.whereShown.write(toFile: rest, atomically: true, encoding: .utf8) }
        // overview archives | boxes: the sidebar's Archives or Boxes entry.
        case "overview": lab.showOverview(rest == "boxes" ? .boxes : .archives)
        case "favourite": lab.toggleFavourite(rest)
        // hide|unhide <stock id> or recipe <name>: on the Lab's shelf.
        case "hide", "unhide":
            let hide = command == "hide"
            if rest.hasPrefix("recipe "), let preset = model.presets.first(where: { $0.name == String(rest.dropFirst(7)) }) { lab.setHidden(recipe: preset, hide) }
            else if !rest.isEmpty { lab.setHidden(stock: rest, hide) }
        // exportrecipes <path>: every recipe as one bundle; importrecipes <path>: a bundle or a recipe file.
        case "exportrecipes": Task { await model.exportRecipes(model.presets, to: URL(fileURLWithPath: rest)) }
        case "importrecipes": model.importPresets([URL(fileURLWithPath: rest)])
        case "deleterecipe":
            if let preset = model.presets.first(where: { $0.name == rest }) {
                Task { try? await model.presetLibrary.delete(preset); model.shelf.forget(recipe: preset.shelfID); await model.refreshPresets() }
            }
        case "favouriterecipe": if let preset = model.presets.first(where: { $0.name == rest }) { lab.toggleFavourite(recipe: preset) }
        case "print":
            // print <pdf path> [columns] [white] [down] [simple] [annotations]
            guard let path = words.first else { break }
            var options = SheetPrintOptions.load()
            if words.count > 1, let columns = Int(words[1]) { options.columns = columns }
            if words.contains("white") { options.background = .white }
            if words.contains("black") { options.background = .black }
            options.runsDown = words.contains("down")
            options.filmDesign = words.contains("simple") ? .simple : .realistic
            options.showsAnnotations = words.contains("annotations")
            Task {
                let data = await SheetPrinter(model: model, options: options).pdf()
                try? data?.write(to: URL(fileURLWithPath: path))
                self.note("printed \(path) \(data?.count ?? 0)")
            }
        case "printdialog": lab.printing = rest != "off"
        case "resize":
            if words.count == 2, let width = Double(words[0]), let height = Double(words[1]), let window {
                window.setFrame(NSRect(x: window.frame.minX, y: window.frame.maxY - height, width: width, height: height), display: true)
            }
        case "move":
            if words.count == 2, let x = Double(words[0]), let y = Double(words[1]) { window?.setFrameOrigin(NSPoint(x: x, y: y)) }
        case "screen":
            let frame = NSScreen.main?.frame ?? .zero
            try? "\(Int(frame.width)) \(Int(frame.height))".write(toFile: rest, atomically: true, encoding: .utf8)
        case "winid":
            // Every window of the app, the main one first: "<number> <title>".
            let windows = ([window].compactMap { $0 } + NSApp.windows.filter { $0 !== window && $0.isVisible })
            let text = windows.map { "\($0.windowNumber) \($0.title)" }.joined(separator: "\n")
            try? text.write(toFile: rest, atomically: true, encoding: .utf8)
        case "state":
            let counts = lab.counts
            var words: [String] = []
            words.append("pictures=\(sheet.map { "\($0.picturesInView.held)/\($0.picturesInView.shown)" } ?? "-")")
            words.append("read=\(lab.sheetPictures.reads)")
            words.append("held=\(lab.sheetPictures.count)/\(lab.sheetPictures.bytes >> 20)MB")
            words.append("previews=\(lab.previewBuilder.done)/\(lab.previewBuilder.total)\(lab.previewBuilder.running ? "+" : "")")
            words.append("proxies=\(lab.proxyMaker.done)/\(lab.proxyMaker.total)\(lab.proxyMaker.busy ? "+" : "")")
            words.append("leftout=\(lab.proxyMaker.leftOut.count)")
            words.append("left=\(model.thumbnailsLeft)")
            words.append("work=[\(BackgroundWork.tasks(model).map { "\($0.kind.rawValue):\($0.figure.replacingOccurrences(of: " ", with: "_"))" }.joined(separator: ","))]")
            words.append("kept=\(model.showsKeptRender)")
            words.append("catalog=\(lab.catalogName)")
            words.append("open=\(lab.store.isOpen)")
            words.append("listed=\(model.library.files.count)")
            words.append("source=\(model.source?.lastPathComponent ?? "-")")
            words.append("archives=\(lab.store.archives.count)")
            words.append("boxes=\(lab.store.allBoxes.count)")
            words.append("gamut=\(lab.gamutCheck.map { String(format: "%.4f/%d", $0.fraction, $0.cloud.count) } ?? "-")")
            words.append("shelf=\(lab.shelf.favourites.count)/\(lab.shelf.hidden.count)")
            words.append("current=\(model.selection.current?.lastPathComponent ?? "-")")
            words.append("dragging=\(lab.dragging.map { String(describing: $0).replacingOccurrences(of: " ", with: "_") } ?? "-")")
            words.append("compared=\(lab.compare.items.count)")
            words.append("overview=\(lab.overview.map { "\($0)" } ?? "-")")
            words.append("room=\(lab.workspace.rawValue)")
            words.append("strip=\(model.stripShown)/\(model.filmstripVisible)/\(model.mode)")
            words.append("part=\(lab.part.rawValue)")
            words.append("frames=\(lab.frames.count)")
            words.append("picks=\(counts.picks)")
            words.append("rejects=\(counts.rejects)")
            words.append("selected=\(model.selection.selected.count)")
            words.append("current=\(model.selection.current?.lastPathComponent ?? "-")")
            words.append("order=\(lab.frames.map { $0.url.lastPathComponent }.joined(separator: ","))")
            words.append("sort=\(lab.sort.key.rawValue)")
            words.append("stacks=\(lab.store.stacks.map { "\($0.frames.count)\($0.open ? "o" : "c")" }.joined(separator: ","))")
            words.append("advance=\(model.advanceAfterRating)")
            words.append("mode=\(model.mode)")
            words.append("ready=\(model.ready)")
            words.append("preview=\(model.previewCurrent)")
            words.append("status=[\(model.status)]")
            words.append("film=\(model.film)")
            words.append("panes=\(lab.compareModel.panes.count)")
            words.append("images=\(lab.compareModel.images.values.map { "\($0.width)x\($0.height)" }.joined(separator: ","))")
            words.append("undo=\(window?.undoManager?.canUndo ?? false)")
            words.append("printtone=\(model.value(PrintTone.mode).string)/contrast:\(model.value(PrintTone.contrast).double)/stops:\(String(format: "%.2f", PrintTone.stops(ofMultiplier: model.value(PrintTone.printExposure).double)))/brightness:\(model.value(PrintTone.brightness).double)/auto:\(model.canAutoPrint ? "on" : "off")\(model.printMeterAsked == nil ? "" : "+metering")")
            words.append("presets=[\(model.presets.map(\.name).joined(separator: "|"))]")
            words.append("wb=\(model.value("io.raw_white_balance.mode").string)/\(Int(model.value("io.raw_white_balance.temperature").double))/\(model.value("io.raw_white_balance.tint").double)")
            words.append("match=\(model.state.brightnessMatch?.ev.map { String(format: "%.2f", $0) } ?? (model.state.brightnessMatch == nil ? "off" : "pending"))")
            words.append("pane=\(model.inspectorPane)")
            words.append("responder=\(window.map { w in (w.firstResponder as? NSTextView).flatMap { $0.delegate as? NSTextField }.map { "field:\($0.stringValue.replacingOccurrences(of: " ", with: "_")):hidden=\($0.isHiddenOrHasHiddenAncestor)" } ?? String(describing: w.firstResponder.map { Swift.type(of: $0) }) } ?? "-")")
            let text = words.joined(separator: " ") + "\n"
            try? text.write(toFile: rest, atomically: true, encoding: .utf8)
        case "quit": NSApp.terminate(nil)
        default: note("unknown command: \(line)")
        }
    }

    private func type(_ text: String) {
        guard let main = window else { return }
        // A sheet over the window takes the keys.
        let window = main.attachedSheet ?? main
        window.makeKeyAndOrderFront(nil)
        for character in text {
            let (chars, code): (String, UInt16) = character == "⏎" ? ("\r", 36) : character == "⎋" ? ("\u{1b}", 53)
                : character == "⌫" ? ("\u{7f}", 51) : character == "␣" ? (" ", 49) : character == "←" ? ("\u{f702}", 123)
                : character == "→" ? ("\u{f703}", 124) : character == "↑" ? ("\u{f700}", 126) : character == "↓" ? ("\u{f701}", 125) : (String(character), 0)
            for kind in [NSEvent.EventType.keyDown, .keyUp] {
                if let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, characters: chars,
                                                charactersIgnoringModifiers: chars, isARepeat: false, keyCode: code) {
                    NSApp.postEvent(event, atStart: false)
                }
            }
        }
    }

    /// A menu as indented lines: a dash for a separator, "(off)" for what can't be chosen, "✓" for what's ticked.
    private static func menuLines(_ menu: NSMenu, _ indent: String = "") -> [String] {
        // The lists filled as they open (the films, the Boxes).
        menu.delegate?.menuNeedsUpdate?(menu)
        menu.update()
        return menu.items.flatMap { item -> [String] in
            if item.isSeparatorItem { return [indent + "—"] }
            let tick = item.state == .on ? "✓ " : ""
            let line = indent + String(repeating: "  ", count: item.indentationLevel) + tick + item.title + (item.isEnabled ? "" : "  (off)")
            return [line] + (item.submenu.map { menuLines($0, indent + "    ") } ?? [])
        }
    }

    private func note(_ text: String) { FileHandle.standardError.write(Data("automation: \(text)\n".utf8)) }
}

extension LabState {
    enum MarkFilter: Equatable { case all, picks, rejects, unmarked, other }

    var markFilter: MarkFilter {
        get {
            let filter = model.library.filter
            guard filter.rating == .any, !filter.editedOnly, filter.labels.isEmpty, !filter.unlabelled, filter.keyword == nil else { return .other }
            switch filter.flags {
            case []: return .all
            case [.pick]: return .picks
            case [.reject]: return .rejects
            case [.unflagged]: return .unmarked
            default: return .other
            }
        }
        set {
            // The search, the period, film, camera and lens stay: they're not marks.
            let old = model.library.filter
            var filter = LibraryFilter(search: old.search, period: old.period, film: old.film, camera: old.camera, lens: old.lens)
            switch newValue {
            case .all, .other: break
            case .picks: filter.flags = [.pick]
            case .rejects: filter.flags = [.reject]
            case .unmarked: filter.flags = [.unflagged]
            }
            model.library.filter = filter
        }
    }
}
#else

/// The app that ships can't be driven: its window is always on screen.
@MainActor enum LabAutomation { static var offscreen: Bool { false } }
#endif
