// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// The contact sheet's room, or the darkroom in its place while the Roll open is sealed. The contact sheet is made
/// behind it once the light is on, and the darkroom fades out.
struct DarkroomGate<Sheet: View>: View {
    let model: EditorModel
    @ViewBuilder let sheet: () -> Sheet

    var body: some View {
        let lab = model.lab, holder = lab.darkroomHolder
        ZStack {
            if lab.openSealedRoll == nil { sheet() }
            if let holder { DarkroomRoom(model: model, holder: holder).id(holder).transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.7), value: holder == nil)
    }
}

/// A sealed Roll in the darkroom. In the light, its cartridge on the counter: pull the film out, or Develop, and the
/// safelight comes on, the paper goes in the bath and the contact sheet comes up frame by frame. The pointer agitates
/// the bath: the frames under it come up sooner.
struct DarkroomRoom: View {
    let model: EditorModel
    let holder: Holder
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var pulled: CGFloat = 0
    @State private var sheet: DarkroomSheet?
    @State private var bath = BathMotion()

    private var lab: LabState { model.lab }
    private var darkroom: Darkroom { model.lab.darkroom }
    private var roll: BoxRoll? {
        guard case .roll(let id, let box) = holder else { return nil }
        return lab.projects.boxRoll(id, in: box)?.roll
    }

    var body: some View {
        let film = model.films.first { $0.id == (roll?.filmID ?? model.newPhotoFilm) }
        let process = FilmProcess.of(film, papers: model.papers)
        let developing = darkroom.paper == holder
        GeometryReader { geometry in
            let room = CGSize(width: geometry.size.width, height: max(geometry.size.height - Instruments.height, 1))
            ZStack(alignment: .top) {
                DarkroomLight(developing: developing, stage: darkroom.stage, stageBegan: darkroom.stageBegan, still: still)
                Group {
                    if developing {
                        if let sheet { BathView(darkroom: darkroom, sheet: sheet, name: roll?.name ?? "", motion: bath, still: still, sideways: lab.sheet.sidewaysVerticals) }
                    } else {
                        counter(room, film: film, process: process)
                            .transition(.asymmetric(insertion: .opacity, removal: .opacity.combined(with: .move(edge: .leading))))
                    }
                }
                .frame(width: room.width, height: room.height)
                Instruments(model: model, holder: holder, roll: roll, film: film, process: process, developing: developing, wide: room.width > 860,
                            develop: develop)
                    .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .onChange(of: SheetKey(count: developing ? darkroom.frames.count : 0, room: room), initial: true) { _, key in
                guard key.count > 0 else { return }
                var made = DarkroomSheet(count: key.count, room: CGSize(width: key.room.width - 130, height: key.room.height - 92))
                made.print(film: film?.name ?? "", ink: film.map { $0.bw ? .blackAndWhite : $0.positive ? .slide : .negative } ?? .negative)
                sheet = made
            }
        }
        .background(Color.black)
        .clipped()
        .animation(.easeInOut(duration: 0.6), value: developing)
        .environment(\.colorScheme, .dark)
        // Left before the light is on, the Roll stays sealed.
        .onDisappear { if darkroom.paper == holder { darkroom.leave() } }
    }

    private struct SheetKey: Equatable { let count: Int, room: CGSize }

    private func develop() {
        withAnimation(.easeInOut(duration: 0.6)) { darkroom.develop(holder) }
    }

    /// The cartridge on the counter, its leader to pull.
    private func counter(_ room: CGSize, film: Stock?, process: FilmProcess) -> some View {
        let height = min(room.height * 0.62, 330, room.width * 0.4)
        let w = CartridgeArt.width(height), rest = CartridgeArt.rest(height)
        let left = max((room.width - w - rest) / 2 - height * 0.12, 20)
        let empty = roll?.frames.isEmpty ?? true
        return CartridgeArt(film: film?.name ?? "", stock: film, process: process, height: height, count: roll?.frames.count ?? 0, tape: roll?.name,
                            pulled: pulled, leader: max(room.width - left - w, 1))
            .contentShape(Rectangle().path(in: CGRect(x: w * 0.9, y: height * 0.1, width: rest + pulled + height * 0.1, height: height * 0.8)))
            .onHover { inside in if !empty { inside ? NSCursor.openHand.set() : NSCursor.arrow.set() } }
            .gesture(DragGesture(minimumDistance: 1)
                .onChanged { drag in
                    guard !empty else { return }
                    NSCursor.closedHand.set()
                    pulled = max(drag.translation.width, 0)
                }
                .onEnded { _ in
                    NSCursor.arrow.set()
                    if pulled > height * 0.5 { develop() }
                    withAnimation(.spring(response: 0.4, dampingFraction: 0.72)) { pulled = 0 }
                })
            .help(empty ? "" : "Pull the film out to develop it")
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, left)
            .frame(width: room.width, height: room.height)
    }
}

