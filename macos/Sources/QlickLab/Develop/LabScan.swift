// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// A photograph the lab has already scanned, inverted and graded (a TIFF or a JPEG): a print to be made again, not a
/// negative to develop. Declared by hand, at the import or on photographs already here, and changed back the same way.
/// The engine keeps it from every film setting (`reprint.rs`); its own settings live in `reprint.*`.
enum ScanKind: String, CaseIterable, Codable, Sendable {
    case off, color, blackAndWhite = "black_and_white"

    static let path = "reprint.kind"

    var title: String {
        switch self {
        case .off: "Photograph"
        case .color: "Colour Lab Scan"
        case .blackAndWhite: "Black & White Lab Scan"
        }
    }
    /// What a menu offers: what the picture is, and what the lab does with it.
    var choice: String { title + (self == .off ? ", Developed on Film" : ", Retouched Only") }
    var tone: String { self == .blackAndWhite ? "Black & White" : "Colour" }
    /// What the information lines say of the photograph.
    var name: String { self == .blackAndWhite ? "Lab scan, black & white" : "Lab scan" }

    /// How far a picture's colours stand from its own cast, 0 to 255: a black and white print, however warm its scan,
    /// has one tint and next to no spread.
    static func colorSpread(_ image: CGImage) -> Double? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        let count = Double(width * height)
        let casts = (0..<width * height).map { i -> (Double, Double) in
            let green = Double(pixels[i * 4 + 1])
            return (Double(pixels[i * 4]) - green, Double(pixels[i * 4 + 2]) - green)
        }
        let mean = casts.reduce((0.0, 0.0)) { ($0.0 + $1.0, $0.1 + $1.1) }
        let (red, blue) = (mean.0 / count, mean.1 / count)
        return casts.reduce(0) { $0 + hypot($1.0 - red, $1.1 - blue) } / count
    }
    /// Under it, black and white: real scans measured 2 in black and white, 12 and more in colour.
    static let graySpread = 6.0

    /// The settings of a scan in colour alone.
    private static let colors: Set<String> = ["warmth", "tint", "color_boost", "saturation", "curve_red", "curve_green", "curve_blue",
                                              "mixer_hue", "mixer_saturation", "mixer_luminance"]

    /// Whether a scan's `params` change its picture: a slider, a curve, a colour, a mark, a turn.
    static func touched(_ params: JSONValue) -> Bool {
        func moved(_ value: JSONValue) -> Bool {
            switch value {
            case .number(let v): v != 0
            case .array(let lanes): lanes.contains(where: moved)
            case .object(let keys): keys.values.contains(where: moved)
            default: false
            }
        }
        if case .object(let settings) = params["reprint"] {
            let curves = Set(CurvePlace.scan.paths), grey = settings["kind"]?.string == ScanKind.blackAndWhite.rawValue
            for (key, value) in settings where key != "kind" {
                // What a scan was given in colour waits there, unused, in black and white.
                if grey, colors.contains(key) { continue }
                if grey, key == "keys" { if moved(value["d"]) { return true }; continue }
                if curves.contains("reprint." + key) ? value != .null && value != PointCurve.straight : moved(value) { return true }
            }
        }
        if params["io.rotate_cw"].double != 0 { return true }
        return ["spotting", "dodge_burn"].contains { section in
            guard case .object(let lists) = params[section] else { return false }
            return lists.values.contains { !$0.array.isEmpty }
        }
    }

    /// A RAW is a camera's: only a finished picture can be a lab's scan.
    static func suits(_ photo: URL) -> Bool { !EditorModel.rawExtensions.contains(photo.photoFile.pathExtension.lowercased()) }
}

extension EditState {
    /// What the photograph was declared as.
    var scan: ScanKind { ScanKind(rawValue: params[ScanKind.path].string) ?? .off }
    var isScan: Bool { scan != .off }

    /// Changed by hand: a scan only declared one isn't.
    var touched: Bool { !isScan || crop != CropSettings() || border != BorderSettings() || ScanKind.touched(params) }

    /// What an exported file's name says it's developed on.
    var fileTag: String { isScan ? "lab_scan" : film }

    /// Declared as `kind`. A scan keeps the film and the settings it had underneath, unused, for the day it's
    /// changed back; back to None, its own settings go.
    func declared(_ kind: ScanKind, defaults: JSONValue) -> EditState {
        var next = self
        if !isScan || kind == .off, defaults["reprint"] != .null { next.params["reprint"] = defaults["reprint"] }
        next.params[ScanKind.path] = .string(kind.rawValue)
        if kind != .off { next.brightnessMatch = nil }
        return next
    }

    /// Without Match camera brightness, which a declaration takes away.
    var unmatched: EditState { var state = self; state.brightnessMatch = nil; return state }

    /// The parts of a scan's edits that aren't its development: where it's cut, how it's framed and written, what was
    /// mended on it.
    private static let scanSections: Set<String> = ["reprint", "spotting", "dodge_burn"]
    private static let filmKeys: Set<String> = ["raw_white_balance", "as_shot_exposure", "scan_film", "no_film"]

    /// This state as a change to `base`: whatever made it (a recipe, a film, pasted edits, a meter), a scan stays the
    /// scan it was declared, with nothing of a film's on it, and no other photograph becomes one.
    func keepingScan(of base: EditState) -> EditState {
        guard base.isScan else {
            guard params["reprint"] != base.params["reprint"], base.params["reprint"] != .null else { return self }
            var next = self
            next.params["reprint"] = base.params["reprint"]
            return next
        }
        var next = self
        next.film = base.film; next.paper = base.paper; next.brightnessMatch = nil
        guard case .object(let changed) = params, case .object(var kept) = base.params else { return next }
        for section in Self.scanSections { if let values = changed[section] { kept[section] = values } }
        if case .object(let io)? = changed["io"], case .object(var own)? = kept["io"] {
            for (key, value) in io where !Self.filmKeys.contains(key) { own[key] = value }
            kept["io"] = .object(own)
        }
        next.params = .object(kept)
        next.params[ScanKind.path] = .string(base.scan.rawValue)
        return next
    }
}

