// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// How a film is processed, as its developer goes: what the darkroom's instruments read.
struct FilmProcess: Equatable {
    let name: String
    /// The developer's temperature, in °C, and its time, in minutes.
    let celsius: Double
    let minutes: Double

    static let colour = FilmProcess(name: "C-41", celsius: 38, minutes: 3.25)
    static let slide = FilmProcess(name: "E-6", celsius: 38, minutes: 6)
    static let cinema = FilmProcess(name: "ECN-2", celsius: 41, minutes: 3)
    static let blackAndWhite = FilmProcess(name: "B&W", celsius: 20, minutes: 7)

    static func of(_ stock: Stock?, papers: [Stock]) -> FilmProcess {
        guard let stock else { return .colour }
        if stock.bw { return .blackAndWhite }
        if stock.positive { return .slide }
        return papers.contains { $0.id == stock.target && $0.isMotionPicturePrint } ? .cinema : .colour
    }

    /// The speed in a film's name, where it says one.
    static func speed(in name: String) -> Int? {
        let speeds: Set = [25, 32, 40, 50, 64, 80, 100, 125, 160, 200, 250, 320, 400, 500, 640, 800, 1600, 3200]
        return name.split { !$0.isNumber }.compactMap { Int($0) }.first(where: speeds.contains)
    }
}

/// A 35 mm cartridge as it is on the counter: its label in its film's colour, its speed, its contacts, the Roll's name
/// on a strip of tape, and the film out of its lip, `pulled` further by the hand.
struct CartridgeArt: View {
    let film: String
    let stock: Stock?
    let process: FilmProcess
    let height: CGFloat
    var count: Int? = nil
    /// The Roll's name, written on tape; none on a cartridge that has no Roll yet.
    var tape: String? = nil
    var pulled: CGFloat = 0
    /// Room for the film on the right; nil draws the cartridge alone.
    var leader: CGFloat? = nil

    static func width(_ height: CGFloat) -> CGFloat { height * 0.56 }
    /// The film, 35 mm wide, beside a cartridge 47 mm high.
    static func filmWidth(_ height: CGFloat) -> CGFloat { height * 0.72 }
    /// The film out of the lip before it's pulled.
    static func rest(_ height: CGFloat) -> CGFloat { filmWidth(height) * 1.55 }

    var body: some View {
        let w = Self.width(height)
        Canvas { context, _ in
            if let leader { drawFilm(context, from: w * 0.96, to: w * 0.96 + min(Self.rest(height) + pulled, leader)) }
            drawCartridge(context, w)
        }
        .frame(width: w + (leader ?? 0), height: height)
        .accessibilityElement()
        .accessibilityLabel([film, count.map(photographs)].compactMap { $0 }.joined(separator: ", "))
    }

    private var ground: Color {
        guard let stock else { return Color(red: 0.96, green: 0.70, blue: 0.10) }
        if stock.bw { return Color(white: 0.84) }
        if stock.positive { return Color(red: 0.12, green: 0.33, blue: 0.72) }
        if process == .cinema { return Color(red: 0.86, green: 0.36, blue: 0.13) }
        // Colour negative: by the film's maker, as on a shelf of them.
        return switch film.split(separator: " ").first.map({ $0.lowercased() }) {
        case "fujifilm": Color(red: 0.13, green: 0.55, blue: 0.33)
        case "harman": Color(red: 0.88, green: 0.29, blue: 0.16)
        case "lomochrome", "lomography": Color(red: 0.52, green: 0.27, blue: 0.62)
        case "cinestill": Color(red: 0.12, green: 0.52, blue: 0.58)
        default: Color(red: 0.96, green: 0.70, blue: 0.10)
        }
    }
    private var ink: Color {
        guard let stock, !stock.bw else { return Color(white: 0.06) }
        let maker = film.split(separator: " ").first.map { $0.lowercased() } ?? ""
        return stock.positive || process == .cinema || ["fujifilm", "harman", "lomochrome", "lomography", "cinestill"].contains(maker) ? .white : Color(white: 0.06)
    }

