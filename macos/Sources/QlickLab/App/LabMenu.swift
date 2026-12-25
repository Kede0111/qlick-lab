// Qlick Lab — GPL-3.0-only.
import AppKit

/// The lab's own commands in the menu bar, each put in the menu it belongs to by `MainMenu`: the parts and the rooms,
/// Archives, Boxes, Rolls and catalogues, the contact sheet's print and tools.
@MainActor final class LabMenu: NSObject, NSMenuItemValidation, NSMenuDelegate {
    private let model: EditorModel
    private var lab: LabState { model.lab }

    init(model: EditorModel) {
        self.model = model
        super.init()
    }

    /// File › New.
    func addNewItems(to menu: NSMenu) {
        add(menu, "Archive…", #selector(newArchive), "n", [.command, .shift])
        add(menu, "Box…", #selector(newBox))
        add(menu, "Roll…", #selector(newRoll))
        menu.addItem(.separator())
        add(menu, "Catalog…", #selector(newCatalog), "n", [.command, .option, .shift])
    }

    /// File › Catalog.
    func addCatalogItems(to menu: NSMenu) {
        add(menu, "Open…", #selector(openCatalog), "o", [.command, .option, .shift])
        menu.addItem(withTitle: "Open Recent", action: nil, keyEquivalent: "").submenu = recentCatalogs
        recentCatalogs.delegate = self
        menu.addItem(.separator())
        add(menu, "Save", #selector(saveCatalog), "s", [.command, .option])
        add(menu, "Save As…", #selector(saveCatalogAs), "s", [.command, .option, .shift])
        menu.addItem(.separator())
        add(menu, "Close", #selector(closeCatalog), "w", [.command, .option, .shift])
    }

    func addImportItem(to menu: NSMenu) { add(menu, "Import…", #selector(importFolder), "i", [.command, .shift]) }
    func addPrintItem(to menu: NSMenu) { add(menu, "Print Contact Sheet…", #selector(printSheet), "p") }

    /// View's places: the three parts, the rooms, and back and forward between them.
    func addPartItems(to view: NSMenu) {
        for part in LabPart.allCases { add(view, part.title, #selector(choosePart(_:)), part.key).representedObject = part.rawValue }
    }
    func addRoomItems(to menu: NSMenu) {
        for room in Workspace.ordered {
            // Print is the part above: its room keeps ⌥⌘8, unlisted. The Library room is the Archives and Boxes page,
            // named so beside the Library part.
            let item = add(menu, room == .library ? "Archives & Boxes" : room.title, #selector(showRoom(_:)), room.key, [.command, .option])
            item.representedObject = room.rawValue
            if room == .print { item.isHidden = true; item.allowsKeyEquivalentWhenHidden = true }
        }
    }
    func addHistoryItems(to view: NSMenu) {
        add(view, "Back", #selector(goBack), "[")
        add(view, "Forward", #selector(goForward), "]")
    }

    /// View's contact sheet: a closer look, the light table, the pencil and its marks.
    func addSheetItems(to view: NSMenu) {
        add(view, "See Larger", #selector(loupe))
        add(view, "Light Table", #selector(toggleLightTable), "l", [.command, .shift, .option])
        add(view, "Vertical Strips", #selector(toggleStripsDown))
        add(view, "Red Pencil", #selector(togglePencil))
        add(view, "Pencil Marks", #selector(toggleMarks), "m", [.command, .shift, .option])
        add(view, "Annotate", #selector(annotate), "9", [.command, .option])
        add(view, "Annotations", #selector(toggleAnnotations))
    }

    func addRawJPEGsItem(to menu: NSMenu) { add(menu, "Hide JPEGs with a RAW", #selector(toggleRawJPEGs)) }
    func addOriginalsItem(to menu: NSMenu) { add(menu, "Show Originals", #selector(toggleOriginals)) }
    func addPreviewsItem(to menu: NSMenu) { add(menu, "Build Previews of the Selection", #selector(buildPreviews)) }
    func addCompareItem(to menu: NSMenu) { add(menu, "Compare", #selector(compare)) }

    /// View › Panels.
    func addPanelItems(to menu: NSMenu) {
        add(menu, "Toolbar", #selector(toggleToolbar), "t", [.command, .option])
        add(menu, "Sidebar", #selector(toggleSidebar), "s", [.command, .control])
        add(menu, "Film Strip", #selector(toggleStrip), "f", [.command, .option])
        add(menu, "Adjustments", #selector(toggleAdjustments), "i", [.command, .option])
        add(menu, "Filter Bar", #selector(toggleFilterBar))
        add(menu, "Floating Panel", #selector(toggleFloating))
    }
    /// View's information: what the camera recorded, on glass over the photograph, or the contact sheet's
    /// information card, and what the caption over the photograph shows.
    func addInformationItems(to view: NSMenu) {
        add(view, "Information", #selector(togglePhotoInfo), "i")
        // The contact sheet's own key still does it.
        let sheet = add(view, "", #selector(togglePhotoInfo), "i", [.command, .control])
        sheet.isHidden = true; sheet.allowsKeyEquivalentWhenHidden = true
        let caption = view.addItem(withTitle: "Caption", action: nil, keyEquivalent: "")
        caption.submenu = lab.captionCommands.makeMenu()
    }
    @objc private func togglePhotoInfo() {
        if lab.workspace == .contactSheet { lab.sheet.showInfo.toggle() } else { lab.infoVisible.toggle() }
    }
    @objc private func toggleToolbar() { lab.toolbarVisible.toggle() }
    @objc private func toggleFloating() { lab.floatingPanel.toggle() }
    @objc private func toggleFilterBar() { lab.filterBarVisible.toggle() }
    @objc private func toggleStrip() { model.toggleFilmstrip() }
    @objc private func toggleAdjustments() { model.togglePane(.adjustments) }

    @discardableResult private func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        return item
    }

    @objc private func choosePart(_ item: NSMenuItem) { if let part = (item.representedObject as? String).flatMap(LabPart.init) { lab.choose(part) } }
    @objc private func showRoom(_ item: NSMenuItem) { if let room = (item.representedObject as? String).flatMap(Workspace.init) { lab.show(room) } }
    /// Its Objective-C name is its first one: a shortcut chosen for the command is kept under it (`MenuShortcuts`).
    @objc(newProject) private func newArchive() { lab.newArchive(); if lab.workspace == .develop { lab.show(.library) } }
    @objc private func newBox() { lab.newBox(with: lab.workspace == .contactSheet || lab.workspace == .develop ? lab.selectionTargets : []) }
    /// In the Box open, else at the top of the Boxes; it holds the photographs selected, as a new Box does.
    @objc private func newRoll() {
        var parent = CatalogStore.looseID
        if case .box(let id)? = lab.openHolder { parent = id }
        lab.newRoll(in: parent, with: lab.workspace == .contactSheet || lab.workspace == .develop ? lab.selectionTargets : [])
    }
    @objc private func importFolder() { lab.importPanel() }
    @objc private func goBack() { lab.goBack() }
    @objc private func goForward() { lab.goForward() }
    @objc private func newCatalog() { lab.newCatalogPanel() }
    @objc private func openCatalog() { lab.openCatalogPanel() }
    @objc private func saveCatalogAs() { lab.saveCatalogAsPanel() }
    @objc private func saveCatalog() { lab.saveCatalog() }
    @objc private func closeCatalog() { lab.closeCatalog() }
    @objc private func openRecentCatalog(_ item: NSMenuItem) { if let url = item.representedObject as? URL { lab.openCatalog(url) } }
    private let recentCatalogs = NSMenu(title: "Open Recent Catalog")

    func menuNeedsUpdate(_ menu: NSMenu) {
        guard menu === recentCatalogs else { return }
        menu.removeAllItems()
        let current = lab.store.isOpen ? lab.store.directory.labStandardized : nil
        for url in [CatalogList.defaultDirectory] + lab.catalogs.recent {
            let item = menu.addItem(withTitle: CatalogList.name(of: url), action: #selector(openRecentCatalog(_:)), keyEquivalent: "")
            item.representedObject = url; item.target = self
            item.state = url.labStandardized == current ? .on : .off
            item.toolTip = url.path
        }
    }
    @objc private func printSheet() { if lab.workspace != .contactSheet { lab.show(.contactSheet) }; lab.printing = true }
    @objc private func compare() { lab.compareSelection() }
    @objc private func loupe() { if let current = model.selection.current { lab.loupe = lab.loupe == nil ? current : nil } }
    @objc private func togglePencil() { lab.sheet.tool = lab.sheet.tool == .pencil ? .pointer : .pencil }
    @objc private func toggleStripsDown() { lab.sheet.runsDown.toggle() }
    @objc private func toggleLightTable() { lab.sheet.lightTable.toggle() }
    /// The large previews of the photographs selected, built now (whatever Settings › Upkeep says).
    @objc private func buildPreviews() { lab.previewBuilder.build(lab.selectionTargets) }
    @objc private func toggleRawJPEGs() { model.library.hidesRawJPEGs.toggle() }
    @objc private func toggleOriginals() { model.showsOriginals.toggle() }
    @objc private func toggleMarks() { lab.sheet.showMarks.toggle() }
    @objc private func annotate() { lab.annotating.toggle() }
    @objc private func toggleAnnotations() {
        lab.annotating = false
        if lab.workspace == .develop { lab.developAnnotations.toggle() } else { lab.sheet.showAnnotations.toggle() }
    }
    @objc private func toggleSidebar() { lab.sidebarVisible.toggle() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard model.alert == nil else { return false }
        let sheet = lab.workspace == .contactSheet, photo = model.source != nil
        switch item.action {
        case #selector(choosePart(_:)):
            item.state = (item.representedObject as? String) == lab.part.rawValue ? .on : .off
            return !model.cropping
        case #selector(showRoom(_:)):
            let room = (item.representedObject as? String).flatMap(Workspace.init)
            item.state = room == lab.workspace ? .on : .off
            return !model.cropping || room == .develop
        case #selector(closeCatalog), #selector(saveCatalog), #selector(saveCatalogAs):
            return lab.store.isOpen && !model.cropping && !lab.importer.isBusy
        case #selector(newArchive), #selector(newBox), #selector(newRoll), #selector(importFolder): return lab.store.isOpen
        case #selector(goBack): return lab.canGoBack && !model.cropping
        case #selector(goForward): return lab.canGoForward && !model.cropping
        case #selector(printSheet): return photo && !model.library.files.isEmpty
        case #selector(compare): return photo && !model.cropping
        case #selector(loupe): return sheet && model.selection.current != nil
        case #selector(togglePencil): item.state = lab.sheet.tool == .pencil ? .on : .off; return sheet
        case #selector(toggleLightTable): item.state = lab.sheet.lightTable ? .on : .off; return sheet || lab.workspace == .develop
        case #selector(toggleStripsDown): item.state = lab.sheet.runsDown ? .on : .off; return sheet && lab.sheet.hasStrips
        case #selector(toggleRawJPEGs): item.state = model.library.hidesRawJPEGs ? .on : .off; return true
        case #selector(toggleOriginals): item.state = model.showsOriginals ? .on : .off; return true
        case #selector(toggleMarks): item.state = lab.sheet.showMarks ? .on : .off; return sheet
        case #selector(annotate):
            item.state = lab.annotating ? .on : .off
            return photo && !model.cropping && (sheet || lab.workspace == .develop && model.mode == .photo)
        case #selector(toggleAnnotations):
            let develop = lab.workspace == .develop
            item.state = (develop ? lab.developAnnotations : lab.sheet.showAnnotations) ? .on : .off
            return develop || sheet && lab.sheet.style != .grid
        case #selector(toggleSidebar): item.state = lab.sidebarVisible ? .on : .off; return true
        case #selector(togglePhotoInfo):
            item.state = (sheet ? lab.sheet.showInfo : lab.infoVisible) ? .on : .off
            return sheet || photo && lab.workspace == .develop && model.mode == .photo
        case #selector(toggleToolbar): item.state = lab.toolbarVisible ? .on : .off; return true
        case #selector(toggleFloating): item.state = lab.floatingPanel ? .on : .off; return true
        case #selector(toggleFilterBar): item.state = lab.filterBarVisible ? .on : .off; return true
        case #selector(toggleStrip): item.state = model.filmstripOpen ? .on : .off; return true
        case #selector(toggleAdjustments): item.state = model.inspectorVisible && model.inspectorPane == .adjustments ? .on : .off; return true
        default: return true
        }
    }
}

extension LabState {
    /// The rooms where the photograph's keys (ratings, marks) have a photograph to act on.
    var takesPhotoKeys: Bool { [.develop, .contactSheet, .compare].contains(workspace) }

    /// The Library menu's Pick, Reject and Unflagged: Pick or Reject again lifts the mark it finds on every
    /// selected photograph, in every room; in Comparaison it marks the pane the keys are on.
    func menuMark(_ flag: PhotoSidecar.Flag?) {
        switch workspace {
        case .importer: if let flag { importer.toggle(flag: flag.rawValue) } else { importer.unmark() }
        case .compare: compareModel.mark(flag); compareModel.push()
        default: if let flag { toggleMark(flag) } else { model.setFlag(nil) }
        }
    }

    /// A colour label key or menu item: on the selection (Compare: the frame in focus); nil takes it off. Import
    /// sorts with its own marks only.
    func menuLabel(_ label: ColorLabel?) {
        if workspace == .importer { return importer.toggle(label: label) }
        var targets: [URL]?
        if workspace == .compare, compareModel.panes.indices.contains(compareModel.focused) { targets = [compareModel.panes[compareModel.focused].item] }
        if let label { model.toggleLabel(label, targets: targets) } else { model.setLabel(nil, targets: targets) }
        if workspace == .compare { compareModel.push() }
    }

    /// ⇧ with a mark key: the mark (pick, reject, unmark, stars 0–5, a colour label), then the next photograph,
    /// Auto Advance or not. False for a key that isn't a mark's.
    @discardableResult func markAndAdvance(_ typed: String) -> Bool {
        let act: (() -> Void)?
        if typed == keys.key(.pick) { act = { self.menuMark(.pick) } }
        else if typed == keys.key(.reject) { act = { self.menuMark(.reject) } }
        else if typed == keys.key(.unmark) { act = { self.menuMark(nil) } }
        else if ColorLabel.inInterface, let label = ColorLabel.allCases.first(where: { $0.action.map { self.keys.key($0) } == typed }) { act = { self.menuLabel(label) } }
        else if let stars = Int(typed), (0...5).contains(stars) { act = { self.menuRate(stars) } }
        else { act = nil }
        guard let act else { return false }
        model.advanceOnce = true
        act()
        model.advanceOnce = false
        return true
    }

    func menuRate(_ stars: Int) {
        if workspace == .importer { return importer.rate(stars) }
        if workspace == .compare, compareModel.panes.indices.contains(compareModel.focused) {
            model.setRating(stars, targets: [compareModel.panes[compareModel.focused].item])
        } else {
            model.setRating(stars)
        }
    }
}
