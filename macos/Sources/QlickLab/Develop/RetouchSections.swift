// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// Develop › Spotting: what is mended before the film, healed by hand or
/// spotted from a source.
struct SpottingSection: View {
    let model: EditorModel
    private var retouch: Retouch { model.retouch }

    var body: some View {
        let spots = model.spots, heals = model.heals
        let held = retouch.tool == .spotting
        let chosen = retouch.selectedSpot.flatMap { spots.indices.contains($0) ? $0 : nil }
        InkSection(title: "Spotting", edited: !spots.isEmpty || !heals.isEmpty) {
            HStack(spacing: 8) {
                SegmentBar {
                    ForEach(SpotBrush.allCases) { brush in
                        Segment(symbol: brush.symbol, title: brush.title, on: held && retouch.brush == brush, named: true, fill: true, help: brush.help) {
                            if held, retouch.brush == brush { retouch.take(.spotting) } else {
                                retouch.brush = brush
                                if !held { retouch.take(.spotting) }
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, Theme.Size.gutter)
            .padding(.vertical, 4)
            // The brush's size, once the brush is in the hand.
            if held {
            LabeledSlider(title: "Size",
                          value: Binding(get: { (chosen.map { spots[$0].radius } ?? retouch.spotSize) * 100 },
                                         set: { size in setSize(size / 100, spot: chosen) }),
                          range: 0.1...5, step: 0.05, unit: "%", defaultValue: 0.4, modified: false,
                          reset: { setSize(0.004, spot: chosen) },
                          editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Spot Size") },
                          help: "[ ] · wheel · ⌃⌥-drag")
            }
            if !spots.isEmpty || !heals.isEmpty {
                HStack(spacing: 12) {
                    Text(Self.count(heals: heals.count, spots: spots.count))
                        .font(Theme.serif(13, italic: true)).foregroundStyle(Theme.dim).lineLimit(1)
                    Spacer(minLength: 0)
                    if chosen != nil { WordButton(title: "Other Source", size: 12.5) { retouch.otherSource() } }
                    if !spots.isEmpty || !heals.isEmpty {
                        WordButton(title: "Clear All", size: 12.5) {
                            var next = model.state
                            next.params[EditorModel.spotsPath] = .array([]); next.params[EditorModel.healsPath] = .array([])
                            model.apply(next, action: "Clear Spotting")
                            retouch.selectedSpot = nil; retouch.selectedHeal = nil
                        }
                    }
                }
                .padding(.horizontal, Theme.Size.gutter)
                .frame(height: Theme.Size.row)
            }
            if model.canApplySpotsToSelection {
                HStack {
                    Button("Apply Spots to Selection") { model.applySpotsToSelection() }
                        .buttonStyle(OutlinedButtonStyle())
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, Theme.Size.gutter)
                .padding(.bottom, 8)
            }
        }
    }

    /// "2 healed · 7 spots".
    static func count(heals: Int, spots: Int) -> String {
        var parts: [String] = []
        if heals > 0 { parts.append("\(heals) healed") }
        if spots > 0 { parts.append(spots == 1 ? "1 spot" : "\(spots) spots") }
        return parts.joined(separator: " · ")
    }

    private func setSize(_ size: Double, spot: Int?) {
        let size = min(max(size, 0.001), 0.05)
        guard let spot, retouch.brush == .spot else { retouch.spotSize = size; return }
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
            SegmentBar {
                ForEach(MaskShape.allCases) { shape in
                    Segment(symbol: shape.symbol, title: shape.title, on: held && retouch.shape == shape, help: shape.help) {
                        retouch.shape = shape
                        if !held { retouch.take(.dodgeBurn) }
                        if shape == .edges { retouch.addEdges() }
                    }
                }
            }
            .padding(.horizontal, Theme.Size.gutter)
            .padding(.vertical, 4)
            // The brush in the hand: its size and feather in view, for the strokes to come.
            let brushing = held && retouch.shape == .hand
            if brushing {
                LabeledSlider(title: "Size", value: Binding(get: { retouch.handSize * 200 }, set: { v in retouch.handSize = (v / 200).clamped(to: 0.004...0.3) }),
                              range: 0.8...60, step: 0.1, unit: "%", defaultValue: 10, modified: false,
                              reset: { retouch.handSize = 0.05 }, editing: { _ in },
                              help: "[ ] · wheel · ⌃⌥-drag")
                LabeledSlider(title: "Feather", value: Binding(get: { Self.height(of: retouch.brushFeather) }, set: { v in
                                  retouch.setBrushFeather(Self.feather(v), action: nil)
                              }),
                              range: 0...100, step: 1, defaultValue: Self.height(of: 0.02), modified: false,
                              reset: { retouch.setBrushFeather(0.02) },
                              editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Softness") },
                              help: "⇧[ ⇧] · ⇧-wheel")
                TickRow(title: "Keep to Edges", isOn: Binding(get: { retouch.brushKeepsToEdges }, set: { retouch.setBrushKeepsToEdges($0) }),
                        changed: retouch.brushKeepsToEdges, help: "The strokes stay on the tones they were painted over")
            }
            OverlayRow(retouch: retouch, held: held)
            ForEach(Array(masks.enumerated()), id: \.offset) { index, mask in
                MaskRow(mask: mask, chosen: index == chosen,
                        choose: { retouch.selectedMask = index; if !held { retouch.take(.dodgeBurn) } },
                        toggle: { retouch.change(index) { $0.enabled.toggle() } },
                        duplicate: { retouch.duplicateMask(index); if !held { retouch.take(.dodgeBurn) } },
                        invert: { retouch.selectedMask = index; retouch.change(index, action: "Invert") { $0.invert.toggle() } },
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
                              help: "In stops: + burns, − dodges")
                LabeledSlider(title: "Grade", value: Binding(get: { mask.grade }, set: { grade in
                                  retouch.change(i) { $0.grade = ((grade * 2).rounded() / 2).clamped(to: -3...3) }
                              }),
                              range: -3...3, step: 0.5, unit: "", defaultValue: 0, modified: mask.grade != 0,
                              reset: { retouch.change(i) { $0.grade = 0 } },
                              editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                              help: "Paper grade under the mask: + harder, − softer")
                switch mask.kind {
                case .edges:
                    LabeledSlider(title: "Width", value: Binding(get: { mask.radius * 100 }, set: { v in retouch.change(i) { $0.radius = (v / 100).clamped(to: 0.01...0.45) } }),
                                  range: 1...45, step: 0.5, unit: "%", defaultValue: 12, modified: abs(mask.radius - 0.12) > 1e-6,
                                  reset: { retouch.change(i) { $0.radius = 0.12 } },
                                  editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                                  help: nil)
                case .gradient:
                    EmptyView()
                default:
                    if mask.kind == .wand {
                        // Its size, as its handles give it: the larger diameter, in a share of the long side.
                        LabeledSlider(title: "Size", value: Binding(get: { max(mask.radii[0], mask.radii[1]) * 200 }, set: { v in
                                          retouch.change(i) { m in
                                              let k = (v / 200).clamped(to: 0.002...1) / max(m.radii[0], m.radii[1], 1e-6)
                                              m.radii = m.radii.map { $0 * k }
                                          }
                                      }),
                                      range: 0.4...200, step: 0.1, unit: "%", defaultValue: 20, modified: false,
                                      reset: { retouch.change(i) { m in
                                          let k = 0.1 / max(m.radii[0], m.radii[1], 1e-6)
                                          m.radii = m.radii.map { $0 * k }
                                      } },
                                      editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                                      help: "[ ]")
                    }
                    // A brushed mask: each stroke keeps its own width; its feather is the brush's, above, while it is held.
                    if !(mask.kind == .hand && brushing) {
                    LabeledSlider(title: "Height", value: Binding(get: { Self.height(of: mask.height) }, set: { v in
                                      retouch.change(i) { $0.height = Self.feather(v) }
                                  }),
                                  range: 0...100, step: 1, defaultValue: Self.height(of: 0.015), modified: false,
                                  reset: { retouch.change(i) { $0.height = 0.015 } },
                                  editing: { $0 ? model.beginInteraction() : model.endInteraction(action: "Dodge & Burn") },
                                  help: "Softness of the edge")
                    }
                }
                if mask.kind == .hand && !brushing {
                    TickRow(title: "Keep to Edges", isOn: Binding(get: { mask.keepsToEdges }, set: { on in retouch.change(i, action: "Keep to Edges") { $0.keepsToEdges = on } }),
                            changed: mask.keepsToEdges, help: "The strokes stay on the tones they were painted over")
                }
                TickRow(title: "Invert", isOn: Binding(get: { mask.invert }, set: { on in retouch.change(i) { $0.invert = on } }),
                        changed: mask.invert, help: nil)
            }
        }
    }

    /// The Height slider (0 to 100) and the mask's softness (a fraction of the long side): finer near the paper.
    static func feather(_ height: Double) -> Double { 0.001 + pow(height.clamped(to: 0...100) / 100, 2) * 0.12 }
    static func height(of feather: Double) -> Double { (max(feather - 0.001, 0) / 0.12).squareRoot() * 100 }
}

/// Show Overlay (O), and how it shows the masks (⇧O): its look, colour and strength.
private struct OverlayRow: View {
    let retouch: Retouch
    let held: Bool

    var body: some View {
        HStack(spacing: 8) {
            TickRow(title: "Show Overlay", isOn: Binding(get: { retouch.maskOverlay }, set: { on in
                retouch.maskOverlay = on
                if on, !held { retouch.take(.dodgeBurn) }
            }), changed: false, help: "O · ⇧O to change its look")
            Menu {
                Picker("Look", selection: Binding(get: { retouch.maskView }, set: { retouch.maskView = $0; retouch.maskOverlay = true })) {
                    ForEach(MaskView.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Picker("Colour", selection: Binding(get: { retouch.maskTint }, set: { retouch.maskTint = $0 })) {
                    ForEach(MaskTint.allCases) { Text($0.title).tag($0) }
                }
                Picker("Strength", selection: Binding(get: { retouch.maskOpacity }, set: { retouch.maskOpacity = $0 })) {
                    ForEach([0.25, 0.5, 0.75], id: \.self) { Text("\(Int($0 * 100))%").tag($0) }
                }
            } label: {
                Text(retouch.maskView.title).font(Theme.ui(11)).foregroundStyle(retouch.maskOverlay ? Theme.paper : Theme.dim)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .padding(.trailing, Theme.Size.gutter)
        }
    }
}

private struct MaskRow: View {
    let mask: LabMask
    let chosen: Bool
    let choose: () -> Void
    let toggle: () -> Void
    let duplicate: () -> Void
    let invert: () -> Void
    let remove: () -> Void
    @State private var hovered = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: mask.kind.symbol).font(.system(size: 11)).frame(width: 16)
                .foregroundStyle(chosen ? Theme.accent : Theme.label)
            Text(mask.kind.title).font(Theme.ui(12)).foregroundStyle(chosen ? Theme.paper : Theme.label)
            Text(mask.words).font(Theme.serif(13, italic: true)).foregroundStyle(mask.enabled ? Theme.paper : Theme.dim).lineLimit(1)
            Spacer(minLength: 4)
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
        // The same as the mask's pin on the photograph.
        .contextMenu {
            Button("Duplicate", action: duplicate).disabled(mask.kind == .edges)
            Toggle("Invert", isOn: Binding(get: { mask.invert }, set: { _ in invert() }))
            Toggle("On", isOn: Binding(get: { mask.enabled }, set: { _ in toggle() }))
            Divider()
            Button("Delete", action: remove)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// Tools side by side in one capsule, as the tabs are.
private struct SegmentBar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        HStack(spacing: 2) { content }
            .padding(2)
            .background(Capsule().fill(Color.white.opacity(0.05)))
    }
}

/// A tool: its icon, and its name while held (or always, `named`); red while held.
private struct Segment: View {
    let symbol: String
    let title: String
    let on: Bool
    var named = false
    /// Shares the bar's width with the others.
    var fill = false
    let help: String
    let action: () -> Void
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).font(.system(size: 11, weight: .medium))
                if on || named { Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize() }
            }
            .foregroundStyle(on ? Color.white : hovered ? Color(white: 0.9) : Color(white: 0.66))
            .padding(.horizontal, on || named ? 10 : 0)
            .frame(maxWidth: fill || !(on || named) ? .infinity : nil).frame(height: 22)
            .background(Capsule().fill(on ? Theme.accent.opacity(0.85) : hovered ? Color.white.opacity(0.08) : named && !fill ? Color.white.opacity(0.05) : .clear))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.5)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(title)
    }
}

private extension Double {
    func clamped(to range: ClosedRange<Double>) -> Double { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
