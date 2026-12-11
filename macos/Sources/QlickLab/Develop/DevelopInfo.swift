// Qlick Lab — GPL-3.0-only.
import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

// MARK: The caption's choice

/// What the caption over the photograph can show.
enum CaptionField: String, Codable, CaseIterable, Sendable {
    case camera, lens, iso, shutter, aperture, focalLength, date, pixels, fileName

    var title: String {
        switch self {
        case .camera: "Camera"
        case .lens: "Lens"
        case .iso: "ISO"
        case .shutter: "Shutter Speed"
        case .aperture: "Aperture"
        case .focalLength: "Focal Length"
        case .date: "Date"
        case .pixels: "Dimensions"
        case .fileName: "File Name"
        }
    }
}

/// The caption over the photograph: shown or not, and with what (View › Caption).
struct CaptionOptions: Codable, Equatable, Sendable {
    var visible = true
    var fields = Self.standard

    static let standard: Set<CaptionField> = [.camera, .iso, .shutter, .aperture, .focalLength, .fileName]
    static let key = "qlick.caption"

    static func load(_ defaults: UserDefaults = .standard) -> CaptionOptions {
        guard let data = defaults.data(forKey: key), let options = try? JSONDecoder().decode(CaptionOptions.self, from: data) else { return CaptionOptions() }
        return options
    }
    func save(_ defaults: UserDefaults = .standard) {
        if let data = try? JSONEncoder().encode(self) { defaults.set(data, forKey: Self.key) }
    }
}

/// The caption's menu, in View and in Develop's right-click menu: Show Caption, then a tick for each thing it can show.
@MainActor final class CaptionCommands: NSObject, NSMenuItemValidation {
    private unowned let lab: LabState
    init(lab: LabState) { self.lab = lab }

