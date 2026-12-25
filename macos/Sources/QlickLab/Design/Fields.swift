import SwiftUI

/// A number field's row: the label, then the field on a rule and its unit
/// in italic `dim` (§4.9).
struct NumberRow<Field: View>: View {
    let title: String
    let unit: String
    var error = false
    var help: String? = nil
    @ViewBuilder let field: Field

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RowLabel(title: title)
            Spacer(minLength: 8)
            field.frame(minWidth: 78, maxWidth: 96).frame(height: 20)
            Text(unit).font(Theme.serif(13, italic: true)).foregroundStyle(Theme.dim)
        }
        .padding(.horizontal, Theme.Size.gutter)
        .frame(height: Theme.Size.row)
        .tooltip(help)
    }
}

/// A whole number of pixels, committed on Return or when focus leaves. An
/// invalid value stays in the field until corrected; Escape restores the
/// current one. AppKit, like `ValueField`, so the inspector column can
/// focus it. The serif on a rule: `track`, `paper` while typing, `warn`
/// when the number can't be used.
struct PixelField: NSViewRepresentable {
    let title: String
    let value: Int
    var error = false
    /// Takes the text at every key instead, and answers the number it kept, shown once typing ends: in a save panel,
    /// whose Export can be clicked with the field still being typed in.
    var typing: ((String) -> Int)?
    /// Applies a typed value; false keeps the typing for correction.
    let commit: (Int) -> Bool

    func makeNSView(context: Context) -> RuledField {
        let field = RuledField()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Theme.serifFont(14.5) as NSFont
        field.textColor = Theme.NS.paper
        field.alignment = .right
        field.setAccessibilityLabel(title)
        field.delegate = context.coordinator
        return field
    }

    func updateNSView(_ field: RuledField, context: Context) {
        context.coordinator.parent = self
        field.error = error
        if field.currentEditor() == nil, !context.coordinator.rejected { field.stringValue = "\(value)" }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: PixelField
        /// The field holds a value that wasn't applied.
        var rejected = false
        init(_ parent: PixelField) { self.parent = parent }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            guard selector == #selector(NSResponder.cancelOperation(_:)) else { return false }
            rejected = false
            (control as? NSTextField)?.stringValue = "\(parent.value)"
            control.window?.makeFirstResponder(nil)
            return true
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            _ = parent.typing?(field.stringValue)
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            if let typing = parent.typing { field.stringValue = "\(typing(field.stringValue))"; return }
            let text = field.stringValue.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: "")
            guard text != "\(parent.value)" || rejected else { return }
            rejected = !parent.commit(Int(text) ?? -1)
        }
    }
}

/// A borderless text field on a 1 pt rule: `track`, `paper` while it has the
/// keys, `warn` while its text can't be used; caret and selection never blue.
final class RuledField: NSTextField {
    var error = false { didSet { if error != oldValue { needsDisplay = true } } }
    private var editing = false { didSet { needsDisplay = true } }

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        if became {
            editing = true
            if let editor = currentEditor() as? NSTextView { InkTextField.style(editor) }
        }
        return became
    }
    override func textDidEndEditing(_ notification: Notification) {
        super.textDidEndEditing(notification)
        editing = false
    }
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        (error ? Theme.NS.warn : editing ? Theme.NS.paper : Theme.NS.track).setFill()
        NSRect(x: 0, y: bounds.height - 1, width: bounds.width, height: 1).fill()
    }
}

/// A colour: a 14 pt swatch in a `track` ring, then its name; a click opens
/// the macOS Colours panel (§4.9).
struct ColourWellRow: View {
    let title: String
    let color: Binding<CGColor>
    var help: String? = nil
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            RowLabel(title: title, bright: hovered)
            Spacer(minLength: 8)
            Circle().fill(Color(cgColor: color.wrappedValue)).frame(width: 14, height: 14)
                .overlay(Circle().strokeBorder(Theme.track, lineWidth: 1))
            Text(Self.name(color.wrappedValue)).font(Theme.serif(14.5)).foregroundStyle(Theme.paper)
        }
        .padding(.horizontal, Theme.Size.gutter)
        .frame(height: Theme.Size.row)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: open)
        .inkFocus(activate: open)
        .tooltip(help)
        .accessibilityElement()
        .accessibilityLabel(title)
        .accessibilityValue(Self.name(color.wrappedValue))
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, open)
    }

    private func open() { ColourPanelLink.shared.open(color.wrappedValue, title: title) { color.wrappedValue = $0 } }

    /// White, Black, or the colour's hex code.
    static func name(_ color: CGColor) -> String {
        let hex = BorderColor(color).hex.uppercased()
        switch hex.trimmingCharacters(in: CharacterSet(charactersIn: "#")) {
        case "FFFFFF": return "White"
        case "000000": return "Black"
        default: return hex.hasPrefix("#") ? hex : "#" + hex
        }
    }
}

/// Points the shared Colours panel at one colour well at a time.
@MainActor final class ColourPanelLink: NSObject {
    static let shared = ColourPanelLink()
    private var set: ((CGColor) -> Void)?

