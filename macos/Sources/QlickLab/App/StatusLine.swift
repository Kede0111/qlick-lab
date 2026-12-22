import AppKit
import SwiftUI

/// The status line (§4.7): 28 pt of words in SF 11 `dim`, no icons. On the
/// left, what's happening: the photograph's size and develop time, an
/// export's progress, cropping, or for a moment a library note. On the
/// right, the canvas's tools: Original (hold it), Fit, 100% and the zoom, the
/// only place they are.
struct StatusBar: View {
    let model: EditorModel
    /// The line's width: a narrow one leaves the zoom's slider out, its figure stays.
    @State private var width: CGFloat = 0

    var body: some View {
        HStack(spacing: 16) {
            // Whole or not at all: a narrow window has no room for the preview's size.
            let quiet = width > 0 && width < Self.wordsRoom && model.source != nil && model.mode == .photo && model.libraryNote == nil
                && !model.exporting && model.batch == nil && model.cropSession == nil && !model.renderFailed
            if !quiet { StatusWords(model: model) }
            Spacer(minLength: 12)
            // In the Lab, the filter the strip follows, in sight (the Library says it over its sheet): a
            // photograph a rating or flag takes out of it isn't lost, and × shows them all again.
            if model.mode == .photo, model.library.filter.active {
                StatusLink(title: quiet ? StatusText.filteredShort(shown: model.shownPhotos.count, of: model.library.items.count)
                                : StatusText.filtered(shown: model.shownPhotos.count, of: model.library.items.count),
                           help: "Filtered. Click to show every photograph (⌥⌘L)") {
                    model.library.filter = LibraryFilter()
                }
            }
            if let run = model.batch, run.running {
                StatusLink(title: "Cancel", help: "Stop exporting", action: run.cancel)
            } else if model.exporting {
                StatusLink(title: "Cancel", help: "Stop exporting", action: model.cancelExport)
            }
            if model.source != nil, model.mode == .photo, !model.exporting, model.batch?.running != true {
                // Versions, comparisons, marks and the loupe, out of the photograph's way.
                DevelopBar(model: model)
                StatusTools(model: model, slider: width >= Self.sliderRoom).fixedSize()
            }
        }
        .font(Theme.ui(11))
        .foregroundStyle(Theme.dim)
        .lineLimit(1)
        .padding(.horizontal, 18)
        .frame(height: Theme.Size.statusLine)
        .background(Theme.bg)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .accessibilityElement(children: .contain)
    }

    static let sliderRoom: CGFloat = 1000
    /// Narrower than this, the photograph's size and preview leave their place to the tools.
    static let wordsRoom: CGFloat = 920
}

/// The left-hand words, whichever applies first.
private struct StatusWords: View {
    let model: EditorModel

    var body: some View {
        if let note = model.libraryNote {
            NoteWords(note: note)
        } else if let run = model.batch, run.running {
            HStack(spacing: 14) {
                Text(StatusText.exporting(run.finished, of: run.total))
                ProgressRule(fraction: run.fraction)
            }
            .foregroundStyle(Theme.label)
        } else if let run = model.batch, run.needsAttention {
            BatchOutcome(model: model, run: run)
        } else if model.exporting {
            Text("Exporting \(model.sourceItem.map { model.library.name(of: $0) } ?? "the photograph")")
                .foregroundStyle(Theme.label)
        } else if let session = model.cropSession {
            Text(StatusText.cropping(session.aspect.title, size: session.exportedSize(working: model.workingSize), note: session.levelNote))
        } else if model.renderFailed {
            HStack(spacing: 5) {
                Text("Couldn’t develop").fontWeight(.semibold).foregroundStyle(Theme.paper)
                Text(model.sourceItem.map { model.library.name(of: $0) } ?? "the photograph")
            }
            .foregroundStyle(Theme.label)
            .accessibilityElement(children: .combine)
        } else {
            Text(model.status).textSelection(.enabled).help(model.status)
        }
    }
}

/// The status line's words, apart from the views so they can be tested.
enum StatusText {
    /// "Exporting 5 of 12 photographs": the one under way, counted from 1.
    static func exporting(_ finished: Int, of total: Int) -> String {
        "Exporting \(min(finished + 1, total)) of \(total) " + (total == 1 ? "photograph" : "photographs")
    }

    /// "Filtered · 4 of 12 ×", in the Lab while a filter is on.
    static func filtered(shown: Int, of total: Int) -> String { "Filtered · \(shown) of \(total) ×" }

