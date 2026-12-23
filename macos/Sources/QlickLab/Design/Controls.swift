// Qlick Lab — GPL-3.0-only. The controls shared with QLab: capital labels, Liquid Glass, the red main button,
// pills, icon buttons, segmented choices and the lab's mark. Their tokens are in Theme.swift.
import AppKit
import SwiftUI

/// QLab's small capital label.
struct CapsLabel: View {
    let text: String
    var size: CGFloat = Theme.Caps.size
    var color: Color = Theme.dim
    init(_ text: String, size: CGFloat = Theme.Caps.size, color: Color = Theme.dim) { self.text = text; self.size = size; self.color = color }
    var body: some View {
        Text(text.uppercased()).font(Theme.caps(size)).tracking(size * Theme.Caps.tracking).foregroundStyle(color).lineLimit(1)
    }
}

// MARK: Liquid Glass

/// `glass(_:)`: Liquid Glass, or the solid black of "Solid surfaces" (`Theme.solidKey`).
struct GlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S
    var interactive = false
    @AppStorage(Theme.solidKey) private var solid = false

    func body(content: Content) -> some View {
        if solid {
            // Nothing shows through, so the edge carries the separation: a hairline marked enough to be seen on black.
            content.background(shape.fill(Theme.film))
                .overlay(shape.strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
        } else if #available(macOS 26.0, *) {
            content.glassEffect(interactive ? .regular.interactive() : .regular, in: shape)
        } else {
            content.background(shape.fill(.ultraThinMaterial).environment(\.colorScheme, .dark))
                .overlay(shape.strokeBorder(Color.white.opacity(0.1), lineWidth: 0.5))
        }
    }
}

extension View {
    /// A floating Liquid Glass surface (macOS 26+); a dark material with a hairline edge before that. With Settings'
    /// "Solid surfaces", the lab's black with a hairline, as QLab draws its panels, and nothing shows through.
    /// Used for what floats over photographs or the sheet: bars, HUDs, panels. Never for the photographs themselves.
    func glass<S: InsettableShape>(_ shape: S = Capsule(), interactive: Bool = false) -> some View {
        modifier(GlassSurface(shape: shape, interactive: interactive))
    }

    /// Groups neighbouring glass shapes so they blend as one material (macOS 26+).
    @ViewBuilder func glassGroup(spacing: CGFloat = 8) -> some View {
        if #available(macOS 26.0, *) { GlassEffectContainer(spacing: spacing) { self } } else { self }
    }
}

/// The one red button of a screen: its main action.
struct QPrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.caps(12, weight: .semibold))
            .padding(.horizontal, 14).frame(height: 28)
            .background(Capsule().fill(enabled ? Theme.accent : Theme.raised))
            .foregroundStyle(enabled ? Color.white : Theme.dim)
            .opacity(configuration.isPressed ? 0.78 : 1)
            .contentShape(Capsule())
    }
}

/// Thin pill for secondary actions; `active` fills it white, as QLab's.
struct QPillButtonStyle: ButtonStyle {
    var active = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(Theme.caps(12))
            .padding(.horizontal, 11).frame(height: 26)
            .background(Capsule().fill(active ? Theme.paper : Color.white.opacity(configuration.isPressed ? 0.16 : 0.08)))
            .foregroundStyle(active ? Theme.film : Theme.paper)
            .opacity(enabled ? 1 : 0.4)
            .contentShape(Capsule())
    }
}

