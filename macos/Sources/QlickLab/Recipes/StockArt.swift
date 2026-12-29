// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// How a film is processed, as its cartridge says it.
enum FilmProcess: String {
    case colour = "C-41", slide = "E-6", cinema = "ECN-2", blackAndWhite = "B&W"

    static func of(_ stock: Stock, family: StockFacts.Family) -> FilmProcess {
        switch family {
        case .blackAndWhite, .blackAndWhitePaper: .blackAndWhite
        case .slide, .infrared: .slide
        case .cinema: .cinema
        default: stock.positive ? .slide : .colour
        }
    }
}

/// The colours a stock is drawn in. A film's are its kind's, then its maker's, with a second one of its own where a maker
/// has several of a kind, so that each is known on the shelf; what it's printed on stays white, black and red.
struct StockColours: Equatable {
    var ground: Color
    var ink: Color
    var stripe: Color

    private static let dark = Color(white: 0.06)

    init(_ stock: Stock, family: StockFacts.Family) {
        let yellow = Color(red: 0.88, green: 0.65, blue: 0.14)
        switch family {
        case .blackAndWhite: (ground, ink) = (Color(white: 0.84), Self.dark)
                case .slide: (ground, ink) = (Color(red: 0.13, green: 0.29, blue: 0.58), .white)
        case .infrared: (ground, ink) = (Color(red: 0.58, green: 0.13, blue: 0.32), .white)
        case .cinema: (ground, ink) = (Color(red: 0.76, green: 0.35, blue: 0.17), .white)
        case .colourPaper, .cinemaPrint, .blackAndWhitePaper: (ground, ink) = (Color(white: 0.9), Self.dark)
        case .colourNegative:
            (ground, ink) = switch StockFacts.maker(stock) {
            case "Fujifilm": (Color(red: 0.14, green: 0.44, blue: 0.29), .white)
            case "Harman": (Color(red: 0.74, green: 0.28, blue: 0.18), .white)
            case "Lomography": (Color(red: 0.43, green: 0.26, blue: 0.5), .white)
            case "CineStill": (Color(red: 0.14, green: 0.43, blue: 0.47), .white)
            default: (yellow, Self.dark)
            }
        }
        let own: [(String, Color)] = [
            ("portra", Color(red: 0.55, green: 0.22, blue: 0.55)), ("ultramax", Color(red: 0.1, green: 0.35, blue: 0.75)), ("gold", Color(red: 0.78, green: 0.42, blue: 0.05)),
            ("kodacolor", Color(red: 0.12, green: 0.5, blue: 0.3)), ("aerocolor", Color(red: 0.1, green: 0.52, blue: 0.58)), ("kodachrome", Color(red: 0.96, green: 0.70, blue: 0.10)),
            ("velvia", Color(red: 0.16, green: 0.62, blue: 0.36)), ("provia", Color(red: 0.4, green: 0.72, blue: 0.95)), ("astia", Color(red: 0.9, green: 0.55, blue: 0.65)),
            ("agfachrome", Color(red: 0.93, green: 0.5, blue: 0.12)),
        ]
        stripe = stock.paper ? Theme.accent : own.first { stock.id.contains($0.0) }?.1 ?? Theme.accent
    }
}

/// A film as the 35 mm cartridge it comes in: its colours, its speed, its contacts, how it's processed. With room for it,
/// the film's leader is out; with a name, it's written on tape.
struct CartridgeArt: View {
    let stock: Stock
    let family: StockFacts.Family
    let height: CGFloat
    var tape: String? = nil
    /// Room for the film on the right; nil draws the cartridge alone.
    var leader: CGFloat? = nil

    static func width(_ height: CGFloat) -> CGFloat { height * 0.56 }
    /// The film, 35 mm wide, beside a cartridge 47 mm high.
    static func filmWidth(_ height: CGFloat) -> CGFloat { height * 0.72 }