    /// "2 / 12 ×", in a narrow window.
    static func filteredShort(shown: Int, of total: Int) -> String { "\(shown) / \(total) ×" }

    /// "Cropping · 3:2 · 3936 × 2624 px", then what Auto found.
    static func cropping(_ ratio: String, size: CGSize, note: String? = nil) -> String {
        "Cropping · \(ratio) · \(Int(size.width.rounded())) × \(Int(size.height.rounded())) px" + (note.map { " · \($0)" } ?? "")
    }

    /// The zoom in percent: "34%", "100%", "1600%".
    static func zoom(_ ratio: CGFloat) -> String { "\(Int((ratio * 100).rounded()))%" }

    /// A note's action as the line says it: "Edits Pasted" becomes "Edits
    /// pasted"; stars and one-word notes stay as they are.
    static func action(_ text: String) -> String {
        guard let space = text.firstIndex(of: " ") else { return text }
        return String(text[..<space]) + text[space...].lowercased()
    }

    /// What follows the action: how many photographs, and why.
    static func detail(_ note: EditorModel.LibraryNote) -> String {
        var parts: [String] = []
        if note.count > 1 { parts.append("\(note.count) photographs") }
        if let detail = note.detail { parts.append(detail) }
        return parts.joined(separator: " · ")
    }
}

/// A library note in place of the left-hand words: the action in 600
/// `paper` with the pencil under it, then the rest (§4.7, round 9).
struct NoteWords: View {
    let note: EditorModel.LibraryNote

    var body: some View {
        HStack(spacing: 5) {
            Text(StatusText.action(note.text))
                .fontWeight(.semibold)
                .foregroundStyle(Theme.paper)
                .overlay(alignment: .bottom) { PencilStroke().pencil().frame(height: 5).offset(y: 5) }
            let detail = StatusText.detail(note)
            if !detail.isEmpty { Text(detail).foregroundStyle(Theme.label) }
        }
        .accessibilityElement(children: .combine)
    }
}

/// Hides a library note after 1 s, or 2.5 s when it gives a reason, and
/// reads it to VoiceOver as it comes.
struct LibraryNoteTimer: ViewModifier {
    let model: EditorModel

    func body(content: Content) -> some View {
        content.task(id: model.libraryNote?.serial) {
            guard let note = model.libraryNote else { return }
            let words = [StatusText.action(note.text), StatusText.detail(note)].filter { !$0.isEmpty }.joined(separator: ", ")
            NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested,
                                 userInfo: [.announcement: words, .priority: NSAccessibilityPriorityLevel.high.rawValue])
            try? await Task.sleep(for: .seconds(note.detail == nil ? 1 : 2.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { model.hideLibraryNote(note.serial) }
        }
    }
}

/// "Exported 10 of 12 · **2 failed** Show", after a batch that needs a look.
private struct BatchOutcome: View {
    let model: EditorModel
    let run: BatchRun
    @State private var anchor = MenuAnchor()

    var body: some View {
        HStack(spacing: 5) {
            Text("Exported \(run.exported.count) of \(run.total)" + (run.cancelled ? " · cancelled" : ""))
            if !run.failures.isEmpty {
                Text("·")
                Text("\(run.failures.count) failed").fontWeight(.semibold).foregroundStyle(Theme.paper)
            }
            StatusLink(title: "Show", help: "Show what was exported", underlined: true) {
                if let view = anchor.view { model.presentBatch(view) }
            }
            .background(AnchorView(anchor: anchor))
        }
        .foregroundStyle(Theme.label)
    }
}

/// The export's progress: a 150 pt line in `track` with the pencil's yellow along it.
private struct ProgressRule: View {
    let fraction: Double

    var body: some View {
        ZStack(alignment: .leading) {
            Rectangle().fill(Theme.track).frame(height: 1)
            Rectangle().fill(Theme.accent).frame(width: 150 * min(max(fraction, 0), 1), height: 2)
        }
        .frame(width: 150, height: 2)
        .accessibilityElement()
        .accessibilityLabel("Export progress")
        .accessibilityValue("\(Int((fraction * 100).rounded())) percent")
    }
}

/// A word that acts: `dim`, `label` under the pointer.
private struct StatusLink: View {
    let title: String
    let help: String
    var underlined = false
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(hovered ? Theme.label : Theme.dim)
                .overlay(alignment: .bottom) {
                    if underlined { Rectangle().fill(Theme.track).frame(height: 1).offset(y: 2) }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
    }
}

/// Original (hold it, or \), a 1 × 10 rule, Fit (⌘0), 100% (⇧⌘1), the zoom's
/// slider and its figure. While cropping the canvas doesn't zoom, so they
/// fade.
private struct StatusTools: View {
    let model: EditorModel
    let slider: Bool

