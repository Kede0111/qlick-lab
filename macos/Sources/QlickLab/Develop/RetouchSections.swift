// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// Develop › Spotting: the specks mended before the film, by hand or found.
struct SpottingSection: View {
    let model: EditorModel
    private var retouch: Retouch { model.retouch }

    var body: some View {
        let spots = model.spots
        let held = retouch.tool == .spotting
        let chosen = retouch.selectedSpot.flatMap { spots.indices.contains($0) ? $0 : nil }
        InkSection(title: "Spotting", edited: !spots.isEmpty) {
            HStack(spacing: 8) {
                ToolPill(title: held ? "Done" : "Spot", symbol: "circle.dotted", on: held) { retouch.take(.spotting) }
                    .help("Click a speck on the photograph to mend it")
                ToolPill(title: retouch.findingDust ? "Looking…" : "Find Dust", symbol: "sparkle.magnifyingglass", on: false) {
                    if !held { retouch.take(.spotting) }
                    retouch.findDust()
                }
                .disabled(retouch.findingDust)
                .help("Looks for sensor dust: small soft specks in smooth places")
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Theme.Size.gutter)
            .frame(height: Theme.Size.row + 4)
            if let note = retouch.dustNote {
                Text(note).font(Theme.serif(13, italic: true)).foregroundStyle(Theme.dim)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, Theme.Size.gutter).padding(.bottom, 2)
            }
            if held { HintText("Click a speck. Drag a ring to move it, the dashed ring to change where it is mended from. ⇧-click draws a line. [ ] size, H hides the rings.") }
            LabeledSlider(title: chosen == nil ? "Size" : "Spot size",
                          value: Binding(get: { (chosen.map { spots[$0].radius } ?? retouch.spotSize) * 100 },
                                         set: { size in setSize(size / 100, spot: chosen) }),
                          range: 0.1...5, step: 0.05, unit: "%", defaultValue: 1.2, modified: false,
                          reset: { setSize(0.012, spot: chosen) },
                          editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Spot Size") },
                          help: "The spot’s size, in hundredths of the photograph’s long side.")
            LabeledSlider(title: "Sensitivity", value: Binding(get: { retouch.sensitivity }, set: { retouch.sensitivity = $0.rounded() }),
                          range: 0...100, step: 1, defaultValue: 50, modified: retouch.sensitivity != 50,
                          reset: { retouch.sensitivity = 50 }, editing: { _ in },
                          help: "How faint a speck Find Dust takes.")
            TickRow(title: "Raking light", isOn: Binding(get: { held && retouch.raking }, set: { on in
                if on, !held { retouch.take(.spotting) }
                retouch.raking = on
            }), help: "A hard, colourless view that shows the dust. Only the view changes.")
            if !spots.isEmpty {
                let found = spots.filter(\.found).count
                HStack(spacing: 10) {
                    Text(found > 0 ? "\(spots.count) spots, \(found) found" : spots.count == 1 ? "1 spot" : "\(spots.count) spots")
                        .font(Theme.serif(13, italic: true)).foregroundStyle(Theme.dim)
                    Spacer(minLength: 0)
                    if found > 0 { WordButton(title: "Clear Found", size: 12.5) { retouch.clearFound() } }
                    WordButton(title: "Clear All", size: 12.5) { model.setSpots([], action: "Clear Spotting"); retouch.selectedSpot = nil }
                }
                .padding(.horizontal, Theme.Size.gutter)
                .frame(height: Theme.Size.row)
                HStack(spacing: 8) {
                    if chosen != nil {
                        Button("Other Source") { retouch.otherSource() }
                            .buttonStyle(OutlinedButtonStyle())
                            .help("Mends the chosen spot from another place round it.")
                    }
                    Button("Apply to Selection") { model.applySpotsToSelection() }
                        .buttonStyle(OutlinedButtonStyle())
                        .disabled(!model.canApplySpotsToSelection)
                        .help("The same spots on the other photographs chosen in the film strip: sensor dust stays put from frame to frame.")
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.Size.gutter)
                .padding(.bottom, 8)
            }
        }
    }

    private func setSize(_ size: Double, spot: Int?) {
        let size = min(max(size, 0.001), 0.05)
        guard let spot else { retouch.spotSize = size; return }
        var spots = model.spots
        guard spots.indices.contains(spot) else { return }
        spots[spot].radius = size
        model.setSpots(spots, action: "Spot Size")
    }
}