    var body: some View {
        let w = Self.width(height)
        Canvas { context, _ in
            if let leader { drawFilm(context, from: w * 0.96, to: w + leader) }
            drawCartridge(context, w)
        }
        .frame(width: w + (leader ?? 0), height: height)
        .accessibilityHidden(true)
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
        let colours = StockColours(stock, family: family)
        context.fill(Path(body), with: .color(colours.ground))
        let contacts = CGRect(x: body.minX, y: body.minY, width: body.width * 0.2, height: body.height)
        context.fill(Path(contacts), with: .color(Color(white: 0.76)))
        var random = RejectCross.Random(seed: RejectCross.hash("dx|" + stock.id))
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
        let stripe = h * (h > 100 ? 0.035 : 0.055)
        context.fill(Path(CGRect(x: label.minX, y: band.minY - stripe, width: label.width, height: stripe)), with: .color(colours.stripe))
        let inset = label.width * 0.09
        let area = label.width - 1.6 * inset
        let speed = StockFacts.speed(stock).map(String.init), name = StockFacts.short(stock)
        context.draw(speed ?? name, h * (speed == nil ? 0.15 : 0.2), colours.ink,
                     in: CGRect(x: label.minX + inset, y: label.minY + h * 0.012, width: area, height: h * (speed == nil ? 0.38 : 0.21)))
        // Too small to read on a cartridge among others: its name is beside it.
        if h > 100 {
            if speed != nil { context.draw(stock.name, h * 0.066, colours.ink, in: CGRect(x: label.minX + inset, y: label.minY + h * 0.222, width: area, height: h * 0.16)) }
            context.draw("135", h * 0.085, Theme.paper, in: CGRect(x: band.minX + inset, y: band.minY + h * 0.022, width: area, height: h * 0.1))
            context.draw(FilmProcess.of(stock, family: family).rawValue, h * 0.05, Color(white: 0.6), in: CGRect(x: band.minX + inset, y: band.minY + h * 0.125, width: area, height: h * 0.07))
        } else {
            context.draw(FilmProcess.of(stock, family: family).rawValue, h * 0.1, Theme.paper, in: CGRect(x: band.minX + inset, y: band.minY + h * 0.06, width: area, height: h * 0.13))
        }

        // A name, by hand on tape.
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

/// The lab's scanner, for a photograph it has already scanned: the tall rounded head of a minilab's scanner, its green
/// front in a cream shell, over the dark carrier a strip of negative runs through.
struct ScannerArt: View {
    let height: CGFloat

    static func width(_ height: CGFloat) -> CGFloat { height * 0.98 }

    var body: some View {
        Canvas { context, size in
            let h = size.height, w = size.width
            func r(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect { CGRect(x: x * w, y: y * h, width: width * w, height: height * h) }
            func across(_ rect: CGRect, _ colors: [Color]) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0))
            }
            func down(_ rect: CGRect, _ colors: [Color]) -> GraphicsContext.Shading {
                .linearGradient(Gradient(colors: colors), startPoint: CGPoint(x: 0, y: rect.minY), endPoint: CGPoint(x: 0, y: rect.maxY))
            }
            var shadow = context
            shadow.addFilter(.blur(radius: h * 0.03))
            shadow.fill(Path(ellipseIn: r(0.03, 0.94, 0.94, 0.06)), with: .color(.black.opacity(0.8)))

            // The head, narrower at its top: the shell, then the front.
            func head(_ inset: CGFloat, _ top: CGFloat, _ bottom: CGFloat) -> Path {
                Path { p in
                    let left = (0.2 + inset) * w, right = (0.8 - inset) * w, lean = 0.035 * w, y0 = top * h, y1 = bottom * h, round = (0.12 - inset * 0.5) * w
                    p.move(to: CGPoint(x: left, y: y1))
                    p.addLine(to: CGPoint(x: left + lean, y: y0 + round))
                    p.addQuadCurve(to: CGPoint(x: left + lean + round, y: y0), control: CGPoint(x: left + lean, y: y0))
                    p.addLine(to: CGPoint(x: right - lean - round, y: y0))
                    p.addQuadCurve(to: CGPoint(x: right - lean, y: y0 + round), control: CGPoint(x: right - lean, y: y0))
                    p.addLine(to: CGPoint(x: right, y: y1))
                    p.closeSubpath()
                }
            }
            let shell = r(0.2, 0, 0.6, 0.72)
            context.fill(head(0, 0.01, 0.72), with: across(shell, [Color(white: 0.5), Color(red: 0.9, green: 0.89, blue: 0.85), Color(red: 0.8, green: 0.79, blue: 0.75), Color(white: 0.42)]))
            let front = r(0.29, 0.05, 0.42, 0.6)
            context.fill(head(0.09, 0.055, 0.63), with: down(front, [Color(red: 0.42, green: 0.66, blue: 0.61), Color(red: 0.27, green: 0.5, blue: 0.46)]))
            // The maker's oval, left blank.
            let badge = Path(ellipseIn: r(0.39, 0.27, 0.22, 0.13))
            context.fill(badge, with: .color(Color(red: 0.88, green: 0.88, blue: 0.84)))
            context.stroke(badge, with: .color(.black.opacity(0.25)), lineWidth: 0.5)
            context.fill(Path(r(0.36, 0.115, 0.28, 0.022)), with: .color(.black.opacity(0.22)))
            // The lamp's mouth.
            let mouth = r(0.27, 0.68, 0.46, 0.07)
            context.fill(Path(roundedRect: mouth, cornerRadius: h * 0.012), with: .color(Color(white: 0.1)))

            // The negative, in the carrier and out of it on both sides, orange as its base is.
            let film = r(0, 0.775, 1, 0.075)
            context.fill(Path(film), with: across(film, [Color(red: 0.5, green: 0.27, blue: 0.13), Color(red: 0.72, green: 0.42, blue: 0.21), Color(red: 0.5, green: 0.27, blue: 0.13)]))
            for index in 0..<12 {
                context.fill(Path(r(0.025 + CGFloat(index) * 0.084, 0.788, 0.03, 0.016)), with: .color(.black.opacity(0.6)))
            }
            let carrier = r(0.1, 0.745, 0.8, 0.2)
            context.fill(Path(roundedRect: carrier, cornerRadius: h * 0.025), with: down(carrier, [Color(white: 0.33), Color(white: 0.17), Color(white: 0.1)]))
            context.fill(Path(CGRect(x: carrier.minX + 1.5, y: carrier.minY + 0.5, width: carrier.width - 3, height: 0.8)), with: .color(.white.opacity(0.25)))
            // Its gate, lit from under.
            let gate = r(0.39, 0.79, 0.22, 0.06)
            context.fill(Path(roundedRect: gate, cornerRadius: h * 0.008), with: .color(Color(red: 0.95, green: 0.72, blue: 0.45)))
            context.fill(Path(ellipseIn: r(0.79, 0.875, 0.035, 0.035)), with: .color(Theme.accent))
        }
        .frame(width: Self.width(height), height: height)
        .accessibilityHidden(true)
    }
}