/// A square icon button for bars.
struct QIconButton: View {
    let symbol: String
    var help: String
    var active = false
    var action: () -> Void
    @State private var hovered = false
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Theme.accent : (hovered ? Theme.paper : Color(white: 0.72)))
                .frame(width: 28, height: 26)
                .background(RoundedRectangle(cornerRadius: Theme.Radius.thumbnail, style: .continuous).fill(Color.white.opacity(active ? 0.1 : hovered ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovered = $0 }
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Two- or three-way choice: the selected segment is white on a faint track (red is kept for marks and actions).
struct QSegmented<T: Hashable>: View {
    let options: [(value: T, title: String, help: String)]
    @Binding var selection: T
    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let on = option.value == selection
                Button { selection = option.value } label: {
                    Text(option.title).font(Theme.caps(11.5, weight: on ? .semibold : .regular)).lineLimit(1).fixedSize()
                        .foregroundStyle(on ? Theme.film : Color(white: 0.75))
                        .padding(.horizontal, 10).frame(height: 22)
                        .background(Capsule().fill(on ? Theme.paper : .clear))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .help(option.help)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Capsule().fill(Color.white.opacity(0.07)))
        .animation(Theme.quick, value: selection)
    }
}

/// The same choice where a bar has no room for its words: the one chosen, and the others in its menu.
struct QChoiceMenu<T: Hashable>: View {
    let options: [(value: T, title: String, help: String)]
    @Binding var selection: T
    var body: some View {
        let chosen = options.first { $0.value == selection }
        Menu {
            Picker("", selection: $selection) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in Text(option.title).tag(option.value) }
            }
            .pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 5) {
                Text(chosen?.title ?? "").font(Theme.caps(11.5, weight: .semibold)).foregroundStyle(Theme.paper).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.dim)
            }
            .padding(.horizontal, 10).frame(height: 26)
            .background(Capsule().fill(Color.white.opacity(0.07)))
            .contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .help(chosen?.help ?? "")
    }
}

/// `QSegmented`, or its menu in a narrow bar.
struct QChoice<T: Hashable>: View {
    let options: [(value: T, title: String, help: String)]
    @Binding var selection: T
    var menu: Bool
    var body: some View {
        if menu { QChoiceMenu(options: options, selection: $selection) } else { QSegmented(options: options, selection: $selection) }
    }
}

/// The app's mark: a grease-pencil ring, the gesture the whole lab is built on.
struct QMark: View {
    var size: CGFloat = 18
    /// The lab's logo (`LogoMark` in the asset catalogue). A build without the compiled catalogue (`swift run`)
    /// draws the red pencil ring instead.
    private static let logo: NSImage? = NSImage(named: "LogoMark")

    var body: some View {
        if let logo = Self.logo {
            Image(nsImage: logo).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                .frame(width: size, height: size)
                .accessibilityHidden(true)
        } else {
            ring
        }
    }

    private var ring: some View {
        Canvas { context, canvas in
            let rect = CGRect(origin: .zero, size: canvas).insetBy(dx: canvas.width * 0.1, dy: canvas.height * 0.1)
            for stroke in GreasePencil.ring(in: rect, seed: "Qlick Lab", weight: canvas.width / 9) {
                context.fill(Path(stroke.path()), with: .color(Theme.accent.opacity(stroke.opacity)))
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

extension View {
    /// What an empty field asks for, in the readable grey: the system draws its own prompts too faint on the lab's dark.
    func quietPrompt(_ words: String, empty: Bool) -> some View {
        overlay(alignment: .topLeading) {
            if empty { Text(words).foregroundStyle(Theme.quiet).lineLimit(1).allowsHitTesting(false).accessibilityHidden(true) }
        }
        .accessibilityLabel(words)
    }
}

/// A search field in a capsule, for the shelves (recipes, stocks).
struct ShelfSearch: View {
    let prompt: String
    @Binding var query: String
    var width: CGFloat = 220

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.dim)
            TextField("", text: $query).quietPrompt(prompt, empty: query.isEmpty).textFieldStyle(.plain).font(.system(size: 12.5))
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Theme.dim) }
                    .buttonStyle(.plain).help("Clear the search")
            }
        }
        .padding(.horizontal, 10).frame(width: width, height: 28)
        .background(Capsule().fill(Color.white.opacity(0.07)))
    }
}

/// The Lab's switch between Develop, the contact sheet and its annotations, the same photographs each way: one click,
/// or G between the first two.
struct LabSheetToggle: View {
    let lab: LabState

    var body: some View {
        let key = "G"
        QSegmented(options: [(Workspace.develop, "Develop", "Develop the photograph (\(key))"), (.contactSheet, "Contact Sheet", "The contact sheet of the same photographs (\(key))"),
                             (.annotate, "Annotate", "Draw on the contact sheet (⌥⌘9)")],
                   selection: Binding(get: { lab.workspace }, set: { if $0 != lab.workspace { lab.show($0) } }))
            .fixedSize()
            .accessibilityLabel("Develop, contact sheet or annotations")
    }
}
