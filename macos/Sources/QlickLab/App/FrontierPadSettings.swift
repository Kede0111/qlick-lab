// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// Settings › Frontier: how the keys look on screen, then the numeric keypad as it lies on the desk, each key with what it presses, and beside it all it can
/// press. A key is chosen on the drawing, or by pressing it; what's then clicked beside goes on it, with what it can be
/// pressed with, or leaves it when it was there. The same can be on several keys, and a key can have none.
struct FrontierPadSettings: View {
    let pad: FrontierPad
    let keys: ShortcutStore
    /// The next key pressed becomes the switch.
    @State private var recording = false
    @State private var problem: String?
    @State private var chosen: UInt16 = 89

    private static let cap: CGFloat = 50, gap: CGFloat = 5
    /// A row of the choices, as high together as the keypad.
    private static let choice = (span(5) - 5 * gap) / 6
    /// What a key can press, by rows.
    private static let choices: [[FrontierKey?]] = [
        [.lessCyan, .lessMagenta, .lessYellow], [.moreCyan, .moreMagenta, .moreYellow], [.lessDensity, .neutral, .moreDensity],
        [.lessDensity3, .moreDensity3, .noColor, .autoWhiteBalance], [.previous, .next, .straighten, .filmEdges], [nil]
    ]

    var body: some View {
        InkSection(title: "Keys on screen") {
            ChoiceRow(title: "Style", items: [.option("Frontier", tag: "frontier"), .option("Classic", tag: "classic")],
                      selection: pad.classic ? "classic" : "frontier", help: "Frontier: as on the scanner’s board, in its colours · Classic: black and white") {
                pad.classic = $0 == "classic"
            }
        }
        InkSection(title: "Numeric keypad") {
            TickRow(title: "Press the Frontier’s keys", isOn: Binding(get: { pad.active }, set: { pad.active = $0 }),
                    help: "In Develop. Off, the keypad rates as usual.")
            toggle
            HStack(alignment: .top, spacing: 0) {
                keypad
                Spacer(minLength: 24)
                functions
            }
            .padding(.horizontal, Theme.Size.gutter).padding(.top, 14).padding(.bottom, 12)
            HStack {
                Spacer()
                Button(pad.changes == 1 ? "Undo 1 Change" : "Undo \(pad.changes) Changes", action: pad.reset)
                    .buttonStyle(QPillButtonStyle())
                    .opacity(pad.changes == 0 ? 0 : 1).disabled(pad.changes == 0)
                    .help("Puts every key back to the Frontier’s own")
            }
            .padding(.horizontal, Theme.Size.gutter).padding(.bottom, 6)
        }
        .background(PadCatcher(recording: recording, pressed: { chosen = $0 }, recorded: record))
    }