/// What the film is printed on, as it comes: a paper's box of sheets, or a print film's can.
struct PrintStockArt: View {
    let stock: Stock
    let family: StockFacts.Family
    let height: CGFloat

    static func width(_ height: CGFloat) -> CGFloat { height * 0.84 }

    var body: some View {
        Canvas { context, size in
            var under = context
            under.addFilter(.blur(radius: height * 0.03))
            under.fill(Path(ellipseIn: CGRect(x: size.width * 0.02, y: size.height * 0.95, width: size.width * 0.96, height: size.height * 0.05)), with: .color(.black.opacity(0.8)))
            if family == .cinemaPrint { drawCan(context, size) } else { drawBox(context, size) }
        }
        .frame(width: Self.width(height), height: height)
        .accessibilityHidden(true)
    }

    private func drawBox(_ context: GraphicsContext, _ size: CGSize) {
        let colours = StockColours(stock, family: family), h = size.height
        // The box, its lid a little over the bottom's edge.
        let bottom = CGRect(x: size.width * 0.03, y: h * 0.06, width: size.width * 0.94, height: h * 0.92)
        context.fill(Path(roundedRect: bottom, cornerRadius: h * 0.012), with: .color(Color(white: 0.05)))
        let lid = CGRect(x: 0, y: 0, width: size.width, height: h * 0.945)
        let shape = Path(roundedRect: lid, cornerRadius: h * 0.014)
        context.fill(shape, with: .color(Color(white: 0.09)))
        var inside = context
        inside.clip(to: shape)
        let label = CGRect(x: 0, y: h * 0.1, width: size.width, height: h * 0.62), inset = size.width * 0.09
        inside.fill(Path(label), with: .color(colours.ground))
        inside.fill(Path(CGRect(x: 0, y: label.maxY, width: size.width, height: h * 0.025)), with: .color(colours.stripe))
        inside.draw(StockFacts.short(stock), h * 0.15, colours.ink, in: CGRect(x: inset, y: label.minY + h * 0.05, width: size.width - 2 * inset, height: label.height * 0.8))
        inside.fill(Path(lid), with: .linearGradient(Gradient(colors: [.white.opacity(0.16), .clear, .black.opacity(0.3)]), startPoint: .zero, endPoint: CGPoint(x: size.width, y: h)))
        inside.stroke(shape, with: .color(.white.opacity(0.14)), lineWidth: 1)
    }