extension EditorModel {
    /// The open photograph, as declared.
    var scanKind: ScanKind { ScanKind(rawValue: value(ScanKind.path).string) ?? .off }
    var isScan: Bool { scanKind != .off }

    /// What `items` are declared as when they all say the same, for a menu's tick; from the index the lab holds, so
    /// a menu never waits on a disk; nil too while one of them isn't read yet.
    func scanKind(of items: [URL]) -> ScanKind? {
        guard items.allSatisfy({ $0 == sourceItem || library.knows($0) }) else { return nil }
        let kinds = Set(items.map { $0 == sourceItem ? state.scan : library.summary(for: $0).scan })
        return kinds.count == 1 ? kinds.first : nil
    }

    /// Whether every one of `items` is a lab's scan: what develops a film has nothing to do on them.
    func onlyScans(_ items: [URL]) -> Bool {
        guard let kind = scanKind(of: items) else { return !items.isEmpty && items.allSatisfy { ($0 == sourceItem ? state.scan : library.summary(for: $0).scan) != .off } }
        return kind != .off
    }

    /// Declares `items` a lab's scans, in colour or in black and white, or not scans any more, as one undo step. RAWs
    /// among them stay as they are.
    func declareScan(_ kind: ScanKind, of items: [URL]) {
        guard canChangeOthers, !items.isEmpty else { return }
        let photos = items.filter(ScanKind.suits), raws = items.count - photos.count
        let left = raws == 0 ? nil : raws == 1 ? "1 RAW left as it is" : "\(raws) RAWs left as they are"
        func note(_ count: Int) {
            libraryNote = LibraryNote(text: kind.choice, detail: left, count: count,
                                      serial: (libraryNote?.serial ?? 0) + 1)
        }
        guard !photos.isEmpty else {
            libraryNote = LibraryNote(text: "A RAW isn’t a lab’s scan", count: items.count, serial: (libraryNote?.serial ?? 0) + 1)
            return
        }
        let action = "Treat As \(kind.title)"
        if let open = sourceItem, photos == [open] {
            apply(state.declared(kind, defaults: defaults), action: action, declaring: true)
            note(1)
            return
        }
        inTurn(photos, once: true) { [weak self] in
            guard let self else { return }
            defer { self.backgroundWork = nil }
            let onScreen = self.thumbnailsOnScreen, defaults = self.defaults
            let ordered = photos.filter { onScreen.contains($0) } + photos.filter { !onScreen.contains($0) }
            let changes = await self.changeEditsInBatches(ordered, title: "Declaring Lab Scans", declaring: true) { _, base in
                base.declared(kind, defaults: defaults)
            }
            self.registerSidecarUndo(changes, action: action)
            note(photos.count)
        }
    }

    /// Sets the open scan's black or white point: at `point`, what the eyedropper clicked, or without one, read by the
    /// helper on the whole picture (the film's edge for the black).
    func readScanPoint(_ target: LabState.Eyedropper, at point: CGPoint? = nil) {
        guard isScan, target != .balance, let source, let engine, canChangeEdits else { NSSound.beep(); return }
        let generation = sourceGeneration, black = target == .black
        var command: [String: JSONValue] = [
            "command": EngineCommand.scanPoints.json, "input": .string(source.path), "source_generation": .number(Double(generation)),
            "params": renderState.params,
        ]
        if let point { command["x"] = .number(Double(point.x)); command["y"] = .number(Double(point.y)) }
        Task {
            do {
                let (_, result) = try await engine.request(command)
                guard self.sourceGeneration == generation else { return }
                let read = result[black ? "black" : "white"]
                guard ScanControls.level(read) <= 0.5 else {
                    self.error = black ? "That point is too light to be black" : "That point is too dark to be white"
                    return
                }
                self.set(black ? ScanControls.blackPoint : ScanControls.whitePoint, ScanControls.point(read))
                self.lab.pickingWhite = false
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// The saved Lab Scan settings that have a scan to go on among `items`.
    func scanPresets(for items: [URL]) -> [(section: PresetSection, preset: SectionPreset)] {
        let kinds = Set(items.map { $0 == sourceItem ? state.scan : library.summary(for: $0).scan })
        return ScanKind.allCases.filter(kinds.contains).compactMap(PresetSection.init).flatMap { section in
            SectionPresets.shared.list(section).map { (section, $0) }
        }
    }

    /// The Treat As menu: a photograph to develop, or a lab's scan in colour or in black and white, ticked at what the photographs are.
    func scanMenuItems(for targets: [URL]) -> [NSMenuItem] {
        let current = scanKind(of: targets)
        return ScanKind.allCases.map { kind in
            ClosureMenuItem(kind.choice, checked: current == kind) { [weak self] in self?.declareScan(kind, of: targets) }
        }
    }

    /// The same, as one entry with its submenu.
    func scanMenuItem(for targets: [URL], several: String = "") -> NSMenuItem {
        let entry = NSMenuItem(title: "Treat As" + several, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in scanMenuItems(for: targets) { menu.addItem(item) }
        if canChangeOthers, targets.contains(where: ScanKind.suits) { entry.submenu = menu } else { entry.isEnabled = false }
        return entry
    }
}