    private func drawFilm(_ context: GraphicsContext, from lip: CGFloat, to end: CGFloat) {
        let f = Self.filmWidth(height), top = (height - f) / 2 + height * 0.015, mm = f / 35
        let tongue = f * 0.62, shoulder = end - tongue, half = top + f * 0.56, r = f * 0.07
        var path = Path()
        path.move(to: CGPoint(x: lip, y: top))
        path.addLine(to: CGPoint(x: end - r, y: top))
        path.addQuadCurve(to: CGPoint(x: end, y: top + r), control: CGPoint(x: end, y: top))
        path.addLine(to: CGPoint(x: end, y: half - r))
        path.addQuadCurve(to: CGPoint(x: end - r, y: half), control: CGPoint(x: end, y: half))
        path.addLine(to: CGPoint(x: shoulder + f * 0.2, y: half))
        path.addCurve(to: CGPoint(x: shoulder - f * 0.1, y: top + f), control1: CGPoint(x: shoulder + f * 0.02, y: half),
                      control2: CGPoint(x: shoulder + f * 0.06, y: top + f))
        path.addLine(to: CGPoint(x: lip, y: top + f))
        path.closeSubpath()
        // The perforations and the frames are the film's: they come out with it.
        var holes = Path()
        let step = 4.75 * mm, hole = CGSize(width: 1.98 * mm, height: 2.8 * mm)
        var x = end - 3 * mm
        while x > lip - step {
            holes.addRoundedRect(in: CGRect(x: x - hole.width, y: top + 2 * mm, width: hole.width, height: hole.height), cornerSize: CGSize(width: 0.5 * mm, height: 0.5 * mm))
            if x < shoulder - f * 0.1 {
                holes.addRoundedRect(in: CGRect(x: x - hole.width, y: top + f - 2 * mm - hole.height, width: hole.width, height: hole.height), cornerSize: CGSize(width: 0.5 * mm, height: 0.5 * mm))
            }
            x -= step
        }
        var film = context
        var shape = path
        shape.addPath(holes)
        film.addFilter(.shadow(color: .black.opacity(0.7), radius: 10, y: 7))
        film.fill(shape, with: .linearGradient(Gradient(colors: [Color(red: 0.33, green: 0.27, blue: 0.27), Color(red: 0.21, green: 0.165, blue: 0.165), Color(red: 0.25, green: 0.2, blue: 0.2)]),
                                               startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: top + f)), style: FillStyle(eoFill: true))
        var inside = context
        inside.clip(to: shape, style: FillStyle(eoFill: true))
        // The frames not developed yet: hardly there.
        var frame = shoulder - f * 0.16 - 36 * mm
        while frame + 36 * mm > lip {
            let window = CGRect(x: frame, y: top + 5.5 * mm, width: 36 * mm, height: 24 * mm)
            inside.fill(Path(window), with: .color(.black.opacity(0.13)))
            inside.stroke(Path(window), with: .color(.white.opacity(0.05)), lineWidth: 1)
            frame -= 38 * mm
        }
        // The light along it, and the shade where it leaves the lip.
        inside.fill(Path(CGRect(x: lip, y: top + f * 0.1, width: end - lip, height: f * 0.13)),
                    with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(0.13), .white.opacity(0)]),
                                          startPoint: CGPoint(x: 0, y: top + f * 0.1), endPoint: CGPoint(x: 0, y: top + f * 0.23)))
        inside.fill(Path(CGRect(x: lip, y: top, width: f * 0.22, height: f)),
                    with: .linearGradient(Gradient(colors: [.black.opacity(0.7), .clear]), startPoint: CGPoint(x: lip, y: 0), endPoint: CGPoint(x: lip + f * 0.22, y: 0)))
    }

    private func drawCartridge(_ context: GraphicsContext, _ w: CGFloat) {
        let h = height
        let cap = h * 0.075
        let body = CGRect(x: w * 0.045, y: h * 0.11, width: w * 0.88, height: h * 0.8)
        let metal = Gradient(colors: [Color(white: 0.07), Color(white: 0.26), Color(white: 0.5), Color(white: 0.2), Color(white: 0.05)])
        func across(_ rect: CGRect, _ gradient: Gradient) -> GraphicsContext.Shading {
            .linearGradient(gradient, startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0))
        }
        var shadow = context
        shadow.addFilter(.blur(radius: h * 0.03))
        shadow.fill(Path(ellipseIn: CGRect(x: 0, y: h * 0.95, width: w, height: h * 0.05)), with: .color(.black.opacity(0.8)))
        // The spool's end, on top only.
        let knob = CGRect(x: w * 0.33, y: 0, width: w * 0.3, height: h * 0.06)
        context.fill(Path(roundedRect: knob, cornerRadius: h * 0.012), with: across(knob, Gradient(colors: [Color(white: 0.03), Color(white: 0.22), Color(white: 0.04)])))
        // The lip the film comes out of, lined with velvet.
        let lip = CGRect(x: body.maxX - w * 0.02, y: body.minY + h * 0.01, width: w * 0.1, height: body.height - h * 0.02)
        context.fill(Path(roundedRect: lip, cornerRadius: w * 0.025), with: across(lip, Gradient(colors: [Color(white: 0.22), Color(white: 0.09), Color(white: 0.02)])))

        // The label.
        context.fill(Path(body), with: .color(ground))
        let contacts = CGRect(x: body.minX, y: body.minY, width: body.width * 0.2, height: body.height)
        context.fill(Path(contacts), with: .color(Color(white: 0.76)))
        var random = RejectCross.Random(seed: RejectCross.hash("dx|" + film))
        let rows = 6, side = contacts.height / CGFloat(rows)
        for row in 0..<rows {
            for column in 0..<2 where random.next() < 0.5 {
                context.fill(Path(CGRect(x: contacts.minX + CGFloat(column) * contacts.width / 2, y: contacts.minY + CGFloat(row) * side, width: contacts.width / 2, height: side)),
                             with: .color(Color(white: 0.05)))
            }
        }
        let label = CGRect(x: contacts.maxX, y: body.minY, width: body.width - contacts.width, height: body.height)
        let band = CGRect(x: label.minX, y: label.minY + label.height * 0.72, width: label.width, height: label.height * 0.28)
        context.fill(Path(band), with: .color(Color(white: 0.05)))
        context.fill(Path(CGRect(x: label.minX, y: band.minY - h * 0.02, width: label.width, height: h * 0.02)), with: .color(Theme.accent))
        let inset = label.width * 0.09
        func text(_ string: String, _ size: CGFloat, _ color: Color, in rect: CGRect) {
            // Smaller until it's whole.
            var size = size
            var resolved = context.resolve(Text(string).font(Font(SheetFonts.edge(size))).foregroundColor(color))
            while size > 5, { let m = resolved.measure(in: CGSize(width: rect.width, height: 10_000)); return m.height > rect.height || m.width > rect.width }() {
                size *= 0.92
                resolved = context.resolve(Text(string).font(Font(SheetFonts.edge(size))).foregroundColor(color))
            }
            context.draw(resolved, in: rect)
        }
        let speed = FilmProcess.speed(in: film)
        let big = speed.map(String.init) ?? "135"
        text(big, h * 0.2, ink, in: CGRect(x: label.minX + inset, y: label.minY + h * 0.012, width: label.width - 1.4 * inset, height: h * 0.21))
        // Too small to read on a film among others: its name is under it.
        if h > 120 { text(film, h * 0.066, ink, in: CGRect(x: label.minX + inset, y: label.minY + h * 0.222, width: label.width - 1.6 * inset, height: h * 0.16)) }
        text(count.map { "\($0) EXP" } ?? "135", h * 0.085, Theme.paper, in: CGRect(x: band.minX + inset, y: band.minY + h * 0.022, width: band.width - 1.6 * inset, height: h * 0.1))
        text(process.name, h * 0.05, Color(white: 0.6), in: CGRect(x: band.minX + inset, y: band.minY + h * 0.125, width: band.width - 1.6 * inset, height: h * 0.07))

        // The Roll's name, by hand on tape.
        if let tape, !tape.isEmpty {
            var strip = context
            let rect = CGRect(x: -w * 0.5, y: -h * 0.052, width: w * 0.98, height: h * 0.104)
            strip.translateBy(x: body.midX, y: body.minY + body.height * 0.585)
            strip.rotate(by: .degrees(-2.2))
            var under = strip
            under.addFilter(.shadow(color: .black.opacity(0.45), radius: 2, y: 1.5))
            under.fill(Path(rect), with: .color(ShelfInk.paper))
            var size = h * 0.068
            func written() -> GraphicsContext.ResolvedText {
                strip.resolve(Text(tape).font(.custom("Noteworthy-Bold", size: size)).foregroundColor(ShelfInk.handwriting))
            }
            var name = written()
            while size > 7, name.measure(in: CGSize(width: 10_000, height: 10_000)).width > rect.width * 0.88 { size *= 0.93; name = written() }
            strip.draw(name, at: CGPoint(x: rect.midX, y: rect.midY - h * 0.004), anchor: .center)
        }

        // Round: the light on it, a third of the way across.
        context.fill(Path(body), with: across(body, Gradient(stops: [
            .init(color: .black.opacity(0.62), location: 0), .init(color: .black.opacity(0.12), location: 0.16), .init(color: .white.opacity(0.24), location: 0.32),
            .init(color: .white.opacity(0.03), location: 0.46), .init(color: .black.opacity(0.1), location: 0.7), .init(color: .black.opacity(0.62), location: 1)])))
        // The two caps.
        for y in [h * 0.05, h * 0.89] {
            let rect = CGRect(x: 0, y: y, width: w * 0.97, height: cap)
            context.fill(Path(roundedRect: rect, cornerRadius: h * 0.014), with: across(rect, metal))
            context.fill(Path(CGRect(x: rect.minX + 2, y: rect.minY + 1, width: rect.width - 4, height: 1)), with: .color(.white.opacity(0.22)))
        }
    }
}

