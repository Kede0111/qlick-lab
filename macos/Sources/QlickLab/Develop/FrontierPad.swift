// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The keys of the Frontier's own board: a click less or more of cyan, magenta, yellow and density, three of density at
/// once, density back to neutral, the colours back to none; and the
/// photograph balanced, levelled, cropped to its film's edges, or the one before or after.
enum FrontierKey: String, CaseIterable, Codable, Sendable {
    case lessCyan, lessMagenta, lessYellow
    case moreCyan, moreMagenta, moreYellow
    case lessDensity, neutral, moreDensity
    case lessDensity3, moreDensity3, noColor
    case previous, next, straighten, filmEdges, autoWhiteBalance

    /// The channel it presses (cyan, magenta, yellow, density), and by how many clicks.
    var press: (channel: Int, clicks: Double)? {
        switch self {
        case .lessCyan: (0, -1)
        case .moreCyan: (0, 1)
        case .lessMagenta: (1, -1)
        case .moreMagenta: (1, 1)
        case .lessYellow: (2, -1)
        case .moreYellow: (2, 1)
        case .lessDensity: (3, -1)
        case .moreDensity: (3, 1)
        case .lessDensity3: (3, -3)
        case .moreDensity3: (3, 3)
        case .neutral, .noColor, .previous, .next, .straighten, .filmEdges, .autoWhiteBalance: nil
        }
    }

    /// As on its cap.
    var label: String {
        switch self {
        case .lessCyan: "−C"
        case .lessMagenta: "−M"
        case .lessYellow: "−Y"
        case .moreCyan: "+C"
        case .moreMagenta: "+M"
        case .moreYellow: "+Y"
        case .lessDensity: "−D"
        case .neutral: "N"
        case .moreDensity: "+D"
        case .lessDensity3: "−3D"
        case .moreDensity3: "+3D"
        case .noColor: "CMY 0"
        case .previous: "◁"
        case .next: "▷"
        case .straighten: "⌖"
        case .filmEdges: "⛶"
        case .autoWhiteBalance: "AWB"
        }
    }

    var title: String {
        switch self {
        case .lessCyan: "Less cyan"
        case .lessMagenta: "Less magenta"
        case .lessYellow: "Less yellow"
        case .moreCyan: "More cyan"
        case .moreMagenta: "More magenta"
        case .moreYellow: "More yellow"
        case .lessDensity: "Less density"
        case .neutral: "Neutral density"
        case .moreDensity: "More density"
        case .lessDensity3: "Less density, 3 clicks"
        case .moreDensity3: "More density, 3 clicks"
        case .noColor: "No colour correction"
        case .previous: "Previous photograph"
        case .next: "Next photograph"
        case .straighten: "Straighten automatically"
        case .filmEdges: "Crop to film edges"
        case .autoWhiteBalance: "Auto white balance"
        }
    }

    /// Done once a press, however long the key is held.
    var once: Bool { self == .filmEdges || self == .autoWhiteBalance }

    /// Whether one key of the keypad can press both: not two of the same channel, and what leaves the photograph or
    /// opens the crop tool goes alone.
    func goes(with other: FrontierKey) -> Bool {
        let alone: Set<FrontierKey> = [.previous, .next, .straighten]
        return !alone.contains(self) && !alone.contains(other) && channels.isDisjoint(with: other.channels)
    }

    private var channels: Set<Int> {
        switch self {
        case .neutral: [3]
        case .noColor: [0, 1, 2]
        default: press.map { [$0.channel] } ?? []
        }
    }

    /// The colour the print takes, as the board's caps say it, muted for the lab's black.
    var tint: Color? {
        switch self {
        case .lessCyan: Color(red: 0.76, green: 0.35, blue: 0.30)
        case .lessMagenta: Color(red: 0.22, green: 0.54, blue: 0.42)
        case .lessYellow: Color(red: 0.27, green: 0.41, blue: 0.72)
        case .moreCyan: Color(red: 0.17, green: 0.57, blue: 0.70)
        case .moreMagenta: Color(red: 0.72, green: 0.31, blue: 0.51)
        case .moreYellow: Color(red: 0.76, green: 0.53, blue: 0.16)
        default: nil
        }
    }