// MARK: Light

/// The light in the darkroom: a lamp over the counter, the red safelight while the paper is in the baths, then the
/// tube that flickers before it's on.
enum Lamp {
    /// How far the white light is on, `t` seconds after the switch.
    static func white(_ t: Double, still: Bool) -> Double {
        if still { return min(max(t / 0.8, 0), 1) }
        switch t {
        case ..<0.05: return 0
        case ..<0.11: return 0.7
        case ..<0.24: return 0.04
        case ..<0.3: return 0.85
        case ..<0.46: return 0.1
        default: return min(0.55 + (t - 0.46) * 1.5, 1)
        }
    }
    static let safe = (red: 1.0, green: 0.13, blue: 0.075)
    /// What the light lets through on the paper.
    static func tint(_ white: Double) -> Color {
        // Dim enough for the light on the liquid to show on white paper.
        Color(.sRGB, red: 0.8 + 0.2 * white, green: safe.green * 0.6 + (1 - safe.green * 0.6) * white, blue: safe.blue * 0.6 + (1 - safe.blue * 0.6) * white)
    }
}

private struct DarkroomLight: View {
    let developing: Bool
    let stage: Darkroom.Stage
    let stageBegan: Date
    let still: Bool

    var body: some View {
        ZStack {
            Rectangle().fill(RadialGradient(colors: [Color(white: 0.145), Color(white: 0.05), Color(white: 0.018)], center: UnitPoint(x: 0.5, y: 0.34), startRadius: 0, endRadius: 760))
            if developing {
                TimelineView(.animation(paused: stage != .lights)) { time in
                    let white = stage == .lights ? Lamp.white(time.date.timeIntervalSince(stageBegan), still: still) : 0
                    ZStack {
                        Color.black
                        Rectangle().fill(RadialGradient(colors: [Color(red: 0.42, green: 0.022, blue: 0.012), Color(red: 0.15, green: 0.006, blue: 0.004), Color(red: 0.03, green: 0, blue: 0)],
                                                        center: UnitPoint(x: 0.5, y: 0.04), startRadius: 0, endRadius: 900)).opacity(1 - white)
                        Rectangle().fill(RadialGradient(colors: [Color(white: 0.3), Color(white: 0.13), Color(white: 0.06)],
                                                        center: UnitPoint(x: 0.5, y: 0.04), startRadius: 0, endRadius: 900)).opacity(white)
                    }
                }
                .transition(.opacity)
            }
        }
    }
}

// MARK: The bath

/// The rings the pointer makes on the bath. Read as each picture of the bath is drawn, never observed.
@MainActor final class BathMotion {
    struct Ring { let at: CGPoint, since: Date }
    var rings: [Ring] = []
    var last: (at: CGPoint, time: Date)?