/// An instrument of the darkroom: a black face, white graduations, the lab's red needle.
struct NeedleDial: View {
    /// Where the needle is, 0…1 across the face.
    let value: Double
    /// The figures along the arc, evenly.
    let figures: [String]
    let unit: String
    /// The lamp at its corner.
    var lit = false
    static let size = CGSize(width: 132, height: 84)

    var body: some View {
        Canvas { context, size in draw(context, size) }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.13), lineWidth: 1))
    }

    private func draw(_ context: GraphicsContext, _ size: CGSize) {
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .linearGradient(Gradient(colors: [Color(white: 0.075), Color(white: 0.015)]),
                                                                                    startPoint: .zero, endPoint: CGPoint(x: 0, y: size.height)))
        let centre = CGPoint(x: size.width / 2, y: size.height * 1.16), radius = size.height * 0.98, sweep = 0.92
        func point(_ t: Double, _ r: CGFloat) -> CGPoint {
            let angle = -Double.pi / 2 + (t - 0.5) * sweep
            return CGPoint(x: centre.x + cos(angle) * r, y: centre.y + sin(angle) * r)
        }
        let divisions = max(figures.count - 1, 1) * 5
        for i in 0...divisions {
            let t = Double(i) / Double(divisions), major = i % 5 == 0
            var tick = Path()
            tick.move(to: point(t, radius)); tick.addLine(to: point(t, radius - (major ? 10 : 6)))
            context.stroke(tick, with: .color(.white.opacity(major ? 0.95 : 0.5)), style: StrokeStyle(lineWidth: major ? 1.5 : 1))
        }
        for (i, figure) in figures.enumerated() {
            context.draw(Text(figure).font(Font(SheetFonts.edge(11))).foregroundColor(.white.opacity(0.92)), at: point(Double(i) / Double(max(figures.count - 1, 1)), radius - 19))
        }
        context.draw(Text(unit).font(Font(SheetFonts.edge(9.5))).foregroundColor(.white.opacity(0.55)), at: CGPoint(x: size.width / 2, y: size.height - 12))
        if lit {
            let lamp = CGRect(x: size.width - 14, y: 8, width: 6, height: 6)
            var glow = context
            glow.addFilter(.blur(radius: 4))
            glow.fill(Path(ellipseIn: lamp.insetBy(dx: -3, dy: -3)), with: .color(Theme.accent.opacity(0.8)))
            context.fill(Path(ellipseIn: lamp), with: .color(Theme.accent))
        }
        var needle = Path()
        let t = min(max(value, -0.03), 1.03)
        needle.move(to: point(t, radius * 0.42)); needle.addLine(to: point(t, radius + 1))
        var under = context
        under.addFilter(.shadow(color: .black, radius: 1.5, x: 1, y: 1))
        under.stroke(needle, with: .color(Theme.accent), style: StrokeStyle(lineWidth: 1.8, lineCap: .round))
    }
}
