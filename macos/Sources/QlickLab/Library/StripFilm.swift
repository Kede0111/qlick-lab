// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// The film under the film strip's frames: a 35 mm film from one end of the
/// roll to the other, drawn as the contact sheet draws its own, in the
/// drawing chosen there (Realistic or Normal).
struct StripFilm {
    let design: SheetOptions.FilmDesign
    /// The contact sheet's own measures for frames of this size.
    let layout: ContactSheetLayout

    static func of(_ design: SheetOptions.FilmDesign) -> StripFilm { design == .realistic ? realistic : simple }
    private static let realistic = StripFilm(.realistic, frameWidth: 162)
    private static let simple = StripFilm(.simple, frameWidth: 153)

    private init(_ design: SheetOptions.FilmDesign, frameWidth: CGFloat) {
        self.design = design
        layout = ContactSheetLayout(style: .classic, count: 1, width: 1000, frameWidth: frameWidth, design: design)
    }

    /// From one edge of the film to the other.
    static let height = Theme.Size.strip - Theme.Size.stripScrubber

    var palette: SheetPalette { .of(.dark, design: design) }
    var pictureHeight: CGFloat { layout.frame.height }
    var pictureTop: CGFloat { ((Self.height - layout.stripHeight) / 2 + layout.perforation + layout.numberBand).rounded() }
    /// The film between two frames.
    var gap: CGFloat { layout.between }
    /// Eight perforations: a 36 mm frame and the film to the next.
    var pitch: CGFloat { layout.pitch }
    /// The bare film before the first frame and after the last: one
    /// perforation, so a 36 mm frame has eight of them to itself.
    var lead: CGFloat { gap / 2 + pitch / 8 }

    func frameWidth(ratio: CGFloat) -> CGFloat { (pictureHeight * ratio).rounded() }

    func renderer(label: String = "", ink: EdgeInk = .negative) -> ContactSheetRenderer {
        ContactSheetRenderer(layout: layout, palette: palette, edgeLabel: label, edgeInk: ink)
    }

    /// The perforations of `pitch` of film, whole at both ends, so that one
    /// length after the other makes the roll.
    var perforations: [CGRect] {
        let before = design == .realistic ? layout.lead - layout.millimetre : 0
        let top = pictureTop - layout.numberBand - layout.perforation
        let strip = CGRect(x: -before, y: top, width: pitch + before, height: layout.stripHeight)
        return [true, false].flatMap { layout.perforations(strip: strip, top: $0) }.filter { $0.minX >= 0 }
    }
}

/// `StripFilm.pitch` of bare film. Laid side by side, they make the roll.
struct StripFilmLength: View {
    let design: SheetOptions.FilmDesign

    var body: some View {
        let film = StripFilm.of(design), palette = film.palette
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Color(cgColor: palette.film)))
            let radius = film.renderer().perforationRadius
            for hole in film.perforations {
                context.fill(Path(roundedRect: hole, cornerRadius: radius), with: .color(Color(cgColor: palette.hole)))
            }
            for y in [0, size.height - 1] {
                context.fill(Path(CGRect(x: 0, y: y, width: size.width, height: 1)), with: .color(Color(cgColor: palette.filmEdge)))
            }
        }
        .frame(width: film.pitch, height: StripFilm.height)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// A frame's edge print: its number, the stock's name and the file's, where
/// the contact sheet has them.
struct StripEdgePrint: View {
    let design: SheetOptions.FilmDesign
    let index: Int
    let number: String
    /// Empty with File Names off.
    let name: String
    let stock: String
    let ink: EdgeInk
    let width: CGFloat

    var body: some View {
        let film = StripFilm.of(design)
        Canvas { context, size in
            context.withCGContext { context in
                let layout = film.layout
                // An upright frame leaves no room for the stock beside its number.
                let renderer = film.renderer(label: width < layout.long * 0.9 ? "" : stock, ink: ink)
                let window = CGRect(x: film.gap / 2, y: film.pictureTop, width: width, height: film.pictureHeight)
                let strip = CGRect(x: 0, y: film.pictureTop - layout.numberBand - layout.perforation, width: size.width, height: layout.stripHeight)
                renderer.drawEdgePrint(context, index: index, SheetFrameContent(name: name, number: number), window: window, strip: strip)
            }
        }
        .frame(width: width + film.gap, height: StripFilm.height)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}

/// The red pencil on the film, as on the contact sheet: a box round the
/// current frame, a finer one round the rest of the selection, a ring round
/// a pick.
struct StripPencil: View {
    let name: String
    let picked: Bool
    let selected: Bool
    let current: Bool
    /// A 36 mm frame's length on this film: the pencil's weight goes by it.
    let long: CGFloat
    /// How far round the picture it draws.
    private static let reach: CGFloat = 24

    var body: some View {
        Canvas { context, size in
            let picture = CGRect(origin: .zero, size: size).insetBy(dx: Self.reach, dy: Self.reach)
            var strokes = picked ? ContactSheetRenderer.strokes(.pick, picture: picture, name: name) : []
            if current || selected { strokes += ContactSheetRenderer.boxStrokes(round: picture, long: long, current: current, name: name) }
            for stroke in strokes { context.fill(Path(stroke.path()), with: .color(Theme.accent.opacity(stroke.opacity))) }
        }
        .padding(-Self.reach)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
}
