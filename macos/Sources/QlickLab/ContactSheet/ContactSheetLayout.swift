// Qlick Lab — GPL-3.0-only.
import CoreGraphics
import Foundation

/// Where everything on a contact sheet goes: strips of 35 mm film cut to the sheet's width, their frames, perforations
/// and edge bands. Pure geometry from a frame count, a width and a frame size, so the window, the printed page and
/// the tests all lay a sheet out the same way, and a sheet of thousands of frames costs nothing until it's drawn.
///
/// The proportions are a 135 film's: a 36 × 24 mm frame every 38 mm, eight perforations to a frame.
struct ContactSheetLayout: Equatable, Sendable {
    typealias Style = SheetOptions.Style

    let style: Style
    let count: Int
    let width: CGFloat
    /// The picture window of one frame.
    let frame: CGSize
    let columns: Int
    /// Space kept at the top for the sheet's heading.
    let header: CGFloat
    let showsNames: Bool
    /// The names written on the sheet under each strip's frames instead of on the film's edge.
    let namesUnder: Bool
    /// The film under the frames: its base and perforations.
    let showsFilm: Bool
    /// The film's drawing (`SheetOptions.FilmDesign`): to the millimetre, or the simpler one with bands for its print.
    let design: SheetOptions.FilmDesign
    /// The strips run from top to bottom, side by side, as when the photographs are upright: the film turned a quarter
    /// clockwise, its frames upright, read down one strip and then down the next. `columns` is then the frames of a
    /// strip, and a sheet with more strips than fit side by side goes on in another row of them underneath.
    let runsDown: Bool
    /// Strips side by side, when they run down; one otherwise.
    let across: Int

    /// From one frame's leading edge to the next, along the film.
    let pitch: CGFloat
    /// Film before the first frame and after the last.
    let lead: CGFloat
    /// A row of perforations.
    let perforation: CGFloat
    /// The band above the picture, where the frame number is printed.
    let numberBand: CGFloat
    /// The band under the picture: the file's name and the stars.
    let printBand: CGFloat
    /// Sheet showing between two strips (or two rows of the detailed view).
    let gap: CGFloat
    /// Sheet round the strips.
    let margin: CGFloat