    var body: some View {
        let cropping = model.cropping
        // Nothing to compare or zoom when the photograph couldn't be developed.
        let failed = model.renderFailed
        HStack(spacing: 14) {
            OriginalWord(model: model)
            Rectangle().fill(Theme.track).frame(width: 1, height: 10)
            HStack(spacing: 14) {
                ZoomWord(title: "Fit", help: "Fit photograph (⌘0)", on: model.fitImage) { model.zoom(fit: true) }
                ZoomWord(title: "100%", help: "Actual size (⇧⌘1)", on: !model.fitImage && abs(model.zoomShown - 1) < 0.01) { model.zoom(fit: false) }
                ZoomSlider(model: model, slider: slider)
            }
            .opacity(cropping && !failed ? 0.38 : 1)
            .disabled(cropping)
        }
        .opacity(failed ? 0.38 : 1)
        .disabled(failed)
    }
}

/// The zoom: a slider from fitting to 16 to 1, on a scale of doublings, and the figure it shows. A click on the
/// figure picks a step from a menu.
private struct ZoomSlider: View {
    let model: EditorModel
    let slider: Bool

    var body: some View {
        let scale = model.canvasScale
        // Until the canvas first says its zoom, what fitting shows.
        let ratio = model.zoomShown > 0 ? model.zoomShown : scale.ratio ?? scale.fitRatio ?? 1
        HStack(spacing: 6) {
            if slider {
                Slider(value: Binding(get: { log2(Double(ratio)) },
                                      set: { scale.zoom(to: CGFloat(pow(2, $0))) }), in: -3...4)
                    .controlSize(.mini).tint(Theme.accent).frame(width: 84)
                    .help("Zoom")
            }
            Menu {
                Button("Fit") { model.zoom(fit: true) }
                ForEach(CanvasScale.steps, id: \.self) { step in
                    Button(DevelopCommands.zoomTitle(step)) { scale.zoom(to: step) }
                }
            } label: {
                Text(StatusText.zoom(ratio)).monospacedDigit().foregroundStyle(Theme.label)
                    .frame(width: 38, alignment: .trailing).contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .help("Zoom steps")
        }
    }
}

private struct ZoomWord: View {
    let title: String
    let help: String
    let on: Bool
    let action: () -> Void
    @State private var hovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .foregroundStyle(on ? Theme.paper : hovered ? Theme.label : Theme.dim)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// Press and hold to compare with the photograph before developing, like
/// Shows the original. The decode starts when the pointer arrives.
/// While it's held the word is in `paper` with the pencil under it.
private struct OriginalWord: View {
    let model: EditorModel
    @State private var hovered = false

    var body: some View {
        let enabled = model.canShowOriginal, originals = model.showsOriginals
        let on = model.wantsOriginal
        // With Show Originals, the word says so, and Y turns to the development.
        Text(originals ? (on ? "Originals" : "After") : on ? "Before" : "Before / After")
            .foregroundStyle(on ? Theme.paper : hovered && enabled ? Theme.label : Theme.dim)
            .overlay(alignment: .bottom) {
                if on { PencilStroke().pencil().frame(height: 5).offset(y: 5) }
            }
            .contentShape(Rectangle())
            .opacity(enabled || originals ? 1 : 0.38)
            .onHover { over in hovered = over; if over { model.prepareOriginal() } }
            .onTapGesture { model.holdOriginal(!model.holdingOriginal) }
            .allowsHitTesting(enabled)
            .help(originals ? "Showing the originals. Y shows the development." : "Before / After (Y). Hold \\ for a quick look.")
            .accessibilityElement()
            .accessibilityLabel("Show Original")
            .accessibilityAddTraits(.isButton)
            .accessibilityValue(originals ? (on ? "Originals" : "Development") : on ? "On" : "Off")
            // VoiceOver can't hold, so activating it toggles.
            .accessibilityAction { model.holdOriginal(!model.holdingOriginal) }
    }
}

extension CropSession {
    /// The exported photograph's size as cropped, before the border.
    func exportedSize(working: CGSize) -> CGSize {
        if let projected = projectedWorking { return settings.size(of: projected) }
        return working == .zero ? shown.size : settings.size(of: working)
    }
}