/// Lab › Dodge & Burn: the enlarger's masks, each shaped by a tool and
/// timed in stops as on an f-stop timer.
struct DodgeBurnSection: View {
    let model: EditorModel
    private var retouch: Retouch { model.retouch }

    var body: some View {
        let masks = model.masks
        let held = retouch.tool == .dodgeBurn
        let chosen = retouch.selectedMask.flatMap { masks.indices.contains($0) ? $0 : nil }
        InkSection(title: "Dodge & Burn", edited: !masks.isEmpty) {
            HStack(spacing: 2) {
                ForEach(MaskShape.allCases) { shape in
                    ShapeButton(shape: shape, on: held && retouch.shape == shape) {
                        retouch.shape = shape
                        if !held { retouch.take(.dodgeBurn) }
                        if shape == .edges { retouch.addEdges() }
                    }
                }
            }
            .padding(2)
            .background(Capsule().fill(Color.white.opacity(0.05)))
            .padding(.horizontal, Theme.Size.gutter)
            .padding(.vertical, 4)
            if held { HintText(retouch.shape.help + " ⌥ makes a dodge a burn. A burn's line is whole, a dodge's dashed; H hides them.") }
            ForEach(Array(masks.enumerated()), id: \.offset) { index, mask in
                MaskRow(mask: mask, chosen: index == chosen, seconds: mask.stops == 0 ? "" : retouch.seconds(mask.stops),
                        choose: { retouch.selectedMask = index; if !held { retouch.take(.dodgeBurn) } },
                        toggle: { retouch.change(index) { $0.enabled.toggle() } },
                        remove: { retouch.selectedMask = index; retouch.removeSelectedMask() })
            }
            if let i = chosen {
                let mask = masks[i]
                LabeledSlider(title: "Exposure", value: Binding(get: { mask.stops }, set: { stops in
                                  retouch.change(i) { $0.stops = ((stops * 6).rounded() / 6).clamped(to: -2...2) }
                              }),
                              range: -2...2, step: 0.01, unit: "", defaultValue: 0, modified: mask.stops != 0,
                              reset: { retouch.change(i) { $0.stops = 0 } },
                              editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                              help: "Stops more (burn, darker) or less (dodge, lighter) under the mask.")
                ReadoutRow(title: "Timer", value: mask.stops == 0 ? "No change" : retouch.seconds(mask.stops),
                           help: "On a base exposure of \(Int(retouch.baseTime)) s.")
                LabeledSlider(title: "Grade", value: Binding(get: { mask.grade }, set: { grade in
                                  retouch.change(i) { $0.grade = ((grade * 2).rounded() / 2).clamped(to: -3...3) }
                              }),
                              range: -3...3, step: 0.5, unit: "", defaultValue: 0, modified: mask.grade != 0,
                              reset: { retouch.change(i) { $0.grade = 0 } },
                              editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                              help: "The filter under the mask, in paper grades from the print's: higher for more contrast (a sky burnt in hard), lower for less.")
                switch mask.kind {
                case .edges:
                    LabeledSlider(title: "Width", value: Binding(get: { mask.radius * 100 }, set: { v in retouch.change(i) { $0.radius = (v / 100).clamped(to: 0.01...0.45) } }),
                                  range: 1...45, step: 0.5, unit: "%", defaultValue: 12, modified: abs(mask.radius - 0.12) > 1e-6,
                                  reset: { retouch.change(i) { $0.radius = 0.12 } },
                                  editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                                  help: "How far in from the edges the burn reaches.")
                case .gradient:
                    EmptyView()
                default:
                    if mask.kind == .hand {
                        LabeledSlider(title: "Width", value: Binding(get: { mask.radius * 200 }, set: { v in
                                          let radius = (v / 200).clamped(to: 0.002...0.3)
                                          retouch.handSize = radius
                                          retouch.change(i) { $0.radius = radius }
                                      }),
                                      range: 0.4...60, step: 0.1, unit: "%", defaultValue: 10, modified: false,
                                      reset: { retouch.change(i) { $0.radius = 0.05 } },
                                      editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                                      help: "The hand’s width, in hundredths of the long side.")
                    }
                    LabeledSlider(title: "Height", value: Binding(get: { Self.height(of: mask.height) }, set: { v in
                                      retouch.change(i) { $0.height = Self.feather(v) }
                                  }),
                                  range: 0...100, step: 1, defaultValue: Self.height(of: 0.015), modified: false,
                                  reset: { retouch.change(i) { $0.height = 0.015 } },
                                  editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                                  help: "How high the card is held over the paper: the softness of its edge.")
                }
                TickRow(title: "Invert", isOn: Binding(get: { mask.invert }, set: { on in retouch.change(i) { $0.invert = on } }),
                        changed: mask.invert, help: "Works everywhere but under the mask.")
            }
            ChoiceRow(title: "Base exposure", items: [5, 8, 10, 12, 16, 20, 30].map { .option("\($0) s", tag: "\($0)") },
                      selection: "\(Int(retouch.baseTime))",
                      help: "The print’s base time, which the timer counts the dodges and burns from.") { tag in
                retouch.baseTime = Double(tag) ?? 10
            }
        }
    }

