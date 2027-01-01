// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

extension EditorModel {
    /// A quarter turn of the photograph, at once; while cropping, with the crop.
    func quarterTurn(clockwise: Bool) {
        if cropping { return turn(clockwise: clockwise) }
        let turns = (Int(value("io.rotate_cw").double) + (clockwise ? 1 : 3)) % 4
        set("io.rotate_cw", .number(Double(turns)))
        zoom(fit: true)
    }

    /// Opens the crop tool if it isn't, and levels the photograph by its lines there, to keep or to cancel.
    func autoStraighten() {
        if !cropping, awaitsDevelop { return onceDeveloped { $0.autoStraighten() } }
        if !cropping { beginCrop() }
        cropSession?.autoStraighten(image, engine: engine)
    }
}

/// Develop's tools in a bar over the photograph: what the menus hold, at a click (View › Panels › Toolbar). What the
/// status line already has (the zoom, the loupe) isn't here too.
struct DevelopToolbar: View {
    let model: EditorModel
    private var lab: LabState { model.lab }

    var body: some View {
        // A narrow window closes the tools up, so that none is cut off at the ends.
        ViewThatFits(in: .horizontal) {
            tools(.full)
            tools(.close)
            tools(.tight)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 36)
        .background(Theme.bg)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.05)).frame(height: 1) }
        .environment(\.colorScheme, .dark)
    }

    /// How far a narrow window closes the bar up: the word and the widths first, then the gaps. Every tool stays.
    private enum Fit { case full, close, tight }

    private func tools(_ fit: Fit) -> some View {
        let photo = model.source != nil && !model.renderFailed, compact = fit != .full
        return HStack(spacing: compact ? 0 : 2) {
            // The Lab's two views of the same photographs, one click (or G) apart.
            LabSheetToggle(lab: lab).padding(.trailing, 6)
            group {
                tool("arrow.uturn.backward", "Undo (⌘Z)") { NSApp.sendAction(Selector(("undo:")), to: nil, from: nil) }
                tool("arrow.uturn.forward", "Redo (⇧⌘Z)") { NSApp.sendAction(Selector(("redo:")), to: nil, from: nil) }
            }
            group {
                tool("rotate.left", "Rotate Left (⌥⌘R)") { model.quarterTurn(clockwise: false) }.disabled(!photo)
                tool("rotate.right", "Rotate Right (⌘R)") { model.quarterTurn(clockwise: true) }.disabled(!photo)
            }
            // The crop tool by name: it also straightens, by hand or by itself.
            group {
                ToolButton(on: model.cropping, help: model.cropping ? "Apply the crop (R)" : "Crop and Straighten (R)", action: { model.cropping ? model.endCrop(apply: true) : model.beginCrop() }) {
                    HStack(spacing: 5) {
                        Image(systemName: "crop").font(.system(size: 12, weight: .medium))
                        if !compact { Text("Crop").font(.system(size: 11, weight: .medium)).fixedSize() }
                    }
                    .padding(.horizontal, compact ? 0 : 6)
                }.disabled(!photo)
                // While cropping, Auto beside the dial does it.
                tool("level", "Straighten Automatically", action: model.autoStraighten).disabled(!photo || model.cropping)
            }
            // The printer's hands: spotting before the film, dodging and burning at the enlarger.
            group {
                tool("circle.dotted", "Spotting", on: model.retouch.tool == .spotting) { model.retouch.take(.spotting) }
                    .disabled(!photo || model.cropping)
                tool("circle.lefthalf.filled", "Dodge & Burn", on: model.retouch.tool == .dodgeBurn) { model.retouch.take(.dodgeBurn) }
                    .disabled(!photo || model.cropping)
                ToolButton(on: lab.testStrip.shown, help: "Test Strip: click the band with the right exposure", action: lab.testStrip.toggle) { TestStripGlyph() }
                    .disabled(!photo || !lab.testStrip.available)
            }
            group {
                tool("pencil.and.scribble", "Annotate (⌥⌘9)", on: lab.annotating) { lab.annotating.toggle() }.disabled(!photo || model.cropping)
            }
            // The zoom and the loupe are under the photograph, in the status line; before and after are Y (and the
            // status line's word), side by side is Compare's.
            group {
                tool("doc.on.doc", "Copy Edits (⇧⌘C)") { model.copyEdits() }.disabled(!model.canCopyEdits)
                tool("doc.on.clipboard", "Paste Edits (⇧⌘V)") { model.pasteEdits() }.disabled(!model.canPasteEdits)
                tool("arrow.counterclockwise", "Reset Edits (⇧⌘R)") { model.resetEdits(of: model.sourceItem.map { [$0] }) }.disabled(!model.canChangeEdits)
            }
            group {
                tool("info.circle", "Information: what the camera recorded (⌘I)", on: lab.infoVisible) { lab.infoVisible.toggle() }.disabled(!photo)
            }
            Spacer(minLength: 8)
            BackgroundActivity(model: model).padding(.trailing, 8)
            // Exporting is Print's (⌘3), and File › Export (⌘S).
            group {
                tool("sidebar.left", "Sidebar (Tab)", on: lab.sidebarVisible) { lab.sidebarVisible.toggle() }
                tool("film", "Film Strip (⌥⌘F)", on: model.filmstripOpen) { model.toggleFilmstrip() }
                // The light table, as on the contact sheet: the photograph on white, or back on black.
                tool("lightbulb", "Light Table (⌥⇧⌘L)", on: model.lab.sheet.lightTable) { model.lab.sheet.lightTable.toggle() }
                tool("scribble", "Annotations", on: lab.developAnnotations) { lab.annotating = false; lab.developAnnotations.toggle() }
                tool("sidebar.right", "Adjustments (⌥⌘I)", on: model.inspectorVisible) { model.togglePane(.adjustments) }
            }
        }
        .padding(.horizontal, compact ? 8 : 12)
        .environment(\.toolWidth, compact ? 22 : 28)
        .environment(\.toolGap, fit == .tight ? 0 : 2)
    }

    private func group<Content: View>(@ViewBuilder _ content: @escaping () -> Content) -> some View {
        ToolGroup(content: content)
    }

    private func tool(_ symbol: String, _ help: String, on: Bool = false, action: @escaping () -> Void) -> some View {
        ToolButton(on: on, help: help, action: action) { Image(systemName: symbol).font(.system(size: 12, weight: .medium)) }
    }
}

private extension EnvironmentValues {
    /// The least width of a tool's picture.
    @Entry var toolWidth: CGFloat = 28
    /// The room on either side of it; the groups stand three times as far apart.
    @Entry var toolGap: CGFloat = 2
}

private struct ToolGroup<Content: View>: View {
    @ViewBuilder let content: () -> Content
    @Environment(\.toolGap) private var gap

    var body: some View {
        HStack(spacing: 0) { content() }
            .padding(2)
            .background(Capsule().fill(Color.white.opacity(0.05)))
            .padding(.trailing, max(gap * 3, 2))
    }
}

private struct ToolButton<Label: View>: View {
    let on: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label
    @State private var hovered = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.toolWidth) private var width
    @Environment(\.toolGap) private var gap

    var body: some View {
        Button(action: action) {
            label()
                .foregroundStyle(on ? Color.white : hovered ? Color(white: 0.9) : Color(white: 0.66))
                .frame(minWidth: width).padding(.horizontal, gap).frame(height: 24)
                .background(Capsule().fill(on ? Theme.accent.opacity(0.85) : hovered ? Color.white.opacity(0.08) : .clear))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .opacity(enabled ? 1 : 0.35)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
    }
}