    init(style: Style, count: Int, width: CGFloat, frameWidth: CGFloat, header: CGFloat = 0, showsNames: Bool = true, columns fixed: Int? = nil, margin: CGFloat? = nil,
         showsFilm: Bool = true, namesUnder: Bool = false, runsDown down: Bool = false, length: CGFloat? = nil, across fixedAcross: Int? = nil,
         design: SheetOptions.FilmDesign = .realistic) {
        self.style = style == .grid ? .detail : style
        self.showsFilm = showsFilm
        self.design = design
        self.count = max(count, 0)
        self.width = max(width, 1)
        self.header = header
        self.showsNames = showsNames
        let under = showsNames && namesUnder && (style == .classic || style == .compact)
        self.namesUnder = under
        let down = down && (style == .classic || style == .compact)
        runsDown = down
        var w = max(frameWidth, 24)
        let m = margin ?? (style == .compact ? 14 : 26)
        self.margin = m
        func metrics(_ w: CGFloat) -> (pitch: CGFloat, lead: CGFloat) {
            switch style {
            case .classic, .compact: (w * 38 / 36, showsFilm ? w * 0.07 : 0)
            case .detail, .grid: (w + max(w * 0.09, 14), 0)
            }
        }
        var (pitch, lead) = metrics(w)
        let inner = self.width - 2 * m
        if down {
            // Without the film, a frame's number and name are written over and under it: they're part of its pitch.
            func along(_ w: CGFloat) -> (pitch: CGFloat, lead: CGFloat) {
                guard !showsFilm else { return metrics(w) }
                let bands = Self.bands(style: style, short: (w * 2 / 3).rounded(), film: false, names: showsNames, under: under)
                return (w + bands.number + bands.print + (under ? Self.nameBand((w * 2 / 3).rounded()) : 0) + max(w * 0.04, 6), 0)
            }
            if let fixed {
                columns = max(fixed, 1)
                // A printed page: the strip fills its height, as a lying one fills its width.
                if let length {
                    var low: CGFloat = 8, high = max(length, 16)
                    for _ in 0..<40 {
                        let middle = (low + high) / 2, (pitch, lead) = along(middle)
                        if CGFloat(columns) * pitch - (showsFilm ? pitch - middle : 0) + 2 * lead <= length { low = middle } else { high = middle }
                    }
                    w = low
                }
            } else {
                // As many as the view shows whole, so a strip is read without scrolling; never more than the six it's cut to.
                let (pitch, lead) = along(w)
                columns = min(max(Int((((length ?? .infinity) - 2 * lead + pitch - w) / pitch).rounded(.down).clamped(to: 0...6)), 3), 6)
            }
            (pitch, lead) = along(w)
        } else if let fixed {
            // A printed page: so many columns fill the width exactly.
            columns = max(fixed, 1)
            let unit = style == .detail ? (CGFloat(columns) + CGFloat(columns - 1) * 0.09) : (CGFloat(columns) * 38 / 36 + 0.14 - 2.0 / 36)
            w = inner / unit
            (pitch, lead) = metrics(w)
            if style == .detail { pitch = w * 1.09 }
        } else {
            let between = pitch - w
            columns = max(Int(((inner - 2 * lead + between) / pitch).rounded(.down)), 1)
        }
        self.pitch = pitch
        self.lead = lead
        let h = (w * 2 / 3).rounded()
        frame = down ? CGSize(width: h, height: w.rounded()) : CGSize(width: w.rounded(), height: h)
        let realistic = showsFilm && design == .realistic
        let bands = Self.bands(style: style, short: h, film: realistic, names: showsNames, under: under)
        numberBand = bands.number
        printBand = bands.print
        switch style {
        case .classic, .compact:
            // A 35 mm strip as it is: 35 mm wide, the 24 mm frame between two edges of 5.5 mm that hold the
            // perforations and, outside them, the edge print.
            perforation = !showsFilm ? 0 : style == .compact ? (h * 0.12).rounded() : realistic ? h * 5.5 / 24 : (h * 0.15).rounded()
            // Without the film, strips that run down have their names in the pitch, not beside them.
            gap = (style == .classic ? max((h * 0.2).rounded(), 14) : showsFilm || !down ? 3 : 8) + (under && (showsFilm || !down) ? Self.nameBand(h) : 0)
        case .detail, .grid:
            perforation = 0
            gap = 16
        }
        let strip = 2 * perforation + (showsFilm ? numberBand + printBand : 0) + h
        across = !down ? 1 : fixedAcross ?? max(Int(((inner + gap) / (strip + gap)).rounded(.down)), 1)
    }

    /// The bands over and under a frame, for its number and its name, where they aren't printed outside the perforations.
    private static func bands(style: Style, short h: CGFloat, film: Bool, names: Bool, under: Bool) -> (number: CGFloat, print: CGFloat) {
        switch style {
        case .classic where film: (0, 0)
        case .classic: (max((h * 0.125).rounded(), 12), names && !under ? max((h * 0.115).rounded(), 11) : (h * 0.05).rounded())
        case .compact: (max((h * 0.115).rounded(), 10), (h * 0.03).rounded())
        case .detail, .grid: (0, 50)
        }
    }

    /// The line a name takes under a strip's frame.
    static func nameBand(_ frameHeight: CGFloat) -> CGFloat { max((frameHeight * 0.12).rounded(), 13) }

    /// The strips the frames are cut into, in reading order.
    var rows: Int { count == 0 ? 0 : (count + columns - 1) / columns }
    /// A frame's long side, along the film.
    var long: CGFloat { max(frame.width, frame.height) }
    /// The film between two frames (or what separates them without it).
    var between: CGFloat { pitch - (runsDown ? frame.height : frame.width) }
    /// A strip from one edge of its film to the other.
    var stripHeight: CGFloat { runsDown && !showsFilm ? frame.width : 2 * perforation + numberBand + min(frame.width, frame.height) + printBand }
    /// From a row of strips to the next.
    var rowPitch: CGFloat { runsDown ? length(columns) + max(gap, 22) : stripHeight + gap }
    private var rowGap: CGFloat { runsDown ? max(gap, 22) : gap }
    /// A strip of this many frames, from its first end to its last.
    private func length(_ frames: Int) -> CGFloat {
        if style == .detail { return CGFloat(columns) * pitch - between }
        // Without the film, the last frame's own bands end the strip.
        return CGFloat(frames) * pitch - (runsDown && !showsFilm ? max(long * 0.04, 6) : between) + 2 * lead
    }
    /// The width the strips cover: a full strip's length, or those side by side.
    var stripLength: CGFloat { runsDown ? CGFloat(across) * (stripHeight + gap) - gap : length(columns) }
    /// A full strip of film, as it lies.
    var fullStrip: CGSize { runsDown ? CGSize(width: stripHeight, height: length(columns)) : CGSize(width: length(columns), height: stripHeight) }
    /// Strips are centred on the sheet.
    var originX: CGFloat { max(((width - stripLength) / 2).rounded(), margin) }
    var top: CGFloat { margin + header }
    /// Rows of strips, one under the other.
    private var lines: Int { (rows + across - 1) / across }
    var height: CGFloat {
        guard rows > 0 else { return top + margin }
        // A single row of strips is as tall as its longest.
        if runsDown, rows == 1 { return top + length(count) + margin }
        return top + CGFloat(lines) * rowPitch - rowGap + margin
    }