    private func drawCan(_ context: GraphicsContext, _ size: CGSize) {
        let colours = StockColours(stock, family: family), r = min(size.width, size.height) / 2 - 0.5
        let c = CGPoint(x: size.width / 2, y: size.height - r - size.height * 0.02)
        func ring(_ k: CGFloat) -> CGRect { CGRect(x: c.x - r * k, y: c.y - r * k, width: 2 * r * k, height: 2 * r * k) }
        let steel = Gradient(colors: [Color(white: 0.52), Color(white: 0.2), Color(white: 0.44), Color(white: 0.16), Color(white: 0.52), Color(white: 0.2), Color(white: 0.44), Color(white: 0.16), Color(white: 0.52)])
        context.fill(Path(ellipseIn: ring(1)), with: .conicGradient(steel, center: c, angle: .degrees(-35)))
        context.stroke(Path(ellipseIn: ring(0.92)), with: .color(.black.opacity(0.45)), lineWidth: max(r * 0.03, 0.75))
        context.stroke(Path(ellipseIn: ring(0.89)), with: .color(.white.opacity(0.2)), lineWidth: max(r * 0.015, 0.5))
        let label = CGRect(x: c.x - r * 0.72, y: c.y - r * 0.36, width: r * 1.44, height: r * 0.72)
        context.fill(Path(label), with: .color(colours.ground))
        context.fill(Path(CGRect(x: label.minX, y: label.maxY - r * 0.12, width: label.width, height: r * 0.12)), with: .color(Color(white: 0.05)))
        context.draw(StockFacts.short(stock), r * 0.34, colours.ink, in: CGRect(x: label.minX + r * 0.1, y: label.minY + r * 0.06, width: label.width - r * 0.2, height: r * 0.5))
    }
}

/// A stock as it comes from its maker: a film's cartridge, a paper's box, a print film's can. The scanner has none.
struct StockArt: View {
    let stock: Stock
    let family: StockFacts.Family
    let height: CGFloat
    var leader: CGFloat? = nil
    var tape: String? = nil
    /// Its height on a card.
    static let onCard: CGFloat = 74

    var body: some View {
        if !stock.paper { CartridgeArt(stock: stock, family: family, height: height, tape: tape, leader: leader) }
        else if !stock.scanner { PrintStockArt(stock: stock, family: family, height: height * 0.8) }
    }
}

/// Under a card's picture: the stock standing in front of its lower corner, and the lines beside it.
struct StockTitle<Art: View, Lines: View>: View {
    @ViewBuilder let art: Art
    @ViewBuilder let lines: Lines

    var body: some View {
        HStack(alignment: .bottom, spacing: 9) {
            art.padding(.leading, 6)
            VStack(alignment: .leading, spacing: 4) { lines }.frame(height: 34)
            Spacer(minLength: 0)
        }
        .frame(height: 34, alignment: .bottom)
    }
}

private extension GraphicsContext {
    /// The edge lettering, made smaller until it's whole in `rect`, no word cut.
    func draw(_ string: String, _ size: CGFloat, _ color: Color, in rect: CGRect) {
        var size = size
        let longest = string.components(separatedBy: " ").max { $0.count < $1.count } ?? string
        func set(_ string: String) -> ResolvedText { resolve(Text(string).font(Font(SheetFonts.edge(size))).foregroundColor(color)) }
        let free = CGSize(width: 10_000, height: 10_000)
        while size > 4, set(longest).measure(in: free).width > rect.width || set(string).measure(in: CGSize(width: rect.width, height: 10_000)).height > rect.height { size *= 0.92 }
        draw(set(string), in: rect)
    }
}