    func makeMenu() -> NSMenu {
        let menu = NSMenu(title: "Caption")
        let show = menu.addItem(withTitle: "Show Caption", action: #selector(toggleVisible), keyEquivalent: "")
        show.target = self
        menu.addItem(.separator())
        for (index, field) in CaptionField.allCases.enumerated() {
            let item = menu.addItem(withTitle: field.title, action: #selector(toggleField(_:)), keyEquivalent: "")
            item.target = self; item.tag = index
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Show Everything", action: #selector(everything), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Back to the Usual", action: #selector(usual), keyEquivalent: "").target = self
        return menu
    }

    @objc private func toggleVisible() { lab.caption.visible.toggle() }
    @objc private func toggleField(_ item: NSMenuItem) {
        guard CaptionField.allCases.indices.contains(item.tag) else { return }
        let field = CaptionField.allCases[item.tag]
        if lab.caption.fields.contains(field) { lab.caption.fields.remove(field) } else { lab.caption.fields.insert(field) }
        // Choosing what it shows is asking to see it.
        lab.caption.visible = true
    }
    @objc private func everything() { lab.caption = CaptionOptions(visible: true, fields: Set(CaptionField.allCases)) }
    @objc private func usual() { lab.caption = CaptionOptions() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(toggleVisible): item.state = lab.caption.visible ? .on : .off
        case #selector(toggleField(_:)):
            item.state = CaptionField.allCases.indices.contains(item.tag) && lab.caption.fields.contains(CaptionField.allCases[item.tag]) ? .on : .off
        case #selector(everything): return lab.caption.fields.count < CaptionField.allCases.count || !lab.caption.visible
        case #selector(usual): return lab.caption != CaptionOptions()
        default: break
        }
        return true
    }
}

// MARK: Develop's right-click menu

/// The menu a right-click on the photograph opens in Develop: kept short, with the view, the comparisons, the
/// edits at hand and the file at the root, and the rest (more edits, marks, boxes, turns) in drawers one step in.
@MainActor final class DevelopCommands: NSObject {
    private unowned let lab: LabState
    private var model: EditorModel { lab.model }
    /// The photograph the open menu is about, and where it was clicked (the canvas's document).
    private var item: URL?
    private var point: CGPoint?
    private var presets: [PresetFile] = []

    init(lab: LabState) { self.lab = lab }

    func menu(at point: CGPoint?) -> NSMenu? {
        guard lab.workspace == .develop, model.mode == .photo, !model.cropping, model.alert == nil, let item = model.sourceItem else { return nil }
        self.item = item; self.point = point
        // A right-click on a dodge or burn's pin: that mask's own commands.
        if model.retouch.tool == .dodgeBurn, model.canChangeEdits, let i = model.retouch.hoveredPin, model.masks.indices.contains(i) {
            return pinMenu(i)
        }
        // A brush in the hand: its size (and the dodge and burn's feather) at the pointer.
        if model.retouch.brushHeld { return brushMenu() }
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: .darkAqua)
        let summary = model.library.summary(for: item)
        let editing = model.canChangeEdits
        let developed = model.image != nil

        // The root keeps what's reached for at the enlarger; the rest waits one step in, each in its own drawer.
        // The viewing: the zoom about the place clicked, the information and the caption.
        let view = submenu(menu, "View")
        let ratio = model.zoomShown
        add(view, "Fit to Window", #selector(fit), key: "0", on: model.fitImage)
        add(view, "Actual Size", #selector(actualSize), key: "1", modifiers: [.command, .shift], on: !model.fitImage && abs(ratio - 1) < 0.01)
        let zoom = NSMenu()
        for step in CanvasScale.steps {
            let entry = add(zoom, Self.zoomTitle(step), #selector(zoomTo(_:)), on: !model.fitImage && abs(ratio - step) < 0.01 * step)
            entry.representedObject = step
        }
        view.addItem(withTitle: "Zoom", action: nil, keyEquivalent: "").submenu = zoom
        add(view, "Zoom Tool", #selector(toggleLoupe), key: "z", modifiers: [], on: lab.developLoupe)
        view.addItem(.separator())
        add(view, "Photograph Information", #selector(toggleInfo), key: "i", on: lab.infoVisible)
        view.addItem(withTitle: "Caption", action: nil, keyEquivalent: "").submenu = lab.captionCommands.makeMenu()

        add(menu, "Before / After", #selector(beforeAfter), key: "y", modifiers: [], on: model.holdingOriginal, enabled: model.canShowOriginal)
        let compare = submenu(menu, "Compare")
        add(compare, "Before and After, Side by Side", #selector(compareBeforeAfter))
        add(compare, "Films on This Photograph", #selector(compareFilms))
        add(compare, "Recipes on This Photograph", #selector(compareRecipes))
        let versions = add(compare, "Versions", #selector(compareVersions))
        versions.isEnabled = !(model.library.duplicates[item.photoFile] ?? []).isEmpty
        menu.addItem(.separator())

        // The edits: copy, paste, a recipe and the reset at hand; the rest in More Edits.
        add(menu, "Copy Edits", #selector(copyEdits), key: "c", modifiers: [.command, .shift], enabled: editing)
        add(menu, "Paste Edits", #selector(pasteEdits), key: "v", modifiers: [.command, .shift], enabled: editing && model.copiedEdits != nil)
        presets = model.listedPresets
        func recipes(_ title: String, _ action: Selector, in parent: NSMenu) {
            let list = NSMenu()
            for (index, preset) in presets.enumerated() { add(list, preset.name, action).tag = index }
            for entry in RecipeParts.menuItems(model) { list.addItem(entry) }
            let applying = parent.addItem(withTitle: title, action: nil, keyEquivalent: "")
            if editing, model.canChangePresets, !presets.isEmpty { applying.submenu = list } else { applying.isEnabled = false }
        }
        recipes("Apply Recipe", #selector(applyPreset(_:)), in: menu)
        let more = submenu(menu, "More Edits")
        add(more, "Copy Edits…", #selector(copyEditsChoosing), key: "c", modifiers: [.command, .shift, .option], enabled: editing)
        add(more, "Paste from Previous", #selector(pasteFromPrevious), key: "v", modifiers: [.command, .shift, .option], enabled: editing && model.previousEdits != nil)
        more.addItem(.separator())
        for entry in RecipeParts.autoItems(model, targets: [item], several: "", enabled: editing) { more.addItem(entry) }
        recipes("Apply Recipe with Auto WB & Exposure", #selector(applyPresetAdapting(_:)), in: more)
        // The photographer's own Grain and Halation presets, that section alone, as on the contact sheet.
        for section in PresetSection.allCases {
            let list = NSMenu()
            for preset in SectionPresets.shared.list(section) {
                list.addItem(ClosureMenuItem(preset.name) { [model] in model.labApplySection(preset, section, to: [item]) })
            }
            let applying = more.addItem(withTitle: "Apply \(section.title)", action: nil, keyEquivalent: "")
            if editing, list.numberOfItems > 0 { applying.submenu = list } else { applying.isEnabled = false }
        }
        more.addItem(.separator())
        add(more, "New Version (Virtual Copy)", #selector(duplicate), key: "d", enabled: editing)
        add(menu, "Reset Edits", #selector(resetEdits), key: "r", modifiers: [.command, .shift], enabled: editing)
        menu.addItem(.separator())

        // The marks on the contact sheet, the boxes it goes in, and the frame's turns and crop.
        let marks = submenu(menu, "Marks")
        let keys = lab.keys
        add(marks, "Pick", #selector(pick), key: keys.key(.pick), modifiers: [], on: summary.flag == .pick)
        add(marks, "Reject", #selector(reject), key: keys.key(.reject), modifiers: [], on: summary.flag == .reject)
        add(marks, "Clear the Mark", #selector(unmark), key: keys.key(.unmark), modifiers: [], enabled: summary.flag != nil)
        marks.addItem(.separator())
        marks.addItem(.sectionHeader(title: "Rating"))
        for stars in 0...5 {
            let entry = add(marks, stars == 0 ? "None" : String(repeating: "★", count: stars), #selector(rate(_:)), key: "\(stars)", modifiers: [], on: summary.rating == stars)
            entry.tag = stars
        }
        if ColorLabel.inInterface {
            marks.addItem(.separator())
            marks.addItem(lab.labelMenuItem(for: [item]))
        }
        let boxes = submenu(menu, "Boxes & Rolls")
        for entry in lab.boxItems(for: [item.photoFile]) { boxes.addItem(entry) }
        let turns = submenu(menu, "Rotate & Crop")
        add(turns, "Rotate Left", #selector(rotateLeft), key: "r", modifiers: [.command, .option], enabled: developed)
        add(turns, "Rotate Right", #selector(rotateRight), key: "r", enabled: developed)
        add(turns, "Crop and Straighten", #selector(crop), key: "r", modifiers: [], enabled: developed)
        add(turns, "Straighten Automatically", #selector(autoStraighten), enabled: developed)
        menu.addItem(.separator())

        add(menu, model.exportTitle, #selector(export), key: "e", modifiers: [.command, .shift], enabled: model.canExport)
        add(menu, "Show in Finder", #selector(reveal))
        menu.addItem(.separator())
        add(menu, "Remove…", #selector(remove), enabled: model.canDelete)
        return menu
    }

    /// The mask whose pin was right-clicked.
    private var pin: Int?

    private func pinMenu(_ i: Int) -> NSMenu {
        pin = i
        model.retouch.selectedMask = i
        let mask = model.masks[i]
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: .darkAqua)
        add(menu, "Duplicate", #selector(duplicatePin), enabled: mask.kind != .edges)
        add(menu, "Invert", #selector(invertPin), key: "'", modifiers: [], on: mask.invert)
        add(menu, "On", #selector(switchPin), on: mask.enabled)
        menu.addItem(.separator())
        add(menu, "Delete", #selector(deletePin), key: "\u{8}", modifiers: [])
        return menu
    }
    @objc private func duplicatePin() { if let pin { model.retouch.duplicateMask(pin) } }
    @objc private func invertPin() { if let pin { model.retouch.change(pin, action: "Invert") { $0.invert.toggle() } } }
    @objc private func switchPin() { if let pin { model.retouch.change(pin) { $0.enabled.toggle() } } }
    @objc private func deletePin() {
        guard let pin else { return }
        model.retouch.selectedMask = pin
        model.retouch.removeSelectedMask()
    }

    /// The brush's settings where the right-click was: sliders in the menu, as in the panel.
    private func brushMenu() -> NSMenu {
        let retouch = model.retouch
        let menu = NSMenu()
        menu.autoenablesItems = false
        menu.appearance = NSAppearance(named: .darkAqua)
        menu.delegate = self
        let spotting = retouch.tool == .spotting
        // Sizes on a log scale, as a hand feels them; shown as the brush's width in a share of the long side.
        let size = spotting ? retouch.spotSize : retouch.handSize
        let range = spotting ? (0.001, 0.1) : (0.004, 0.3)
        menu.addItem(BrushMenuSlider.item(title: "Size", value: log(size), range: log(range.0)...log(range.1),
                                          text: { String(format: "%.1f%%", exp($0) * 200) }) { [weak self] v in
            guard let self else { return }
            let r = self.model.retouch
            if r.tool == .spotting {
                if r.brush == .spot, let i = r.selectedSpot, self.model.spots.indices.contains(i) {
                    if self.model.interactionStart == nil { self.model.beginInteraction() }
                    var spots = self.model.spots
                    spots[i].radius = exp(v)
                    self.model.setSpots(spots)
                }
                r.spotSize = exp(v)
            } else {
                r.handSize = exp(v)
            }
        })
        if !spotting {
            menu.addItem(BrushMenuSlider.item(title: "Feather", value: DodgeBurnSection.height(of: retouch.brushFeather), range: 0...100,
                                              text: { "\(Int($0.rounded()))" }) { [weak self] v in
                guard let self else { return }
                let r = self.model.retouch
                if let i = r.selectedMask, self.model.masks.indices.contains(i), self.model.masks[i].kind == .hand, self.model.interactionStart == nil {
                    self.model.beginInteraction()
                }
                r.setBrushFeather(DodgeBurnSection.feather(v), action: nil)
            })
        }
        return menu
    }

    /// A drawer one step in: its entries are enabled as they're made, like the root's.
    private func submenu(_ menu: NSMenu, _ title: String) -> NSMenu {
        let inner = NSMenu(title: title)
        inner.autoenablesItems = false
        menu.addItem(withTitle: title, action: nil, keyEquivalent: "").submenu = inner
        return inner
    }

    @discardableResult private func add(_ menu: NSMenu, _ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = .command,
                                        on: Bool = false, enabled: Bool = true) -> NSMenuItem {
        // Set here, as the menu is made: nothing validates it again.
        menu.autoenablesItems = false
        let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key == "\r" || key == " " ? "" : key)
        entry.keyEquivalentModifierMask = modifiers
        entry.target = self
        entry.state = on ? .on : .off
        entry.isEnabled = enabled
        return entry
    }

    static func zoomTitle(_ ratio: CGFloat) -> String {
        if ratio >= 1 { return "\(Int((ratio * 100).rounded())) %" }
        let percent = ratio * 100
        // An eighth is 12.5 %; a third and two thirds are said whole.
        return abs(percent * 2 - (percent * 2).rounded()) < 0.01 && percent != percent.rounded() ? String(format: "%.1f %%", percent) : "\(Int(percent.rounded())) %"
    }

    private var targets: [URL] { item.map { [$0] } ?? [] }

    @objc private func fit() { model.zoom(fit: true) }
    @objc private func actualSize() { model.canvasScale.zoom(to: 1, at: point) }
    @objc private func zoomTo(_ sender: NSMenuItem) { if let step = sender.representedObject as? CGFloat { model.canvasScale.zoom(to: step, at: point) } }
    @objc private func toggleLoupe() { lab.developLoupe.toggle() }
    @objc private func copyEdits() { model.copyEdits(from: item) }
    @objc private func copyEditsChoosing() { model.copyEditsChoosing() }
    @objc private func pasteEdits() { model.pasteEdits(onto: targets) }
    @objc private func pasteFromPrevious() { model.pasteFromPrevious(onto: targets) }
    @objc private func applyPreset(_ sender: NSMenuItem) { if presets.indices.contains(sender.tag) { model.labApply(presets[sender.tag], to: targets) } }
    @objc private func applyPresetAdapting(_ sender: NSMenuItem) { if presets.indices.contains(sender.tag) { model.labApply(presets[sender.tag], to: targets, adapting: true) } }
    @objc private func resetEdits() { model.resetEdits(of: targets) }
    @objc private func duplicate() { model.duplicate(targets) }
    @objc private func beforeAfter() { model.holdOriginal(!model.holdingOriginal) }
    @objc private func compareBeforeAfter() { compare(.beforeAfter) }
    @objc private func compareFilms() { compare(.films) }
    @objc private func compareRecipes() { compare(.recipes) }
    @objc private func compareVersions() { compare(.versions) }
    private func compare(_ kind: CompareSetup.Kind) {
        guard let item else { return }
        lab.compare.items = [item]
        lab.show(.compare)
        lab.compareModel.setKind(kind)
    }
    @objc private func pick() { toggle(.pick) }
    @objc private func reject() { toggle(.reject) }
    private func toggle(_ flag: PhotoSidecar.Flag) {
        guard let item else { return }
        model.setFlag(model.library.summary(for: item).flag == flag ? nil : flag, targets: [item])
    }
    @objc private func unmark() { model.setFlag(nil, targets: targets) }
    @objc private func rate(_ sender: NSMenuItem) { model.setRating(sender.tag, targets: targets) }
    @objc private func rotateLeft() { model.quarterTurn(clockwise: false) }
    @objc private func rotateRight() { model.quarterTurn(clockwise: true) }
    @objc private func crop() { model.beginCrop() }
    @objc private func autoStraighten() { model.autoStraighten() }
    @objc private func toggleInfo() { lab.infoVisible.toggle() }
    @objc private func export() { model.exportPanel() }
    @objc private func reveal() { NSWorkspace.shared.activateFileViewerSelecting(targets.map(\.photoFile)) }
    @objc private func remove() { lab.requestRemove(targets) }
}

// MARK: The photograph's metadata

/// Everything the file says about itself, in the order it's read on the panel: read from its tags, never written.
struct PhotoMetadata: Equatable, Sendable {
    struct Row: Equatable, Sendable, Identifiable {
        var label: String
        var value: String
        var id: String { label }
    }
    struct Section: Equatable, Sendable, Identifiable {
        var title: String
        var rows: [Row]
        var id: String { title }
    }
    var sections: [Section] = []

    nonisolated static func read(_ url: URL) -> PhotoMetadata {
        let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary)
        let properties = source.flatMap { CGImageSourceCopyPropertiesAtIndex($0, 0, nil) as? [CFString: Any] } ?? [:]
        let kind = (source.flatMap { CGImageSourceGetType($0) } as String?).flatMap { UTType($0)?.localizedDescription }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        return PhotoMetadata(properties: properties, url: url, kind: kind, bytes: values?.fileSize, modified: values?.contentModificationDate)
    }

    init(properties: [CFString: Any], url: URL? = nil, kind: String? = nil, bytes: Int? = nil, modified: Date? = nil) {
        let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let aux = properties[kCGImagePropertyExifAuxDictionary] as? [CFString: Any] ?? [:]
        let gps = properties[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]
        let iptc = properties[kCGImagePropertyIPTCDictionary] as? [CFString: Any] ?? [:]
        let dng = properties[kCGImagePropertyDNGDictionary] as? [CFString: Any] ?? [:]
        let facts = PhotoFacts(properties: properties)
        func number(_ value: Any?) -> Double? {
            guard let value = (value as? [Any])?.first ?? value, let number = (value as? NSNumber)?.doubleValue, number.isFinite else { return nil }
            return number
        }
        func text(_ value: Any?) -> String? {
            let string = (value as? String) ?? (value as? [String])?.joined(separator: ", ") ?? (value as? NSNumber)?.stringValue
            guard let trimmed = string?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
            return trimmed
        }
        func short(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(0...1))) }
        func day(_ date: Date) -> String {
            date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year().hour().minute().second().locale(Locale(identifier: "en_GB")))
        }
        var sections: [Section] = []
        func section(_ title: String, _ rows: [(String, String?)]) {
            let present = rows.compactMap { row in row.1.map { Row(label: row.0, value: $0) } }
            if !present.isEmpty { sections.append(Section(title: title, rows: present)) }
        }

        var size: String?
        if let pixels = facts.pixels {
            let megapixels = pixels.width * pixels.height / 1_000_000
            size = "\(Int(pixels.width)) × \(Int(pixels.height))  (\(megapixels >= 10 ? String(format: "%.0f", megapixels) : String(format: "%.1f", megapixels)) MP)"
        }
        section("File", [
            ("Name", url?.lastPathComponent),
            ("Kind", kind),
            ("Size", bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }),
            ("Dimensions", size),
            ("Bit Depth", number(properties[kCGImagePropertyDepth]).map { "\(Int($0)) bits per channel" }),
            ("Colour Profile", text(properties[kCGImagePropertyProfileName])),
            ("Folder", url?.deletingLastPathComponent().path),
        ])

        section("Camera", [
            ("Camera", facts.camera),
            ("Lens", facts.lens),
            ("Body Serial", text(exif[kCGImagePropertyExifBodySerialNumber]) ?? text(aux[kCGImagePropertyExifAuxSerialNumber]) ?? text(dng[kCGImagePropertyDNGCameraSerialNumber])),
            ("Lens Serial", text(exif[kCGImagePropertyExifLensSerialNumber]) ?? text(aux[kCGImagePropertyExifAuxLensSerialNumber])),
            ("Firmware", text(tiff[kCGImagePropertyTIFFSoftware])),
        ])

        var focal35: String?
        if let equivalent = number(exif[kCGImagePropertyExifFocalLenIn35mmFilm]), equivalent > 0, equivalent != facts.focalLength { focal35 = "\(short(equivalent)) mm" }
        var bias: String?
        if let value = number(exif[kCGImagePropertyExifExposureBiasValue]) {
            bias = abs(value) < 0.005 ? "0 EV" : String(format: "%+.2f EV", value).replacingOccurrences(of: ".00", with: "").replacingOccurrences(of: "-", with: "−")
        }
        let programs = [1: "Manual", 2: "Program", 3: "Aperture Priority", 4: "Shutter Priority", 5: "Creative", 6: "Action", 7: "Portrait", 8: "Landscape"]
        let meterings = [1: "Average", 2: "Centre-Weighted", 3: "Spot", 4: "Multi-Spot", 5: "Multi-Segment", 6: "Partial"]
        var flash: String?
        if let value = number(exif[kCGImagePropertyExifFlash]) { flash = Int(value) & 1 == 1 ? "Fired" : "Did Not Fire" }
        var balance: String?
        if let value = number(exif[kCGImagePropertyExifWhiteBalance]) { balance = Int(value) == 0 ? "Auto" : "Manual" }
        section("Exposure", [
            ("Shutter Speed", facts.exposure.map { $0 < 1 ? "\(PhotoFacts.shutter($0)) s" : PhotoFacts.shutter($0) }),
            ("Aperture", facts.aperture.map { "f/\(short($0))" }),
            ("ISO", facts.iso.map { "\(Int($0.rounded()))" }),
            ("Focal Length", facts.focalLength.map { "\(short($0)) mm" }),
            ("In 35 mm", focal35),
            ("Compensation", bias),
            ("Mode", number(exif[kCGImagePropertyExifExposureProgram]).flatMap { programs[Int($0)] }),
            ("Metering", number(exif[kCGImagePropertyExifMeteringMode]).flatMap { meterings[Int($0)] }),
            ("White Balance", balance),
            ("Flash", flash),
        ])

        var taken = facts.date.map(day)
        if taken != nil, let offset = text(exif[kCGImagePropertyExifOffsetTimeOriginal]) { taken! += "  (UTC\(offset))" }
        section("Date", [("Taken", taken), ("File Changed", modified.map(day))])

        section("Author", [
            ("Artist", text(tiff[kCGImagePropertyTIFFArtist]) ?? text(iptc[kCGImagePropertyIPTCByline])),
            ("Copyright", text(tiff[kCGImagePropertyTIFFCopyright]) ?? text(iptc[kCGImagePropertyIPTCCopyrightNotice])),
            ("Title", text(iptc[kCGImagePropertyIPTCObjectName])),
            ("Description", text(tiff[kCGImagePropertyTIFFImageDescription]) ?? text(iptc[kCGImagePropertyIPTCCaptionAbstract])),
            ("Keywords", text(iptc[kCGImagePropertyIPTCKeywords])),
        ])

        var place: String?
        if let latitude = number(gps[kCGImagePropertyGPSLatitude]), let longitude = number(gps[kCGImagePropertyGPSLongitude]) {
            let north = (gps[kCGImagePropertyGPSLatitudeRef] as? String) ?? "N", east = (gps[kCGImagePropertyGPSLongitudeRef] as? String) ?? "E"
            place = String(format: "%.5f° %@, %.5f° %@", latitude, north, longitude, east)
        }
        var altitude: String?
        if let metres = number(gps[kCGImagePropertyGPSAltitude]) {
            let below = number(gps[kCGImagePropertyGPSAltitudeRef]) == 1
            altitude = "\(below ? "−" : "")\(Int(metres.rounded())) m"
        }
        section("Place", [("Coordinates", place), ("Altitude", altitude)])
        self.sections = sections
    }

    /// The whole of it as text, for the pasteboard.
    var text: String {
        sections.map { section in ([section.title.uppercased()] + section.rows.map { "\($0.label): \($0.value)" }).joined(separator: "\n") }.joined(separator: "\n\n")
    }
}

/// The open photograph's metadata on a pane of glass at the canvas's top left (View › Photograph Information, ⌘I,
/// the toolbar's i): what the camera recorded, to read and to copy.
struct PhotoInfoPanel: View {
    let model: EditorModel
    let grid: Bool
    @State private var metadata: PhotoMetadata?
    @State private var read: URL?
    static let width: CGFloat = 292, margin: CGFloat = 10

    var body: some View {
        let lab = model.lab
        let file = model.sourceItem?.photoFile
        // Develop's own: Print shows the print's panel only.
        let shown = lab.infoVisible && !grid && !model.imageOnly && !model.cropping && file != nil && lab.workspace != .print
        ZStack(alignment: .topLeading) {
            if shown {
                VStack(alignment: .leading, spacing: 0) {
                    header
                    Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                    // As tall as what it says; it scrolls only when the canvas is shorter.
                    FittingScroll { VStack(alignment: .leading, spacing: 0) { rows } }
                }
                .frame(width: Self.width)
                .background(Color.black.opacity(0.28))
                .clipShape(RoundedRectangle(cornerRadius: Theme.Radius.floating, style: .continuous))
                .glass(RoundedRectangle(cornerRadius: Theme.Radius.floating, style: .continuous))
                .shadow(color: .black.opacity(0.35), radius: 18, y: 6)
                .padding(Self.margin)
                .environment(\.colorScheme, .dark)
                .transition(.move(edge: .leading).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Photograph Information")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: 0.2), value: shown)
        // A fitted photograph keeps clear of it; a zoomed one runs under it.
        .onAppear { model.canvasScale.leadingObstruction = shown ? Self.width + 2 * Self.margin : 0 }
        .onChange(of: shown) { _, shown in model.canvasScale.leadingObstruction = shown ? Self.width + 2 * Self.margin : 0 }
        .task(id: shown ? file : nil) {
            guard shown, let file else { return }
            if read != file { metadata = nil }
            let fresh = await Task.detached(priority: .userInitiated) { PhotoMetadata.read(file) }.value
            guard !Task.isCancelled else { return }
            metadata = fresh; read = file
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            CapsLabel("Information", size: 10.5, color: Theme.paper)
            Spacer(minLength: 8)
            QIconButton(symbol: "doc.on.doc", help: "Copy all of it as text") {
                guard let metadata else { return }
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(metadata.text, forType: .string)
            }
            QIconButton(symbol: "xmark", help: "Close (⌘I)") { model.lab.infoVisible = false }
        }
        .padding(.leading, 16).padding(.trailing, 8).frame(height: 38)
    }

    @ViewBuilder private var rows: some View {
        // What the photograph says in words, editable: label, title, caption, keywords.
        PhotoWordsEditor(model: model)
            .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1).padding(.horizontal, 16).padding(.top, 10)
        if let metadata {
            VStack(alignment: .leading, spacing: 14) {
                if metadata.sections.isEmpty {
                    Text("This file says nothing about itself.").font(Theme.caps(12)).foregroundStyle(Theme.dim)
                }
                ForEach(metadata.sections) { section in
                    VStack(alignment: .leading, spacing: 5) {
                        CapsLabel(section.title, size: 9.5)
                        ForEach(section.rows) { row in
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text(row.label).font(Theme.caps(11.5, weight: .regular)).foregroundStyle(Color(white: 0.62))
                                    .frame(width: 92, alignment: .leading)
                                Text(row.value).font(Theme.value(11.5)).foregroundStyle(Theme.paper)
                                    .textSelection(.enabled)
                                    .lineLimit(row.label == "Folder" ? 2 : 4).truncationMode(.middle)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .help(row.value)
                            }
                            .accessibilityElement(children: .combine)
                        }
                    }
                }
            }
            .padding(.horizontal, 16).padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Reading…").font(Theme.caps(12)).foregroundStyle(Theme.dim)
            }
            .padding(16)
        }
    }
}


extension DevelopCommands: NSMenuDelegate {
    /// The brush's menu closed: a feather or spot size changed in it is one undo step.
    func menuDidClose(_ menu: NSMenu) {
        guard model.interactionStart != nil else { return }
        model.endInteraction(action: model.retouch.tool == .spotting ? "Spot Size" : "Softness")
    }
}

/// A slider in a menu: its title, the slider, and the value as words.
@MainActor final class BrushMenuSlider: NSView {
    private let slider: NSSlider
    private let value = NSTextField(labelWithString: "")
    private let text: (Double) -> String
    private let changed: (Double) -> Void

    static func item(title: String, value: Double, range: ClosedRange<Double>, text: @escaping (Double) -> String,
                     changed: @escaping (Double) -> Void) -> NSMenuItem {
        let item = NSMenuItem()
        item.view = BrushMenuSlider(title: title, value: value, range: range, text: text, changed: changed)
        return item
    }

    private init(title: String, value start: Double, range: ClosedRange<Double>, text: @escaping (Double) -> String,
                 changed: @escaping (Double) -> Void) {
        slider = NSSlider(value: start, minValue: range.lowerBound, maxValue: range.upperBound, target: nil, action: nil)
        self.text = text
        self.changed = changed
        super.init(frame: NSRect(x: 0, y: 0, width: 240, height: 28))
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12)
        value.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        value.textColor = .secondaryLabelColor
        value.alignment = .right
        value.stringValue = text(start)
        slider.isContinuous = true
        slider.controlSize = .small
        slider.target = self
        slider.action = #selector(moved)
        for view in [label, slider, value] as [NSView] { view.translatesAutoresizingMaskIntoConstraints = false; addSubview(view) }
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 14),
            label.widthAnchor.constraint(equalToConstant: 52),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            slider.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 4),
            slider.centerYAnchor.constraint(equalTo: centerYAnchor),
            value.leadingAnchor.constraint(equalTo: slider.trailingAnchor, constant: 6),
            value.widthAnchor.constraint(equalToConstant: 44),
            value.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            value.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }
    required init?(coder: NSCoder) { nil }

    @objc private func moved() {
        value.stringValue = text(slider.doubleValue)
        changed(slider.doubleValue)
    }
}
