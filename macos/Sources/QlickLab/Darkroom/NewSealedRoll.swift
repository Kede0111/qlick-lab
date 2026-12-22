// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// A sealed Roll about to be made: its name and the film loaded in it, before the shoot or as its photographs are
/// imported.
struct SealedRollDraft: Identifiable, Equatable {
    let id = UUID()
    /// The Box it goes in; nil for the Rolls at the top.
    var box: UUID?
    var name = "New Roll"
    var film: String
    /// Asked by the import, which then puts its photographs in it.
    var importing = false
}

extension LabState {
    func newSealedRoll(in box: UUID? = nil, importing: Bool = false) {
        guard projects.isOpen, !model.films.isEmpty else { return NSSound.beep() }
        sealedRollDraft = SealedRollDraft(box: box, film: model.newPhotoFilm, importing: importing)
    }

    /// Makes the Roll, sealed with its film in it: one undo step. The import takes it; otherwise it opens.
    @discardableResult func finishSealedRoll(_ draft: SealedRollDraft) -> Holder? {
        sealedRollDraft = nil
        var made: Holder?
        undoable("New Sealed Roll") {
            let box = draft.box ?? projects.looseBoxID()
            guard let roll = projects.createRoll(named: draft.name, in: box) else { return false }
            projects.changeRoll(roll.id, in: box) { $0.look = "film:" + draft.film; $0.sealedAt = Date() }
            made = .roll(roll.id, box: box)
            return true
        }
        guard case .roll(let id, let box)? = made else { return nil }
        if draft.importing {
            importer.options.boxID = box; importer.options.boxRollID = id
        } else {
            if let inside = draft.box { sidebarFold.unfold(.box(inside)) }
            open(.roll(id, box: box))
        }
        return made
    }

    /// The Import room, its photographs going into the Roll.
    func importInto(_ holder: Holder) {
        guard case .roll(let id, let box) = holder else { return }
        importer.options.boxID = box; importer.options.boxRollID = id
        show(.importer)
    }
}

extension ImportSession {
    /// The photographs go into a sealed Roll: the grid doesn't show them.
    var sealsImport: Bool { chosenHolder.map(model.lab.projects.isSealed) ?? false }

    /// The sealed Roll chosen is still empty: it was loaded for the photographs about to be imported, and stays chosen
    /// when their card is opened.
    var awaitsSealedRoll: Bool { sealsImport && chosenHolder.map { model.lab.projects.frames(of: $0).isEmpty } ?? false }
}

/// The counter's films to choose from, the one chosen ringed in red pencil, and the cartridge as it will be.
struct NewSealedRollSheet: View {
    let lab: LabState
    @State var draft: SealedRollDraft
    @FocusState private var focused: Bool

    var body: some View {
        let model = lab.model
        let film = model.films.first { $0.id == draft.film }
        let ready = !draft.name.trimmingCharacters(in: .whitespaces).isEmpty
        HStack(spacing: 0) {
            VStack(spacing: 20) {
                Spacer(minLength: 0)
                CartridgeArt(film: film?.name ?? "", stock: film, process: .of(film, papers: model.papers), height: 250, tape: draft.name)
                Spacer(minLength: 0)
                TextField("Roll name", text: $draft.name).textFieldStyle(.roundedBorder).focused($focused).onSubmit(finish)
            }
            .padding(24)
            .frame(width: 240)
            .background(Color(white: 0.035))
            VStack(alignment: .leading, spacing: 0) {
                Text("New Sealed Roll").font(Theme.title(17)).foregroundStyle(Theme.paper).padding(.horizontal, 24).padding(.top, 22).padding(.bottom, 12)
                ScrollViewReader { reader in
                    ScrollView(.vertical) {
                        VStack(alignment: .leading, spacing: 14) {
                            ForEach(StockGroup.films(model.listedFilms(keeping: [draft.film]), papers: model.papers)) { group in
                                CapsLabel(group.title)
                                LazyVGrid(columns: [GridItem(.adaptive(minimum: 88, maximum: 110), spacing: 10, alignment: .top)], spacing: 14) {
                                    ForEach(group.stocks) { stock in choice(stock) }
                                }
                            }
                        }
                        .padding(.horizontal, 24).padding(.vertical, 8)
                    }
                    .onAppear { reader.scrollTo(draft.film, anchor: .center) }
                }
                HStack(spacing: 8) {
                    Spacer()
                    Button("Cancel") { lab.sealedRollDraft = nil }.buttonStyle(QPillButtonStyle()).keyboardShortcut(.cancelAction)
                    Button("Load the Film", action: finish).buttonStyle(QPrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(!ready)
                }
                .padding(.horizontal, 24).padding(.vertical, 16)
            }
        }
        .frame(width: 780, height: 520)
        .background(Theme.panel)
        .environment(\.colorScheme, .dark)
        .onAppear { focused = true }
    }

    private func choice(_ stock: Stock) -> some View {
        let on = stock.id == draft.film
        return Button { draft.film = stock.id } label: {
            VStack(spacing: 7) {
                CartridgeArt(film: stock.name, stock: stock, process: .of(stock, papers: lab.model.papers), height: 84)
                    .padding(.horizontal, 16).padding(.vertical, 9)
                    .overlay {
                        if on {
                            Canvas { context, size in
                                for stroke in GreasePencil.ring(in: CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5), seed: stock.id, weight: 2.8) {
                                    context.fill(Path(stroke.path()), with: .color(Theme.accent.opacity(stroke.opacity)))
                                }
                            }
                        }
                    }
                Text(stock.name).font(.system(size: 11, weight: on ? .semibold : .regular)).foregroundStyle(on ? Theme.paper : Theme.dim)
                    .multilineTextAlignment(.center).lineLimit(2).frame(maxWidth: .infinity)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .id(stock.id)
        .accessibilityLabel(stock.name)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func finish() {
        guard !draft.name.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        lab.finishSealedRoll(draft)
    }
}

/// A frame of the import that goes into a sealed Roll: the back of its film, never the photograph.
struct LatentFrame: View {
    var body: some View {
        Canvas { context, size in
            let h = min(size.height * 0.86, size.width * 0.86 / 1.5 * 35 / 24), mm = h / 35, w = min(size.width, 38 * mm)
            let strip = CGRect(x: (size.width - w) / 2, y: (size.height - h) / 2, width: w, height: h)
            context.fill(Path(strip), with: .color(Color(red: 0.2, green: 0.16, blue: 0.16)))
            var x = strip.minX + 1.4 * mm
            while x + 2 * mm < strip.maxX {
                for y in [strip.minY + 2 * mm, strip.maxY - 4.8 * mm] {
                    context.fill(Path(roundedRect: CGRect(x: x, y: y, width: 2 * mm, height: 2.8 * mm), cornerRadius: 0.5 * mm), with: .color(Color(white: 0.085)))
                }
                x += 4.75 * mm
            }
            context.fill(Path(CGRect(x: strip.midX - 18 * mm, y: strip.midY - 12 * mm, width: 36 * mm, height: 24 * mm)), with: .color(.black.opacity(0.18)))
        }
        .accessibilityLabel("Sealed")
    }
}