    /// The one key that turns it on and off, recorded as in Shortcuts.
    private var toggle: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text("On and off").font(Theme.ui(13)).foregroundStyle(Theme.label)
                Spacer(minLength: 8)
                Button { recording.toggle(); problem = nil } label: {
                    if recording {
                        Text("Press a key…").font(.system(size: 11.5, weight: .semibold)).foregroundStyle(Color.white)
                            .padding(.horizontal, 10).frame(minHeight: 22).background(Capsule().fill(Theme.accent))
                    } else if let key = pad.toggle {
                        KeyCaps(caps: [key.cap])
                    } else {
                        Text("Add Key").font(.system(size: 11.5)).foregroundStyle(Theme.dim).frame(minHeight: 22)
                    }
                }
                .buttonStyle(.plain)
                .help(recording ? "Press the new key · esc leaves it · ⌫ removes it" : "Click, then press the one key that turns it on and off")
            }
            .frame(minHeight: 30)
            if let problem { Text(problem).font(.system(size: 11)).foregroundStyle(Theme.warn) }
        }
        .padding(.horizontal, Theme.Size.gutter)
    }

    private func record(_ event: NSEvent) {
        problem = nil
        switch event.keyCode {
        case 53: recording = false
        case 51: pad.setToggle(nil); recording = false
        default:
            switch FrontierPad.toggle(from: event, keys: keys, menus: MenuShortcuts.shared.commands()) {
            case .success(let key): pad.setToggle(key); recording = false
            case .failure(let reason): problem = reason.words
            }
        }
    }

    private static func span(_ count: Int) -> CGFloat { CGFloat(count) * cap + CGFloat(count - 1) * gap }

    private var keypad: some View {
        ZStack(alignment: .topLeading) {
            ForEach(FrontierPad.layout) { key in
                let on = key.id == chosen, pressed = pad.keys[key.id] ?? []
                let title = pressed.map(\.title).joined(separator: " · ")
                Button { chosen = key.id } label: {
                    ZStack(alignment: .topLeading) {
                        Text(key.cap).font(Theme.ui(10)).foregroundStyle(Theme.dim).padding(.leading, 7).padding(.top, 5)
                        legends(pressed)
                        // The switch.
                        if key.id == pad.toggle?.code {
                            Image(systemName: "power").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                                .frame(maxWidth: .infinity, maxHeight: .infinity).padding(.top, 10)
                        }
                    }
                    .frame(width: Self.span(key.columns), height: Self.span(key.rows), alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Theme.raised))
                    .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(on ? Theme.accent : Theme.line, lineWidth: on ? 2 : 1))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .offset(x: CGFloat(key.column) * (Self.cap + Self.gap), y: CGFloat(key.row) * (Self.cap + Self.gap))
                .help(title)
                .accessibilityLabel("Keypad \(key.cap)").accessibilityValue(title.isEmpty ? "None" : title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(width: Self.span(4), height: Self.span(5), alignment: .topLeading)
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Theme.bg))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.line, lineWidth: 1))
    }

    /// Two at most on a cap, one over the other; the others are in its tooltip.
    private func legends(_ pressed: [FrontierKey]) -> some View {
        VStack(spacing: 1) {
            if let first = pressed.first { FrontierLegend(key: first, plain: pad.classic) }
            if pressed.count == 2 { FrontierLegend(key: pressed[1], plain: pad.classic) }
            if pressed.count > 2 { Text("…").font(Theme.ui(11.5, weight: .medium)).foregroundStyle(Theme.paper).frame(height: 16) }
        }
        .padding(.trailing, pressed.count > 1 ? 7 : 0)
        // Beside the key's own name once there are two.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: pressed.count > 1 ? .trailing : .center).padding(.top, pressed.count > 1 ? 0 : 10)
    }

    private var functions: some View {
        VStack(spacing: Self.gap) {
            ForEach(Self.choices.indices, id: \.self) { row in
                HStack(spacing: Self.gap) {
                    ForEach(Self.choices[row].indices, id: \.self) { column in
                        let function = Self.choices[row][column], pressed = pad.keys[chosen] ?? []
                        let on = function.map(pressed.contains) ?? pressed.isEmpty
                        Button { pad.choose(function, for: chosen) } label: {
                            Group {
                                if let function { FrontierLegend(key: function, plain: pad.classic) } else { Text("None").font(Theme.ui(11.5, weight: .medium)).foregroundStyle(Theme.paper) }
                            }
                            .frame(maxWidth: .infinity).frame(height: Self.choice)
                            .background(Capsule().fill(Color.white.opacity(on ? 0.16 : 0)).frame(height: 30).padding(.horizontal, 3))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .help(function?.title ?? "This key presses nothing")
                        .accessibilityLabel(function?.title ?? "None")
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
            }
        }
        .frame(width: 208).padding(.vertical, 9)
        // The switch presses nothing else.
        .inkDisabled(chosen == pad.toggle?.code)
    }
}

/// Tells which key of the numeric keypad is pressed while the page is open, and any key while the switch is recorded.
private struct PadCatcher: NSViewRepresentable {
    let recording: Bool
    let pressed: (UInt16) -> Void
    let recorded: (NSEvent) -> Void

    func makeNSView(context: Context) -> Catcher { Catcher() }
    func updateNSView(_ view: Catcher, context: Context) { view.recording = recording; view.pressed = pressed; view.recorded = recorded }

    final class Catcher: NSView {
        var recording = false
        var pressed: (UInt16) -> Void = { _ in }
        var recorded: (NSEvent) -> Void = { _ in }
        private var monitor: Any?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            guard window != nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, event.window === self.window else { return event }
                if self.recording {
                    if !event.isARepeat { self.recorded(event) }
                    return nil
                }
                guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]),
                      FrontierPad.layout.contains(where: { $0.id == event.keyCode }) else { return event }
                self.pressed(event.keyCode)
                return nil
            }
        }
    }
}