    /// The clicks once it's pressed, `times` over; nil when it changes none of them (black and white has density alone).
    func pressed(_ clicks: [Double], times: Double = 1, colored: Bool = true) -> [Double]? {
        var next = clicks
        if let (channel, step) = press {
            guard colored || channel == 3 else { return nil }
            next[channel] = min(max(clicks[channel] + step * times, -ScannerSettings.keyReach), ScannerSettings.keyReach)
        } else if self == .neutral {
            next[3] = 0
        } else if self == .noColor, colored {
            next.replaceSubrange(0...2, with: [0, 0, 0])
        }
        return next == clicks ? nil : next
    }
}

/// The numeric keypad as the Frontier's board: while it's on, its keys press the Frontier's in Develop.
/// Everywhere else, and once off, they do what they always did. One key turns it on and off, of the keypad or not.
@MainActor @Observable final class FrontierPad {
    /// A key of the keypad, by where it is, whatever the keyboard's language.
    struct PadKey: Identifiable, Sendable {
        let id: UInt16
        let cap: String
        /// Its place, in columns and rows, and how many it spans.
        let column: Int, row: Int
        var columns = 1, rows = 1
    }

    /// The seventeen keys, as they lie.
    nonisolated static let layout: [PadKey] = [
        PadKey(id: 71, cap: "Num", column: 0, row: 0), PadKey(id: 75, cap: "/", column: 1, row: 0), PadKey(id: 67, cap: "*", column: 2, row: 0), PadKey(id: 78, cap: "−", column: 3, row: 0),
        PadKey(id: 89, cap: "7", column: 0, row: 1), PadKey(id: 91, cap: "8", column: 1, row: 1), PadKey(id: 92, cap: "9", column: 2, row: 1), PadKey(id: 69, cap: "+", column: 3, row: 1, rows: 2),
        PadKey(id: 86, cap: "4", column: 0, row: 2), PadKey(id: 87, cap: "5", column: 1, row: 2), PadKey(id: 88, cap: "6", column: 2, row: 2),
        PadKey(id: 83, cap: "1", column: 0, row: 3), PadKey(id: 84, cap: "2", column: 1, row: 3), PadKey(id: 85, cap: "3", column: 2, row: 3), PadKey(id: 76, cap: "↩", column: 3, row: 3, rows: 2),
        PadKey(id: 82, cap: "0", column: 0, row: 4, columns: 2), PadKey(id: 65, cap: ".", column: 2, row: 4)
    ]
    /// The Frontier's own places, and the level, the film's edges and the white balance on keys it leaves free.
    nonisolated static let standard: [UInt16: [FrontierKey]] = [
        89: [.lessCyan], 91: [.lessMagenta], 92: [.lessYellow], 86: [.moreCyan], 87: [.moreMagenta], 88: [.moreYellow],
        83: [.lessDensity], 84: [.neutral], 85: [.moreDensity], 82: [.lessDensity3], 76: [.moreDensity3], 67: [.straighten], 75: [.filmEdges],
        78: [.autoWhiteBalance]
    ]
    /// Written with the keys: those saved without it are from before the white balance had a key.
    private nonisolated static let version = "version"
    nonisolated static let activeKey = "qlick.frontierPad", keysKey = "qlick.frontierPadKeys", classicKey = "qlick.frontierClassic", switchKey = "qlick.frontierPadSwitch"
    /// The key that turns the keypad to the Frontier and back, by where it is, and its cap.
    struct Switch: Equatable, Sendable {
        var code: UInt16
        var cap: String
        static let standard = Switch(code: 71, cap: "Num Lock")
    }