    func moved(to point: CGPoint) -> Double {
        let now = Date()
        defer { last = (point, now) }
        guard let last else { return 0 }
        rings.removeAll { now.timeIntervalSince($0.since) > 2 }
        if rings.last.map({ now.timeIntervalSince($0.since) > 0.13 && hypot($0.at.x - point.x, $0.at.y - point.y) > 14 }) ?? true { rings.append(Ring(at: point, since: now)) }
        return min(now.timeIntervalSince(last.time), 0.1)
    }
}

/// The tray, the paper under its liquid, and the contact sheet coming up on it.
private struct BathView: View {
    let darkroom: Darkroom
    let sheet: DarkroomSheet
    let name: String
    let motion: BathMotion
    let still: Bool
    let sideways: Bool

    var body: some View {
        let tray = CGSize(width: sheet.shown.width + 72, height: sheet.shown.height + 60)
        TimelineView(.animation) { time in
            let lights = darkroom.stage == .lights ? time.date.timeIntervalSince(darkroom.stageBegan) : -1
            let white = lights < 0 ? 0 : Lamp.white(lights, still: still)
            Canvas { context, size in draw(context, size, now: time.date, lights: lights) }
                // Under the safelight there are no colours: they're seen when the light goes on.
                .saturation(lights < 0 ? 0 : smooth((lights - 0.45) / 1.3))
                .colorMultiply(Lamp.tint(white))
        }
        .frame(width: tray.width, height: tray.height)
        .contentShape(Rectangle())
        .onContinuousHover { phase in
            guard case .active(let point) = phase, darkroom.stage < .lights else { motion.last = nil; return }
            let seconds = motion.moved(to: point)
            guard seconds > 0 else { return }
            let at = CGPoint(x: (point.x - 36) / sheet.scale, y: (point.y - 30) / sheet.scale), reach = sheet.layout.pitch * 1.15
            for index in 0..<darkroom.frames.count {
                let picture = sheet.layout.picture(index)
                if hypot(picture.midX - at.x, picture.midY - at.y) < reach { darkroom.agitate(index, seconds: seconds * 2.2) }
            }
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .accessibilityElement()
        .accessibilityLabel("Developing “\(name)”")
        .accessibilityValue("\(darkroom.shown) of \(darkroom.frames.count)")
    }

    private func smooth(_ t: Double) -> Double { let t = min(max(t, 0), 1); return t * t * (3 - 2 * t) }

    private func draw(_ context: GraphicsContext, _ size: CGSize, now: Date, lights: Double) {
        let elapsed = now.timeIntervalSince(darkroom.began), layout = sheet.layout
        // The paper is taken out of the tray when the light goes on.
        let out = lights < 0 ? 0 : smooth((lights - 0.6) / 0.9)
        drawTray(context, size, opacity: 1 - out)

        var paper = context
        paper.translateBy(x: size.width / 2, y: size.height / 2)
        if !still, lights < 0 {
            // The tray rocks, slowly.
            paper.translateBy(x: sin(elapsed * 1.25) * 2.6, y: cos(elapsed * 0.9) * 1.8)
            paper.rotate(by: .degrees(sin(elapsed * 0.7) * 0.22))
        }
        paper.scaleBy(x: sheet.scale * (1 + 0.012 * out), y: sheet.scale * (1 + 0.012 * out))
        paper.translateBy(x: -sheet.size.width / 2, y: -sheet.size.height / 2)
        let whole = CGRect(origin: .zero, size: sheet.size)
        var under = paper
        under.addFilter(.shadow(color: .black.opacity(0.75), radius: 10 + 10 * out, y: 4 + 8 * out))
        under.fill(Path(whole), with: .color(Color(white: DarkroomSheet.white)))

        if let strips = sheet.strips {
            let image = paper.resolve(Image(decorative: strips, scale: 1))
            for row in 0..<layout.rows {
                let t = smooth((elapsed - 0.35 - Double(row) * 0.14) / 1.5)
                guard t > 0 else { continue }
                var strip = paper
                strip.clip(to: Path(layout.strip(row)))
                strip.opacity = t
                strip.draw(image, in: whole)
            }
        }
        for (index, frame) in darkroom.frames.enumerated() where index < layout.count {
            guard let image = frame.image else { continue }
            let p = lights < 0 ? Darkroom.progress(frame, at: now) : max(Darkroom.progress(frame, at: now), smooth((lights - 0.3) / 0.8))
            guard p > 0 else { continue }
            let window = layout.picture(index)
            let (rect, turned) = ContactSheetLayout.fit(aspect: CGFloat(image.width) / CGFloat(max(image.height, 1)), in: window, sideways: sideways)
            var picture = paper
            if p < 1 {
                // As on the paper: the shadows first, a grey, then the whole range.
                picture.opacity = smooth(p / 0.45)
                picture.addFilter(.contrast(0.35 + 0.65 * smooth(p)))
                picture.addFilter(.brightness(0.62 * pow(1 - p, 1.25)))
            }
            // What the picture leaves of its window is film, unexposed.
            if rect.width < window.width - 1.5 || rect.height < window.height - 1.5 {
                var base = paper
                base.opacity = smooth(p / 0.6)
                base.fill(Path(window), with: .color(Color(white: 0.09)))
            }
            if turned {
                picture.translateBy(x: rect.midX, y: rect.midY)
                picture.rotate(by: .degrees(-90))
                picture.draw(Image(decorative: image, scale: 1), in: CGRect(x: -rect.height / 2, y: -rect.width / 2, width: rect.height, height: rect.width))
            } else {
                picture.draw(Image(decorative: image, scale: 1), in: rect)
            }
        }
        // The safelight hangs over the middle.
        if lights < 0 || out < 1 {
            context.fill(Path(CGRect(origin: .zero, size: size).insetBy(dx: 13, dy: 13)), with: .radialGradient(
                Gradient(colors: [.black.opacity(0), .black.opacity(0.42 * (1 - out))]), center: CGPoint(x: size.width / 2, y: size.height * 0.3),
                startRadius: size.height * 0.25, endRadius: size.width * 0.72))
        }
        drawNote(paper, lights: lights)
        if lights < 0 || out < 1 { drawLiquid(context, size, now: now, elapsed: elapsed, opacity: 1 - out) }
    }

    private func drawTray(_ context: GraphicsContext, _ size: CGSize, opacity: Double) {
        guard opacity > 0 else { return }
        var tray = context
        tray.opacity = opacity
        let outer = CGRect(origin: .zero, size: size).insetBy(dx: 3, dy: 3)
        var under = tray
        under.addFilter(.shadow(color: .black.opacity(0.8), radius: 12, y: 6))
        let rim = Path(roundedRect: outer, cornerRadius: 20, style: .continuous)
        under.fill(rim, with: .linearGradient(Gradient(colors: [Color(white: 0.42), Color(white: 0.2)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        let inner = Path(roundedRect: outer.insetBy(dx: 9, dy: 9), cornerRadius: 13, style: .continuous)
        tray.fill(inner, with: .linearGradient(Gradient(colors: [Color(white: 0.1), Color(white: 0.23)]), startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        tray.stroke(inner, with: .color(.black.opacity(0.7)), lineWidth: 1.5)
        tray.stroke(rim, with: .color(.white.opacity(0.35)), lineWidth: 1)
    }

    /// The light on the liquid: slow bands across it, and the rings of the pointer.
    private func drawLiquid(_ context: GraphicsContext, _ size: CGSize, now: Date, elapsed: Double, opacity: Double) {
        guard !still, opacity > 0 else { return }
        var liquid = context
        liquid.opacity = opacity
        liquid.blendMode = .plusLighter
        liquid.clip(to: Path(roundedRect: CGRect(origin: .zero, size: size).insetBy(dx: 13, dy: 13), cornerRadius: 11, style: .continuous))
        for band in 0..<3 {
            let phase = Double(band) * 2.1, across = size.width * (0.5 + 0.62 * sin(elapsed * 0.23 + phase))
            var path = Path()
            path.move(to: CGPoint(x: across, y: -20))
            for step in 0...12 {
                let y = size.height * Double(step) / 12
                path.addLine(to: CGPoint(x: across + 90 * Double(step) / 12 + 13 * sin(Double(step) * 0.9 + elapsed * 1.1 + phase), y: y))
            }
            var soft = liquid
            soft.addFilter(.blur(radius: 13))
            soft.stroke(path, with: .color(.white.opacity(0.13)), style: StrokeStyle(lineWidth: 26 + 12 * Double(band), lineCap: .round))
        }
        for ring in motion.rings {
            let t = now.timeIntervalSince(ring.since) / 1.7
            guard t < 1 else { continue }
            for wave in 0..<2 {
                let r = 6 + (110 - 26 * Double(wave)) * t
                let rect = CGRect(x: ring.at.x - r, y: ring.at.y - r * 0.86, width: 2 * r, height: 1.72 * r)
                liquid.stroke(Path(ellipseIn: rect), with: .color(.white.opacity(0.2 * (1 - t) * (1 - t))), lineWidth: 1.6 + 2.4 * t)
            }
        }
    }

    /// Written under the strips in red pencil once the light is on: the Roll, the day, and its frames, ringed.
    private func drawNote(_ paper: GraphicsContext, lights: Double) {
        guard lights > 1 else { return }
        let layout = sheet.layout, y = layout.height - 2
        let red = Color(cgColor: SheetPalette.pencilRed)
        let day = Date().formatted(.dateTime.day().month(.abbreviated).year().locale(Locale(identifier: "en_GB")))
        let words = paper.resolve(Text("\(name)  ·  \(day)").font(.custom("Noteworthy-Bold", size: 17)).foregroundColor(red))
        let width = min(words.measure(in: CGSize(width: 10_000, height: 100)).width, sheet.size.width - 2 * DarkroomSheet.margin - 70)
        let written = smooth((lights - 1) / 0.9)
        var hand = paper
        hand.clip(to: Path(CGRect(x: layout.originX - 4, y: y - 30, width: (width + 10) * written, height: 60)))
        hand.draw(words, at: CGPoint(x: layout.originX, y: y), anchor: .leading)
        guard lights > 1.8 else { return }
        let count = paper.resolve(Text("\(darkroom.frames.count)").font(.custom("Noteworthy-Bold", size: 18)).foregroundColor(red))
        let size = count.measure(in: CGSize(width: 200, height: 100)), right = layout.originX + layout.stripLength - 16
        paper.draw(count, at: CGPoint(x: right, y: y), anchor: .trailing)
        let ring = CGRect(x: right - size.width - 11, y: y - 13, width: size.width + 22, height: 27)
        for stroke in GreasePencil.ring(in: ring, seed: name, weight: 2.2) {
            paper.fill(Path(stroke.path(progress: smooth((lights - 1.9) / 0.5))), with: .color(red.opacity(stroke.opacity)))
        }
    }
}

// MARK: Instruments

/// The counter's instruments, under the cartridge and the bath alike: the film loaded, the frames, the bath's
/// temperature and time on their dials, the baths' lamps, and what to do next.
private struct Instruments: View {
    let model: EditorModel
    let holder: Holder
    let roll: BoxRoll?
    let film: Stock?
    let process: FilmProcess
    let developing: Bool
    let wide: Bool
    let develop: () -> Void
    static let height: CGFloat = 124

    private var darkroom: Darkroom { model.lab.darkroom }

    var body: some View {
        let count = roll?.frames.count ?? 0
        HStack(spacing: 18) {
            filmMenu.frame(maxWidth: .infinity, alignment: .leading)
            TimelineView(.animation(paused: !developing)) { time in
                let elapsed = developing ? time.date.timeIntervalSince(darkroom.began) : 0
                let done = developing ? darkroom.frames.reduce(0) { $0 + Darkroom.progress($1, at: time.date) } : 0
                let full = Double(max(darkroom.frames.count, 1))
                HStack(spacing: 10) {
                    NeedleDial(value: developing ? done / full : 0, figures: Self.figures(count), unit: "FRAMES", lit: developing && darkroom.stage == .developer)
                    if wide {
                        NeedleDial(value: (process.celsius - 15 + (developing ? sin(elapsed * 2.3) * 0.18 : 0)) / 30, figures: ["15", "25", "35", "45"], unit: "°C")
                    }
                    NeedleDial(value: developing ? min(0.12 * min(elapsed / Darkroom.lead, 1) + 0.88 * done / full, 1) * process.minutes / Self.dial(process.minutes) : 0,
                               figures: (0...Int(Self.dial(process.minutes))).map(String.init), unit: "MIN")
                }
            }
            .fixedSize()
            HStack(spacing: 16) {
                if developing && wide { baths }
                action
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 24)
        .frame(height: Self.height)
        .background {
            LinearGradient(colors: [Color(white: 0.07), Color(white: 0.028)], startPoint: .top, endPoint: .bottom)
                .overlay(alignment: .top) { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1) }
        }
    }

    /// The frames' dial: up to the Roll's own count.
    static func figures(_ count: Int) -> [String] {
        guard count >= 4 else { return (0...max(count, 1)).map(String.init) }
        return (0...4).map { "\(Int((Double(count) * Double($0) / 4).rounded()))" }
    }
    static func dial(_ minutes: Double) -> Double { max(minutes.rounded(.up), 4) }

    private var filmMenu: some View {
        let recipe = roll?.look.flatMap { $0.hasPrefix("recipe:") ? String($0.dropFirst(7)) : nil }
        return Menu {
            ForEach(StockGroup.films(model.listedFilms(keeping: [film?.id].compactMap { $0 }), papers: model.papers)) { group in
                Section(group.title) {
                    ForEach(group.stocks) { stock in
                        Toggle(stock.name, isOn: Binding(get: { recipe == nil && stock.id == film?.id }, set: { _ in model.lab.setRollLook("film:\(stock.id)", of: holder) }))
                    }
                }
            }
        } label: {
            VStack(alignment: .leading, spacing: 5) {
                CapsLabel(process.name)
                HStack(spacing: 6) {
                    Text(recipe ?? film?.name ?? "No Film").font(Theme.title(15)).foregroundStyle(Theme.paper).lineLimit(2).multilineTextAlignment(.leading)
                    if !developing { Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.dim) }
                }
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .disabled(developing)
        .help(developing ? "" : "The film loaded in the Roll")
    }

    private var baths: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach([(Darkroom.Stage.developer, "Developer"), (.stop, "Stop"), (.fix, "Fix")], id: \.1) { stage, name in
                let on = darkroom.stage == stage
                HStack(spacing: 7) {
                    Circle().fill(on ? Theme.accent : Color(white: 0.2)).frame(width: 6, height: 6).shadow(color: on ? Theme.accent : .clear, radius: 4)
                    CapsLabel(name, color: on ? Theme.paper : darkroom.stage > stage ? Theme.dim : Theme.quiet)
                }
            }
        }
        .animation(Theme.quick, value: darkroom.stage)
    }

    @ViewBuilder private var action: some View {
        if developing {
            Button("Lights On") { darkroom.lightsOn() }.buttonStyle(QPillButtonStyle()).keyboardShortcut(.cancelAction)
                .disabled(darkroom.stage == .lights)
                .help("Show the contact sheet now (Esc)")
        } else if roll?.frames.isEmpty ?? true {
            Button("Import…") { model.lab.importInto(holder) }.buttonStyle(QPrimaryButtonStyle())
                .help("Import photographs into this Roll, without seeing them")
        } else {
            Button("Develop", action: develop).buttonStyle(QPrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                .help("Develop the Roll (↩)")
        }
    }
}