    func open(_ color: CGColor, title: String, set: @escaping (CGColor) -> Void) {
        let panel = NSColorPanel.shared
        self.set = nil
        panel.showsAlpha = false
        panel.color = NSColor(cgColor: color) ?? .white
        panel.setTarget(self)
        panel.setAction(#selector(changed(_:)))
        panel.title = title
        self.set = set
        panel.orderFront(nil)
    }
    @objc private func changed(_ panel: NSColorPanel) { set?(panel.color.cgColor) }
}

extension View {
    /// A native tooltip, or none.
    @ViewBuilder func tooltip(_ text: String?) -> some View {
        if let text { help(text) } else { self }
    }
}

// Crop's Angle slider, until crop gets its dial (step 6).
/// A small slider that double-click or Option-click resets to its neutral
/// value. AppKit, because NSSlider tracks the mouse itself and
/// SwiftUI's tap gestures on a Slider never fire. A double-click's first
/// click still moves the knob; the second resets.
struct ResettableSlider: NSViewRepresentable {
    let title: String
    let value: Binding<Double>
    let range: ClosedRange<Double>
    /// The default: on macOS 26 the track fills from here to the knob, so a
    /// moved slider shows where it started.
    var neutral: Double? = nil
    let editing: (Bool) -> Void
    let reset: () -> Void
    /// AppKit's tooltip: SwiftUI's `.help` doesn't reach a hosted NSView.
    var toolTip: String? = nil

    func makeNSView(context: Context) -> NSSlider {
        let slider = Control()
        slider.isContinuous = true
        slider.target = context.coordinator
        slider.action = #selector(Coordinator.changed(_:))
        slider.setContentHuggingPriority(.defaultLow, for: .horizontal)
        slider.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return slider
    }

    func updateNSView(_ slider: NSSlider, context: Context) {
        context.coordinator.parent = self
        let slider = slider as! Control
        slider.editing = editing
        slider.reset = reset
        slider.setAccessibilityLabel(title)
        if slider.toolTip != toolTip { slider.toolTip = toolTip }
        // SwiftUI applies its environment's control size after makeNSView.
        if slider.controlSize != .small { slider.controlSize = .small }
        if slider.minValue != range.lowerBound { slider.minValue = range.lowerBound }
        if slider.maxValue != range.upperBound { slider.maxValue = range.upperBound }
        // neutralValue needs the macOS 26 SDK, which release CI's Xcode 16
        // lacks; builds from it fill the track from the minimum, as before.
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            let neutral = min(max(neutral ?? range.lowerBound, range.lowerBound), range.upperBound)
            if slider.neutralValue != neutral { slider.neutralValue = neutral }
        }
        #endif
        slider.wanted = value.wrappedValue
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    @MainActor final class Coordinator: NSObject {
        var parent: ResettableSlider
        init(_ parent: ResettableSlider) { self.parent = parent }
        @objc func changed(_ slider: NSSlider) {
            parent.value.wrappedValue = slider.doubleValue
            // Read back the snapped value at once rather than waiting for
            // updateNSView, so the knob's target is current when a drag ends.
            (slider as! Control).wanted = parent.value.wrappedValue
        }
    }

    final class Control: NSSlider {
        var editing: (Bool) -> Void = { _ in }
        var reset: () -> Void = {}
        /// The model's value, snapped to the step, which the knob shows.
        var wanted = 0.0 {
            didSet { if !tracking { show() } }
        }
        private var tracking = false
        private var settling: Timer?

        private func show() {
            if doubleValue != wanted { doubleValue = wanted }
        }

        override func mouseDown(with event: NSEvent) {
            if event.clickCount == 2 || event.modifierFlags.contains(.option) {
                reset()
                return
            }
            settling?.invalidate()
            // NSSlider tracks the drag inside mouseDown, so it returns when the mouse is released.
            tracking = true
            editing(true)
            super.mouseDown(with: event)
            tracking = false
            editing(false)
            show()
            // On macOS 26 the slider writes its last tracked value back about
            // 0.25 s after release, which undoes the step snap and a
            // double-click's reset. Keep showing the model's value until then.
            // A default-mode timer, so it never fires during a drag.
            let until = Date(timeIntervalSinceNow: 0.6)
            // Scheduled on the main run loop, so it fires on the main thread.
            settling = Timer.scheduledTimer(withTimeInterval: 0.03, repeats: true) { [weak self] timer in
                let shown = MainActor.assumeIsolated { () -> Bool in
                    guard let self, Date() < until else { return false }
                    self.show()
                    return true
                }
                if !shown { timer.invalidate() }
            }
        }
    }
}

/// Takes focus as it appears, selecting its text, in the inspector column
/// where SwiftUI focus doesn’t reach.
class FocusingTextField: NSTextField {
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        DispatchQueue.main.async { [weak self] in
            // Never while it's already being typed in (asking again ends the typing and keeps the old name), nor from
            // a panel that's hidden (the docked inspector under the floating one), nor away from another field.
            guard let self, let window = self.window, self.currentEditor() == nil, !self.isHiddenOrHasHiddenAncestor,
                  !(window.firstResponder is NSText) else { return }
            window.makeFirstResponder(self)
        }
    }
}