    /// Held down, a key presses again this often, in seconds.
    nonisolated static let repeats = 0.12

    var active: Bool { didSet { defaults.set(active, forKey: Self.activeKey) } }
    /// The keys on screen in black and white, more over less, density in a column of its own; else as on the scanner's
    /// board, with its colours.
    var classic: Bool { didSet { defaults.set(classic, forKey: Self.classicKey) } }
    /// What each key presses, all at once. A key that presses nothing isn't here; the same can be on several.
    private(set) var keys: [UInt16: [FrontierKey]]
    /// Nil when only the menu's command and the icon do it.
    private(set) var toggle: Switch?
    /// What the key held down on the keypad presses, sunk on screen too.
    private(set) var down: [FrontierKey] = []
    @ObservationIgnored private var held: UInt16?
    @ObservationIgnored private var lastPress = 0.0
    @ObservationIgnored private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        active = defaults.bool(forKey: Self.activeKey)
        classic = defaults.bool(forKey: Self.classicKey)
        let saved = defaults.dictionary(forKey: Self.keysKey) as? [String: String]
        keys = saved.map { saved in
            var keys: [UInt16: [FrontierKey]] = [:]
            for (code, names) in saved {
                let pressed = names.split(separator: ",").compactMap { FrontierKey(rawValue: String($0)) }
                if let code = UInt16(code), !pressed.isEmpty { keys[code] = pressed }
            }
            // A key added since they were saved goes to its own place, unless one was put or left empty there.
            for (code, pressed) in Self.standard where !keys.values.contains(where: { !Set($0).isDisjoint(with: pressed) }) {
                let new = saved[String(code)] == nil || (saved[Self.version] == nil && pressed == [.autoWhiteBalance] && keys[code] == nil)
                if new { keys[code] = pressed }
            }
            return keys
        } ?? Self.standard
        if let saved = defaults.string(forKey: Self.switchKey) {
            let parts = saved.split(separator: "|", maxSplits: 1).map(String.init)
            toggle = parts.count == 2 ? UInt16(parts[0]).map { Switch(code: $0, cap: parts[1]) } : nil
        } else {
            // Unless Num Lock was given a key of the Frontier's.
            toggle = keys[Switch.standard.code] == nil ? .standard : nil
        }
        // The switch presses nothing else, not even a key added since.
        if let toggle { keys[toggle.code] = nil }
    }

    /// Gives the switch another key, or none. A key of the keypad then presses nothing else.
    func setToggle(_ key: Switch?) {
        if let key, keys[key.code] != nil { keys[key.code] = nil; save() }
        toggle = key
        if key == .standard { defaults.removeObject(forKey: Self.switchKey) } else { defaults.set(key.map { "\($0.code)|\($0.cap)" } ?? "", forKey: Self.switchKey) }
    }

    /// Whether `event` is the switch's key, alone. A key that types waits while words are typed.
    func isToggle(_ event: NSEvent, typing: Bool) -> Bool {
        guard let toggle, event.keyCode == toggle.code, event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else { return false }
        return !typing || Self.typesNothing(event)
    }

    /// Num Lock and the function keys.
    nonisolated static func typesNothing(_ event: NSEvent) -> Bool {
        event.keyCode == Switch.standard.code || event.charactersIgnoringModifiers?.unicodeScalars.first.map { (0xF704...0xF726).contains($0.value) } ?? false
    }

    /// The key pressed as a switch, or why it can't be: the lab's own single keys stay theirs.
    static func toggle(from event: NSEvent, keys: ShortcutStore, menus: [MenuShortcuts.Command]) -> Result<Switch, ToggleProblem> {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option, .shift]) else { return .failure(.init(words: "One key alone. With ⌘, ⌥ or ⌃, it’s in Shortcuts.")) }
        if event.keyCode == Switch.standard.code { return .success(.standard) }
        if let key = layout.first(where: { $0.id == event.keyCode }) { return .success(Switch(code: key.id, cap: "Keypad \(key.cap)")) }
        guard let typed = event.charactersIgnoringModifiers?.lowercased(), typed.count == 1, let scalar = typed.unicodeScalars.first else { return .failure(.init(words: "This key can’t be used.")) }
        let cap = MenuShortcuts.display(key: typed, flags: [])
        let used = ToggleProblem(words: "“\(cap)” already has a use in the lab.")
        // Esc, Return, Tab, ⌫, the arrows, and the editor's keys that no list holds.
        if scalar.value < 0x20 || scalar.value == 0x7F || (0xF700...0xF703).contains(scalar.value) || scalar.value > 0xF726 || " wyztaf'\\[]".contains(typed) { return .failure(used) }
        if ShortcutStore.reserved.contains(typed) || SheetAction.allCases.contains(where: { keys.key($0) == typed }) { return .failure(used) }
        if let menu = menus.first(where: { $0.item.keyEquivalent.lowercased() == typed && $0.item.keyEquivalentModifierMask.isDisjoint(with: [.command, .control, .option]) }) {
            return .failure(.init(words: "“\(cap)” is already: \(menu.title)."))
        }
        return .success(Switch(code: event.keyCode, cap: cap))
    }

    struct ToggleProblem: Error, Equatable { let words: String }

    /// Adds `key` to what `code` presses, in place of what it can't go with, or takes it off when it's there; nil takes
    /// all off. The other keys keep theirs.
    func choose(_ key: FrontierKey?, for code: UInt16) {
        var pressed: [FrontierKey] = []
        if let key {
            let now = keys[code] ?? []
            pressed = now.contains(key) ? now.filter { $0 != key } : now.filter(key.goes) + [key]
        }
        keys[code] = pressed.isEmpty ? nil : FrontierKey.allCases.filter(pressed.contains)
        save()
    }

    /// The keypad's keys that aren't the Frontier's own.
    var changes: Int { Self.layout.filter { keys[$0.id] != Self.standard[$0.id] }.count + (toggle == .standard ? 0 : 1) }

    func reset() { keys = Self.standard; save(); setToggle(.standard) }

    private func save() {
        if keys == Self.standard { return defaults.removeObject(forKey: Self.keysKey) }
        var saved = Dictionary(uniqueKeysWithValues: Self.layout.map { (String($0.id), (keys[$0.id] ?? []).map(\.rawValue).joined(separator: ",")) })
        saved[Self.version] = "2"
        defaults.set(saved, forKey: Self.keysKey)
    }

    /// What the icon and the lamp say under the pointer: what it does, and its keys.
    var help: String {
        let shortcuts = [toggle?.cap, MainMenu.shortcut(#selector(MainMenu.frontierPad))].compactMap { $0 }
        return "Numeric keypad as the Frontier’s keys" + (shortcuts.isEmpty ? "" : " (\(shortcuts.joined(separator: ", ")))")
    }

    // MARK: The keypad

    /// A key of the keypad went down: `press` is given the Frontier's, unless it's held and it's too soon to press again.
    /// One left empty does nothing. False when the key isn't the keypad's.
    func keyDown(_ event: NSEvent, press: ([FrontierKey]) -> Void) -> Bool {
        guard active, Self.layout.contains(where: { $0.id == event.keyCode }) else { return false }
        guard let all = keys[event.keyCode] else { return true }
        let pressed = event.isARepeat ? all.filter { !$0.once } : all
        guard !pressed.isEmpty, !event.isARepeat || event.timestamp - lastPress >= Self.repeats else { return true }
        lastPress = event.timestamp
        held = event.keyCode; down = all
        press(pressed)
        return true
    }

    /// True when it was the key held down.
    func keyUp(_ code: UInt16) -> Bool {
        guard held == code else { return false }
        release()
        return true
    }

    func release() { held = nil; down = [] }
}

extension EditorModel {
    /// Keys of the Frontier's board on the photograph in Develop, pressed together, `times` over: their clicks are one step.
    func pressFrontier(_ keys: [FrontierKey], times: Double = 1) {
        let paths = isScan ? ScanControls.keys : PrintKeys.paths(self)
        let colored = isScan ? scanKind == .color : PrintKeys.colored(self)
        let before = FrontierBoard.clicks(self, paths)
        let clicks = keys.reduce(before) { $1.pressed($0, times: times, colored: colored) ?? $0 }
        if clicks != before { setFrontier(clicks, paths) }
        // Colours alone, in black and white.
        if !colored, !keys.isEmpty, keys.allSatisfy({ key in key.press.map { $0.channel < 3 } ?? (key == .noColor) }) { NSSound.beep() }
        let open = sourceItem.map { [$0] } ?? []
        for key in keys {
            switch key {
            case .previous, .next: move(by: key == .next ? 1 : -1, extending: false)
            case .straighten: if image == nil, !awaitsDevelop { NSSound.beep() } else { autoStraighten() }
            // With others on the key, each is for the photographs it suits.
            case .filmEdges: if keys.count == 1 || showsFilmEdges { toggleFilmEdges(open) }
            case .autoWhiteBalance: if keys.count == 1 || isRaw { labAuto(whiteBalance: true, exposure: nil, to: open) }
            default: break
            }
        }
    }

    /// The clicks of the Frontier's keys, those that changed, in one step.
    func setFrontier(_ clicks: [Double], _ paths: [String]) {
        var next = state
        for (index, path) in paths.enumerated() where FrontierBoard.clicks(self, paths)[index] != clicks[index] { next.params[path] = .number(clicks[index]) }
        labApplyState(next)
    }
}

/// The Frontier's keys as they lie on its board: each colour's less over its more, then density's on a row; or the classic
/// four columns (`FrontierPad.classic`).
struct FrontierBoard: View {
    let pad: FrontierPad
    /// Density alone, in black and white.
    var colored = true
    /// Of cyan, magenta, yellow and density.
    let clicks: [Double]
    let set: ([Double]) -> Void

    @MainActor static func clicks(_ model: EditorModel, _ paths: [String]) -> [Double] {
        paths.map { if case .number(let clicks) = model.value($0) { clicks } else { 0 } }
    }

    var body: some View {
        if pad.classic { classic } else { board }
    }

    @ViewBuilder private var classic: some View {
        if colored {
            HStack(spacing: 10) {
                column(0, .moreCyan, .lessCyan)
                column(1, .moreMagenta, .lessMagenta)
                column(2, .moreYellow, .lessYellow)
                Rectangle().fill(Theme.line).frame(width: 1).padding(.vertical, 6)
                column(3, .moreDensity, .lessDensity)
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            HStack(spacing: 8) {
                RowLabel(title: "Density")
                Spacer(minLength: 8)
                cap(.lessDensity).frame(width: 52)
                reading(3).frame(width: 34)
                cap(.moreDensity).frame(width: 52)
            }
        }
    }

    private var board: some View {
        VStack(spacing: 8) {
            if colored {
                HStack(spacing: 8) {
                    column(0, .lessCyan, .moreCyan)
                    column(1, .lessMagenta, .moreMagenta)
                    column(2, .lessYellow, .moreYellow)
                }
            }
            HStack(spacing: 5) {
                cap(.lessDensity3)
                cap(.lessDensity)
                cap(.neutral, says: clicks[3] == 0 ? nil : Self.format(clicks[3]))
                    .accessibilityValue(Self.format(clicks[3]))
                cap(.moreDensity)
                cap(.moreDensity3)
            }
        }
    }

    private func column(_ index: Int, _ top: FrontierKey, _ bottom: FrontierKey) -> some View {
        VStack(spacing: 4) {
            cap(top)
            reading(index)
            cap(bottom)
        }
    }

    /// A channel's clicks.
    private func reading(_ index: Int) -> some View {
        let clicks = clicks[index]
        return Text(Self.format(clicks))
            .font(Theme.serif(14.5, weight: clicks == 0 ? 400 : 700)).monospacedDigit()
            .foregroundStyle(clicks == 0 ? Theme.dim : Theme.accent)
            .frame(maxWidth: .infinity).contentShape(Rectangle())
            .onTapGesture(count: 2) { var all = self.clicks; all[index] = 0; set(all) }
            .help("Double-click: 0")
            .accessibilityLabel(PrintKeys.names[index]).accessibilityValue(Self.format(clicks))
    }

    private func cap(_ key: FrontierKey, says: String? = nil) -> some View {
        let single = key.press.map { abs($0.clicks) == 1 } ?? false
        return Button {
            if let next = key.pressed(clicks, times: single && NSEvent.modifierFlags.contains(.shift) ? 3 : 1, colored: colored) { set(next) }
        } label: {
            FrontierLegend(key: key, says: says, plain: pad.classic)
        }
        .buttonStyle(FrontierCapStyle(down: pad.down.contains(key)))
        .help("\(key.title)\(single ? " · ⇧-click: 3" : "")")
        .accessibilityLabel(key.title)
    }

    static func format(_ clicks: Double) -> String {
        if abs(clicks) < 1e-4 { return "0" }
        let rounded = clicks.rounded()
        let text = abs(clicks - rounded) < 0.05 ? String(Int(rounded.magnitude)) : String(format: "%.1f", clicks.magnitude)
        return (clicks > 0 ? "+" : "−") + text
    }
}

/// What a cap says: on its colour, as on the board, or plain.
struct FrontierLegend: View {
    let key: FrontierKey
    /// The clicks, in place of the neutral key's N.
    var says: String?
    /// Without its colour.
    var plain = false
    private var tint: Color? { plain ? nil : key.tint }

    var body: some View {
        legend
            .font(Theme.ui(11.5, weight: says == nil && tint == nil ? .medium : .semibold)).lineLimit(1).fixedSize()
            .foregroundStyle(says != nil ? Theme.accent : tint != nil ? Color.white : Theme.paper)
            .padding(.horizontal, tint == nil ? 0 : 6).frame(height: 16)
            .background(RoundedRectangle(cornerRadius: 3, style: .continuous).fill(tint ?? .clear))
    }

    private var legend: Text { key == .straighten ? Text(Image(systemName: "level")) : Text(says ?? key.label) }
}

/// A raised cap that sinks when it's pressed, by the pointer or on the keypad.
struct FrontierCapStyle: ButtonStyle {
    var down = false
    func makeBody(configuration: Configuration) -> some View {
        let sunk = down || configuration.isPressed
        configuration.label
            .frame(maxWidth: .infinity, minHeight: 27)
            .background(RoundedRectangle(cornerRadius: 5).fill(sunk ? Color.white.opacity(0.24) : Theme.raised))
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(sunk ? Color.white.opacity(0.4) : Theme.line, lineWidth: 1))
            .offset(y: sunk ? 1 : 0)
            .contentShape(Rectangle())
    }
}

/// Gives the numeric keypad to the Frontier's keys, and takes it back.
struct FrontierPadButton: View {
    let pad: FrontierPad
    @State private var hovered = false

    var body: some View {
        Button { pad.active.toggle() } label: {
            // Filled with the lab's red while it's on, as the lamp in the title band.
            Image(systemName: "circle.grid.3x3.fill").font(.system(size: 11.5))
                .foregroundStyle(pad.active ? Theme.onAccent : hovered ? Theme.paper : Theme.dim)
                .frame(width: 34, height: 20).background(Capsule().fill(pad.active ? Theme.accent : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(pad.help)
        .accessibilityLabel("Numeric keypad as the Frontier’s keys")
        .accessibilityAddTraits(pad.active ? .isSelected : [])
    }
}