    func row(of index: Int) -> Int { index / columns }
    func column(of index: Int) -> Int { index % columns }
    func frames(inRow row: Int) -> Range<Int> { min(row * columns, count)..<min((row + 1) * columns, count) }

    /// The strip of film (or, in the detailed view, the row's band) for a row. The last one is cut after its last frame.
    func strip(_ row: Int) -> CGRect {
        let length = length(frames(inRow: row).count)
        if runsDown {
            return CGRect(x: originX + CGFloat(row % across) * (stripHeight + gap), y: top + CGFloat(row / across) * rowPitch, width: stripHeight, height: length)
        }
        return CGRect(x: originX, y: top + CGFloat(row) * rowPitch, width: length, height: stripHeight)
    }

    /// A frame's picture window.
    func picture(_ index: Int) -> CGRect {
        let row = row(of: index), column = CGFloat(column(of: index))
        if runsDown {
            // The film lies a quarter turn clockwise: its upper edge is on the right.
            let x = originX + CGFloat(row % across) * (stripHeight + gap), y = top + CGFloat(row / across) * rowPitch + lead + column * pitch
            return CGRect(x: showsFilm ? x + perforation + printBand : x, y: showsFilm ? y : y + numberBand, width: frame.width, height: frame.height)
        }
        return CGRect(x: originX + lead + column * pitch, y: top + CGFloat(row) * rowPitch + perforation + numberBand,
                      width: frame.width, height: frame.height)
    }

    /// Everything that is a frame's: its picture, the bands above and under it, and half the space to its neighbours.
    func cell(_ index: Int) -> CGRect {
        let picture = picture(index)
        if runsDown {
            let strip = strip(row(of: index))
            return CGRect(x: strip.minX - gap / 2, y: picture.minY - (showsFilm ? 0 : numberBand) - between / 2, width: stripHeight + gap, height: pitch)
        }
        return CGRect(x: picture.minX - between / 2, y: top + CGFloat(row(of: index)) * rowPitch - gap / 2, width: pitch, height: rowPitch)
    }

    /// The frame whose picture is under `point`, with a little tolerance round it.
    func index(at point: CGPoint, slop: CGFloat = 3) -> Int? {
        guard count > 0, point.y >= top - slop else { return nil }
        let row: Int, column: Int
        if runsDown {
            let line = Int(((point.y - top + slop) / rowPitch).rounded(.down)), side = Int(((point.x - originX + gap / 2) / (stripHeight + gap)).rounded(.down))
            guard line >= 0, side >= 0, side < across else { return nil }
            row = line * across + side
            let start = top + CGFloat(line) * rowPitch + lead + (showsFilm ? 0 : numberBand)
            column = Int(((point.y - start + between / 2) / pitch).rounded(.down))
        } else {
            row = Int(((point.y - top) / rowPitch).rounded(.down))
            column = Int(((point.x - originX - lead + between / 2) / pitch).rounded(.down))
        }
        guard row >= 0, row < rows, column >= 0, column < columns else { return nil }
        let index = row * columns + column
        guard index < count, picture(index).insetBy(dx: -slop, dy: -slop).contains(point) else { return nil }
        return index
    }

    /// The strips that reach into `rect`: with those that run down, every strip of the rows it touches.
    func rows(in rect: CGRect) -> Range<Int> {
        guard rows > 0 else { return 0..<0 }
        let first = Int(((rect.minY - top) / rowPitch).rounded(.down)), last = Int(((rect.maxY - top) / rowPitch).rounded(.down))
        let low = min(max(first, 0) * across, rows), high = min(max(last + 1, 0) * across, rows)
        return low..<max(low, high)
    }

