// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// The Annotate tool's tools, at the foot of the photograph in Develop and of the contact sheet: six of them, one for
/// every element. Over them, the elements and the versions of the one taken. The line and the ink are the next drawing's,
/// and the selected one's.
struct AnnotatePalette: View {
    /// Black, as the bars: glass turns the grey of the light table, and the tools on it can't be read.
    static let slate = Color(white: 0.04)
    @Bindable var desk: AnnotateDesk

    var body: some View {
        VStack(spacing: 8) {
            if desk.showsVersions, let kind = desk.tool.kind, AnnotateTool.elements.contains(kind) {
                AnnotateElements(desk: desk, kind: kind)
                    .transition(.opacity)
            }
            HStack(spacing: 2) {
                tool(.pointer)
                rule
                tool(.draw(.pencil)); tool(.draw(.brush)); tool(.eraser)
                rule
                tool(.draw(.text)); tool(.draw(desk.element))
                rule
                HStack(spacing: 8) {
                    Capsule().fill(Color(white: 0.62)).frame(width: 12, height: 1)
                    Slider(value: Binding { desk.options.scale } set: { desk.thickness($0) }, in: 0...1) { desk.size($0) }
                        .controlSize(.mini).tint(Theme.accent).frame(width: 96)
                        .help("Thickness ([ ])").accessibilityLabel("Thickness")
                    Capsule().fill(Color(white: 0.62)).frame(width: 12, height: 5)
                }
                .padding(.horizontal, 6)
                .disabled(still).opacity(still ? 0.35 : 1)
                rule
                ForEach(SheetMark.Ink.allCases, id: \.self) { ink in
                    choice(false, ink.rawValue.capitalized) { desk.dip(ink) } label: {
                        Circle().fill(Color(cgColor: ink.colour)).frame(width: 14, height: 14)
                            .overlay(Circle().strokeBorder(Color.white.opacity(ink == .black ? 0.45 : 0), lineWidth: 1))
                            .padding(3)
                            .overlay(Circle().strokeBorder(Theme.paper.opacity(desk.options.ink == ink ? 1 : 0), lineWidth: 1.5))
                    }
                    .accessibilityAddTraits(desk.options.ink == ink ? .isSelected : [])
                }
            }
            .padding(.horizontal, 10).frame(height: 44)
            .background(Capsule().fill(Self.slate).overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5)))
        }
        .fixedSize()
        .animation(Theme.quick, value: desk.showsVersions)
    }

    /// Nothing in hand has a line to change.
    private var still: Bool { desk.tool.kind == nil && desk.selected.isEmpty }

    private var rule: some View { Rectangle().fill(Color.white.opacity(0.14)).frame(width: 1, height: 18).padding(.horizontal, 6) }

    fileprivate func tool(_ tool: AnnotateTool) -> some View {
        let on = desk.tool == tool
        return choice(on, "\(tool.title) (\(tool.key.uppercased()))") { desk.take(tool) } label: {
            Image(systemName: tool.symbol).font(.system(size: 14, weight: .regular)).foregroundStyle(on ? Theme.paper : Color(white: 0.72))
        }
    }

    private func choice<Label: View>(_ on: Bool, _ help: String, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label().frame(width: 30, height: 30)
                .background(Circle().fill(Color.white.opacity(on ? 0.18 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// The elements, and under them the versions of the one in hand, drawn as they'll be laid; the first gives another at
/// each click.
private struct AnnotateElements: View {
    let desk: AnnotateDesk
    let kind: SheetMark.Kind

    var body: some View {
        let held = desk.variant(kind), count = InkShapes.count(kind)
        VStack(spacing: 6) {
            HStack(spacing: 3) {
                ForEach(AnnotateTool.elements, id: \.self) { one in
                    let tool = AnnotateTool.draw(one)
                    cell(one == kind, "\(tool.title) (\(tool.key.uppercased()))") { desk.tool = tool } label: {
                        Image(systemName: tool.symbol).font(.system(size: 14, weight: .regular)).foregroundStyle(one == kind ? Theme.paper : Color(white: 0.72))
                    }
                }
            }
            if count > 1 {
                Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
                HStack(spacing: 3) {
                    cell(held == nil, "Another each time (N)") { desk.hold(nil, of: kind) } label: {
                        Image(systemName: "shuffle").font(.system(size: 12)).foregroundStyle(held == nil ? Theme.paper : Color(white: 0.72))
                    }
                    ForEach(0..<count, id: \.self) { variant in
                        cell(held == variant, "\(kind.title) \(variant + 1)") { desk.hold(variant, of: kind) } label: {
                            InkSample(kind: kind, variant: variant).opacity(held == variant || held == nil ? 1 : 0.7)
                        }
                    }
                }
            }
        }
        .fixedSize()
        .padding(.horizontal, 8).padding(.vertical, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: Theme.Radius.control, style: .continuous)
            shape.fill(AnnotatePalette.slate).overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
        }
    }

    private func cell<Label: View>(_ on: Bool, _ help: String, action: @escaping () -> Void, @ViewBuilder label: () -> Label) -> some View {
        Button(action: action) {
            label().frame(width: 40, height: 32)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(on ? 0.18 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(help).accessibilityLabel(help)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

/// A version of an element, small, in white.
struct InkSample: View {
    let kind: SheetMark.Kind
    let variant: Int

    var body: some View {
        Canvas { context, size in
            var rect = CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5)
            if [.ring, .cross, .star].contains(kind) { rect = CGRect(x: rect.midX - rect.height / 2, y: rect.minY, width: rect.height, height: rect.height) }
            let from: CGPoint, to: CGPoint
            switch kind {
            case .arrow: (from, to) = (CGPoint(x: rect.minX, y: rect.maxY - 2), CGPoint(x: rect.maxX, y: rect.minY + 4))
            case .line: (from, to) = (CGPoint(x: rect.minX, y: rect.midY + 1), CGPoint(x: rect.maxX, y: rect.midY - 1))
            default: (from, to) = (rect.origin, CGPoint(x: rect.maxX, y: rect.maxY))
            }
            let strokes = InkShapes.strokes(kind, variant: variant, from: from, to: to, weight: kind == .scribble ? 1 : 1.35, seed: 11)
            for path in BristleInk.paths(strokes, seed: 11, plain: kind != .block) { context.fill(Path(path), with: .color(Theme.paper)) }
        }
        .accessibilityHidden(true)
    }
}

/// The tool's glass, over the photograph in Develop (`single`) or over the contact sheet.
struct AnnotateHost: NSViewRepresentable {
    let model: EditorModel
    let single: Bool

    func makeNSView(context: Context) -> AnnotateCanvas {
        let canvas = AnnotateCanvas(model: model, single: single)
        model.lab.annotateDesk.canvas = canvas
        DispatchQueue.main.async { canvas.window?.makeFirstResponder(canvas) }
        return canvas
    }

    func updateNSView(_ canvas: AnnotateCanvas, context: Context) {}

    /// The keys go back to what's underneath.
    static func dismantleNSView(_ canvas: AnnotateCanvas, coordinator: ()) {
        guard let window = canvas.window, let first = window.firstResponder as? NSView, first.isDescendant(of: canvas) else { return }
        window.makeFirstResponder(canvas.single ? nil : canvas.lab.sheetView)
    }
}