    /// The Height slider (0 to 100) and the mask's softness (a fraction of the long side): finer near the paper.
    static func feather(_ height: Double) -> Double { 0.001 + pow(height.clamped(to: 0...100) / 100, 2) * 0.12 }
    static func height(of feather: Double) -> Double { (max(feather - 0.001, 0) / 0.12).squareRoot() * 100 }
}

private struct MaskRow: View {
    let mask: LabMask
    let chosen: Bool
    let seconds: String
    let choose: () -> Void
    let toggle: () -> Void
    let remove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: mask.kind.symbol).font(.system(size: 11)).frame(width: 16)
                .foregroundStyle(chosen ? Theme.accent : Theme.label)
            Text(mask.kind.title).font(Theme.ui(12)).foregroundStyle(chosen ? Theme.paper : Theme.label)
            Text(mask.words).font(Theme.serif(13, italic: true)).foregroundStyle(mask.enabled ? Theme.paper : Theme.dim).lineLimit(1)
            Spacer(minLength: 4)
            Text(seconds).font(Theme.ui(11).monospacedDigit()).foregroundStyle(Theme.dim)
            Button(action: toggle) {
                Image(systemName: mask.enabled ? "eye" : "eye.slash").font(.system(size: 10.5))
                    .foregroundStyle(mask.enabled ? Theme.label : Theme.dim).frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help(mask.enabled ? "Turn off" : "Turn on")
            Button(action: remove) {
                Image(systemName: "xmark").font(.system(size: 9.5, weight: .medium))
                    .foregroundStyle(hovered ? Theme.label : Theme.dim).frame(width: 18, height: 18).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Remove")
        }
        .padding(.horizontal, Theme.Size.gutter)
        .frame(height: Theme.Size.row)
        .background(chosen ? Color.white.opacity(0.05) : .clear)
        .contentShape(Rectangle())
        .onHover { hovered = $0 }
        .onTapGesture(perform: choose)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// One of the five shapes, as a toolbar's tool.
private struct ShapeButton: View {
    let shape: MaskShape
    let on: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: shape.symbol).font(.system(size: 11, weight: .medium))
                // The shape in hand says its name; the others are their icons.
                if on { Text(shape.title).font(.system(size: 10.5, weight: .semibold)).lineLimit(1).fixedSize() }
            }
            .foregroundStyle(on ? Color.white : hovered ? Color(white: 0.9) : Color(white: 0.66))
            .padding(.horizontal, on ? 10 : 0)
            .frame(maxWidth: on ? nil : .infinity).frame(height: 22)
            .background(Capsule().fill(on ? Theme.accent.opacity(0.85) : hovered ? Color.white.opacity(0.08) : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(shape.help)
        .accessibilityLabel(shape.title)
    }
}

/// A tool taken from the panel: a capsule, red while held.
private struct ToolPill: View {
    let title: String
    let symbol: String
    let on: Bool
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                Text(title).font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(on ? Color.white : hovered ? Color(white: 0.92) : Color(white: 0.72))
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(on ? Theme.accent.opacity(0.85) : Color.white.opacity(hovered ? 0.1 : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .onHover { hovered = $0 }
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