    /// Frames whose pictures touch `rect`.
    func indices(in rect: CGRect) -> [Int] {
        rows(in: rect).flatMap { frames(inRow: $0) }.filter { picture($0).intersects(rect) }
    }

    /// The frame `rows` strips further than `index` (up and down for lying strips, left and right for those that run
    /// down), at the same place on it; the last frame for a short last strip.
    func vertical(from index: Int, by rows: Int) -> Int? {
        let target = index + rows * columns
        if target < 0 { return nil }
        if target >= count { return row(of: index) < self.rows - 1 ? count - 1 : nil }
        return target
    }

    // MARK: Film that runs down

    /// The strip as if it lay flat from the origin, for what is printed on the film: `lying(_:)` brings it in place.
    func lyingStrip(_ row: Int) -> CGRect { CGRect(x: 0, y: 0, width: length(frames(inRow: row).count), height: stripHeight) }
    /// A frame's window on its strip lying flat.
    func lyingPicture(_ index: Int) -> CGRect {
        CGRect(x: lead + CGFloat(column(of: index)) * pitch, y: perforation + numberBand, width: long, height: min(frame.width, frame.height))
    }
    /// The quarter turn clockwise that lays a flat strip where it is on the sheet.
    func lying(_ row: Int) -> CGAffineTransform {
        let strip = strip(row)
        return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: strip.maxX, ty: strip.minY)
    }

    // MARK: Perforations

    /// A millimetre of the film, on the sheet.
    var millimetre: CGFloat { long / 36 }

    /// Kodak Standard perforations: along the film, across it, their corners' radius, and from the film's edge, in mm.
    static let perforationMM = (along: 1.981, across: 2.794, corner: 0.51, edge: 2.01)

    /// The perforations of a strip's top or bottom row: eight to a frame, as on 135 film.
    func perforations(strip: CGRect, top: Bool) -> [CGRect] {
        guard perforation > 0 else { return [] }
        if style == .classic, design == .realistic {
            // Every 4.75 mm, at a Kodak Standard perforation's size, lined up on the frames as a camera's sprocket does.
            let mm = millimetre, k = Self.perforationMM
            let size = CGSize(width: k.along * mm, height: k.across * mm)
            let y = top ? strip.minY + k.edge * mm : strip.maxY - (k.edge + k.across) * mm
            let step = pitch / 8, first = strip.minX + lead - mm + (step - size.width) / 2
            var x = first - (((first - strip.minX) / step).rounded(.down)) * step
            var holes: [CGRect] = []
            while x + size.width <= strip.maxX {
                if x >= strip.minX { holes.append(CGRect(x: x, y: y, width: size.width, height: size.height)) }
                x += step
            }
            return holes
        }
        let step = pitch / 8
        let size = CGSize(width: (step * 0.56).rounded(), height: (perforation * 0.52).rounded())
        let y = top ? strip.minY + (perforation - size.height) / 2 : strip.maxY - perforation + (perforation - size.height) / 2
        var holes: [CGRect] = []
        var x = strip.minX + step * 0.3
        while x + size.width <= strip.maxX - step * 0.1 {
            holes.append(CGRect(x: x.rounded(), y: y.rounded(), width: size.width, height: size.height))
            x += step
        }
        return holes
    }

    /// How a picture `aspect` wide for its height sits in a frame's window: fitted whole, never cropped. An upright
    /// one turned a quarter fills a wide window like the others, as it lies on the film; so does a wide one in an
    /// upright window (`ContactSheetRenderer.draw` turns each the way the film has it).
    static func fit(aspect: CGFloat, in window: CGRect, sideways: Bool) -> (rect: CGRect, turned: Bool) {
        guard aspect > 0, aspect.isFinite else { return (window, false) }
        let turned = sideways && (window.height > window.width ? aspect > 1.02 : aspect < 0.98)
        let ratio = turned ? 1 / aspect : aspect
        var size = CGSize(width: window.width, height: window.width / ratio)
        if size.height > window.height { size = CGSize(width: window.height * ratio, height: window.height) }
        return (CGRect(x: window.midX - size.width / 2, y: window.midY - size.height / 2, width: size.width, height: size.height), turned)
    }
}

private extension CGFloat {
    func clamped(to range: ClosedRange<CGFloat>) -> CGFloat { Swift.min(Swift.max(self, range.lowerBound), range.upperBound) }
}
