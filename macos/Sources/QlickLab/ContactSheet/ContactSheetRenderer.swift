// Qlick Lab — GPL-3.0-only.
import AppKit
import CoreGraphics
// CTFont and CTFontDescriptor are immutable, safe to share between threads.
@preconcurrency import CoreText
import os

/// What one frame of the sheet shows.
struct SheetFrameContent {
    var name: String
    /// The frame number printed on the film: its place in the whole roll, so it doesn't change with the filter.
    var number: String
    var image: CGImage?
    var flag: PhotoSidecar.Flag?
    var rating = 0
    var edited = false
    /// The colour label, a round sticker on the frame's top left corner.
    var label: ColorLabel?
    /// The stack it stands for or tops: how many, and whether it's open.
    var stack: (count: Int, open: Bool)?
    var selected = false
    var current = false
    /// A second line for the detailed view: date and exposure.
    var caption: String?
    /// How much of the mark is drawn yet, 0…1, while its gesture is animated.
    var markProgress: CGFloat = 1
}

/// The words at the top of a sheet.
struct SheetHeading: Equatable {
    var title = ""
    var subtitle = ""
    var counts = ""
    var notes = ""
    var isEmpty: Bool { title.isEmpty && subtitle.isEmpty && counts.isEmpty && notes.isEmpty }
}

/// The sheet's colours. Red is the pencil's and nothing else's.
struct SheetPalette {
    var sheet: CGColor
    var film: CGColor
    /// What shows through the perforations.
    var hole: CGColor
    var filmEdge: CGColor
    /// Edge print: frame numbers, names.
    var ink: CGColor
    var inkDim: CGColor
    /// Words written on the sheet itself, outside the film.
    var writing: CGColor
    var writingDim: CGColor
    var blank: CGColor
    var pencil: CGColor
    var cursor: CGColor
    var rejectedOpacity: CGFloat

    private static func gray(_ white: CGFloat, _ alpha: CGFloat = 1) -> CGColor { CGColor(gray: white, alpha: alpha) }
    private static func rgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }
    static let pencilRed = CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!, components: [Theme.P3.accent.0, Theme.P3.accent.1, Theme.P3.accent.2, 1])!

    /// The dark sheet: strips lying on black card, as the lab is lit.
    static let dark = SheetPalette(sheet: rgb(0.043, 0.039, 0.035), film: rgb(0.106, 0.098, 0.090), hole: rgb(0.02, 0.02, 0.02), filmEdge: gray(1, 0.05),
                                   ink: gray(0.9, 0.86), inkDim: gray(0.62, 0.7), writing: gray(0.94), writingDim: gray(0.55),
                                   blank: gray(0.07), pencil: pencilRed, cursor: gray(1), rejectedOpacity: 0.36)
    /// A light box under the strips.
    static let lightTable = SheetPalette(sheet: gray(0.9), film: gray(0.02), hole: gray(0.9), filmEdge: gray(0, 0),
                                         ink: gray(0.92, 0.88), inkDim: gray(0.66, 0.75), writing: gray(0.1), writingDim: gray(0.42),
                                         blank: gray(0.08), pencil: pencilRed, cursor: gray(0.05), rejectedOpacity: 0.36)
    /// Printed on white paper: the strips stay black, as a contact print's are.
    static let paper = SheetPalette(sheet: gray(1), film: rgb(0.106, 0.098, 0.090), hole: rgb(0.02, 0.02, 0.02), filmEdge: gray(0, 0),
                                    ink: gray(1, 0.9), inkDim: gray(0.78, 0.9), writing: gray(0.08), writingDim: gray(0.4),
                                    blank: gray(0.1), pencil: pencilRed, cursor: gray(0), rejectedOpacity: 0.45)
    /// Printed as a black sheet, edge to edge.
    static let blackPaper = SheetPalette(sheet: rgb(0.043, 0.039, 0.035), film: rgb(0.106, 0.098, 0.090), hole: rgb(0.02, 0.02, 0.02), filmEdge: gray(1, 0.06),
                                         ink: gray(0.92, 0.9), inkDim: gray(0.7, 0.8), writing: gray(0.95), writingDim: gray(0.62),
                                         blank: gray(0.09), pencil: pencilRed, cursor: gray(1), rejectedOpacity: 0.45)
}

extension SheetPalette {
    /// The same sheet for a film's drawing: the simple one is flat black, its perforations a shade over the sheet.
    func drawn(_ design: SheetOptions.FilmDesign, on background: Background) -> SheetPalette {
        guard design == .simple, background != .lightTable else { return self }
        var palette = self
        palette.film = CGColor(gray: 0, alpha: 1)
        switch background {
        case .dark:
            palette.sheet = CGColor(gray: 0.058, alpha: 1); palette.hole = CGColor(gray: 0.135, alpha: 1); palette.filmEdge = CGColor(gray: 1, alpha: 0.07)
        case .blackPaper:
            palette.sheet = CGColor(gray: 0.04, alpha: 1); palette.hole = CGColor(gray: 0.17, alpha: 1); palette.filmEdge = CGColor(gray: 1, alpha: 0.1)
        case .paper: palette.hole = CGColor(gray: 1, alpha: 1)
        case .lightTable: break
        }
        return palette
    }

    enum Background { case dark, lightTable, paper, blackPaper
        var palette: SheetPalette {
            switch self {
            case .dark: .dark
            case .lightTable: .lightTable
            case .paper: .paper
            case .blackPaper: .blackPaper
            }
        }
    }

    static func of(_ background: Background, design: SheetOptions.FilmDesign) -> SheetPalette { background.palette.drawn(design, on: background) }
}

/// How the edge print of a film reads on its contact print: amber on colour negative, near white on black and
/// white, straw on slide film.
enum EdgeInk {
    case negative, blackAndWhite, slide

    var color: CGColor {
        switch self {
        case .negative: CGColor(srgbRed: 0.788, green: 0.541, blue: 0.271, alpha: 1)
        case .blackAndWhite: CGColor(srgbRed: 0.902, green: 0.886, blue: 0.847, alpha: 1)
        case .slide: CGColor(srgbRed: 0.851, green: 0.761, blue: 0.494, alpha: 1)
        }
    }

    /// The ink of the film a Roll names, by its stock; colour negative when the name is no stock's.
    static func of(film: String, stocks: [Stock]) -> EdgeInk {
        let name = film.lowercased()
        guard !name.isEmpty, let stock = stocks.first(where: { $0.name.lowercased() == name || $0.id.lowercased() == name }) else { return .negative }
        return stock.bw ? .blackAndWhite : stock.positive ? .slide : .negative
    }
}

/// The edge-print face: Rajdhani Bold, the face of QLab's focal lengths (bundled, OFL), else the system's.
enum SheetFonts {
    static let file = "Rajdhani-Bold.ttf"
    private static let registered: Bool = {
        guard let directory = Theme.Fonts.directory() else { return false }
        let url = directory.appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil) || (CTFontCopyPostScriptName(CTFontCreateWithName("Rajdhani-Bold" as CFString, 12, nil)) as String) == "Rajdhani-Bold"
    }()

    /// Fonts are made once a size: a sheet draws hundreds of numbers at a pass.
    private static let cache = OSAllocatedUnfairLock(initialState: [String: CTFont]())
    private static func cached(_ key: String, _ make: () -> CTFont) -> CTFont {
        if let font = cache.withLock({ $0[key] }) { return font }
        let font = make()
        cache.withLock { $0[key] = font }
        return font
    }

    static func edge(_ size: CGFloat) -> CTFont { cached("e\(size)") { makeEdge(size) } }
    static func text(_ size: CGFloat, weight: NSFont.Weight = .regular) -> CTFont {
        cached("t\(size)|\(weight.rawValue)") { NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight) as CTFont }
    }

    private static func makeEdge(_ size: CGFloat) -> CTFont {
        if registered {
            let font = CTFontCreateWithName("Rajdhani-Bold" as CFString, size * 1.12, nil)
            let features: [[CFString: Any]] = [[kCTFontOpenTypeFeatureTag: "tnum", kCTFontOpenTypeFeatureValue: 1]]
            let descriptor = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(font), [kCTFontFeatureSettingsAttribute: features] as CFDictionary)
            return CTFontCreateWithFontDescriptor(descriptor, size * 1.12, nil)
        }
        return NSFont.monospacedDigitSystemFont(ofSize: size, weight: .bold) as CTFont
    }
}

/// Draws a contact sheet into any Core Graphics context whose origin is at the top left (y down): the window's
/// view and the printed page's PDF alike, so the print is the sheet itself and not a picture of the window.
struct ContactSheetRenderer {
    var layout: ContactSheetLayout
    var palette = SheetPalette.dark
    var sidewaysVerticals = false
    var showsNumbers = true
    var showsMarks = true
    /// Printed in the upper band every few frames, as a stock's name is on film.
    var edgeLabel = ""
    var edgeInk = EdgeInk.negative

    // MARK: Sheet and film

    func drawSheet(_ context: CGContext, in rect: CGRect) {
        context.setFillColor(palette.sheet)
        context.fill(rect)
    }

    func drawHeading(_ context: CGContext, _ heading: SheetHeading, scale: CGFloat = 1) {
        guard layout.header > 0, !heading.isEmpty else { return }
        let x = layout.originX + 2, right = layout.originX + layout.stripLength - 2
        var y = layout.margin + 20 * scale
        Self.draw(heading.title, font: SheetFonts.text(17 * scale, weight: .semibold), color: palette.writing, at: CGPoint(x: x, y: y), in: context)
        if !heading.counts.isEmpty {
            Self.draw(heading.counts, font: SheetFonts.text(11 * scale), color: palette.writingDim, at: CGPoint(x: right, y: y), align: .right, in: context)
        }
        y += 18 * scale
        if !heading.subtitle.isEmpty {
            Self.draw(heading.subtitle.uppercased(), font: SheetFonts.text(10 * scale, weight: .medium), color: palette.writingDim, at: CGPoint(x: x, y: y),
                      tracking: 1.1 * scale, in: context)
            y += 16 * scale
        }
        if !heading.notes.isEmpty {
            let note = heading.notes.replacingOccurrences(of: "\n", with: " · ")
            Self.draw(note, font: SheetFonts.text(11 * scale), color: palette.writingDim, at: CGPoint(x: x, y: y), maxWidth: right - x, in: context)
        }
    }

    var perforationRadius: CGFloat {
        layout.style == .classic && layout.design == .realistic ? ContactSheetLayout.perforationMM.corner * layout.millimetre : max(layout.perforation * 0.09, 0.8)
    }

    /// The film of a row: its base, its perforations, and the sheet showing through them.
    func drawStrip(_ context: CGContext, row: Int) {
        guard layout.style != .detail, layout.showsFilm else { return }
        let strip = layout.runsDown ? layout.lyingStrip(row) : layout.strip(row)
        context.saveGState()
        defer { context.restoreGState() }
        if layout.runsDown { context.concatenate(layout.lying(row)) }
        context.setFillColor(palette.film)
        context.fill(strip)
        context.setFillColor(palette.hole)
        let radius = perforationRadius
        for top in [true, false] {
            for hole in layout.perforations(strip: strip, top: top) {
                context.addPath(CGPath(roundedRect: hole, cornerWidth: radius, cornerHeight: radius, transform: nil))
            }
        }
        context.fillPath()
        if palette.filmEdge.alpha > 0 {
            context.setStrokeColor(palette.filmEdge)
            context.setLineWidth(1)
            context.stroke(strip.insetBy(dx: 0.5, dy: 0.5))
        }
    }

    // MARK: Frames

    func drawFrame(_ context: CGContext, index: Int, _ content: SheetFrameContent) {
        let window = layout.picture(index)
        let rejected = content.flag == .reject
        if let image = content.image {
            let aspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
            let (rect, turned) = ContactSheetLayout.fit(aspect: aspect, in: window, sideways: sidewaysVerticals)
            context.saveGState()
            context.setAlpha(rejected ? palette.rejectedOpacity : 1)
            // The window hands over thumbnails already at their size; a larger one (print) is resampled well.
            context.interpolationQuality = CGFloat(image.width) > rect.width * 2.4 ? .high : .medium
            Self.draw(image, in: rect, turned: turned, context)
            context.restoreGState()
        } else {
            context.setFillColor(palette.blank)
            context.fill(window)
        }
        if layout.runsDown, layout.showsFilm {
            // Printed along the film, whichever way it lies.
            context.saveGState()
            context.concatenate(layout.lying(layout.row(of: index)))
            drawEdgePrint(context, index: index, content, window: layout.lyingPicture(index), strip: layout.lyingStrip(layout.row(of: index)))
            context.restoreGState()
        } else {
            drawEdgePrint(context, index: index, content, window: window, strip: layout.strip(layout.row(of: index)))
        }
        drawLabel(context, content, picture: content.image == nil ? window : pictureRect(index, content))
        drawEdited(context, content, picture: content.image == nil ? window : pictureRect(index, content))
        drawStack(context, content, picture: content.image == nil ? window : pictureRect(index, content))
    }

    /// An edited photograph's red dot at the picture's top right, as in the grid and the strip
    /// (`PhotoMarks`), with a dark rim so it reads on a bright sky.
    func drawEdited(_ context: CGContext, _ content: SheetFrameContent, picture: CGRect) {
        guard content.edited else { return }
        let diameter = min(max(layout.frame.width * 0.045, 6), 10)
        let inset = max(diameter * 0.9, 5)
        let dot = CGRect(x: picture.maxX - inset - diameter, y: picture.minY + inset, width: diameter, height: diameter)
        context.saveGState()
        context.setFillColor(palette.pencil)
        context.fillEllipse(in: dot)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.45))
        context.setLineWidth(max(diameter * 0.1, 0.75))
        context.strokeEllipse(in: dot.insetBy(dx: 0.4, dy: 0.4))
        context.restoreGState()
    }

    /// A stack's badge at the picture's bottom right: two cards and how many, filled while it's closed.
    func drawStack(_ context: CGContext, _ content: SheetFrameContent, picture: CGRect) {
        guard let stack = content.stack else { return }
        let height = min(max(layout.frame.width * 0.085, 12), 18)
        let font = CTFontCreateUIFontForLanguage(.system, height * 0.62, nil) ?? CTFontCreateWithName("Helvetica-Bold" as CFString, height * 0.62, nil)
        let bold = CTFontCreateCopyWithSymbolicTraits(font, 0, nil, .boldTrait, .boldTrait) ?? font
        let ink = stack.open ? CGColor(gray: 0.94, alpha: 1) : CGColor(gray: 0, alpha: 1)
        let text = NSAttributedString(string: "\(stack.count)", attributes: [.font: bold, .foregroundColor: ink])
        let line = CTLineCreateWithAttributedString(text)
        let textWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let glyph = height * 0.5
        let width = height * 0.45 + glyph + height * 0.2 + textWidth + height * 0.4
        let inset = max(height * 0.35, 4)
        let badge = CGRect(x: picture.maxX - inset - width, y: picture.maxY - inset - height, width: width, height: height)
        context.saveGState()
        let capsule = CGPath(roundedRect: badge, cornerWidth: height / 2, cornerHeight: height / 2, transform: nil)
        context.setFillColor(stack.open ? CGColor(gray: 0, alpha: 0.6) : CGColor(gray: 0.94, alpha: 1))
        context.addPath(capsule); context.fillPath()
        context.setStrokeColor(stack.open ? CGColor(gray: 0.94, alpha: 0.7) : CGColor(gray: 0, alpha: 0.35))
        context.setLineWidth(1)
        context.addPath(capsule); context.strokePath()
        // Two cards, one behind the other.
        let card = CGRect(x: badge.minX + height * 0.45, y: badge.midY - glyph * 0.35, width: glyph * 0.72, height: glyph * 0.72)
        context.setStrokeColor(ink)
        context.setLineWidth(max(height * 0.08, 1))
        context.stroke(card.offsetBy(dx: glyph * 0.22, dy: -glyph * 0.22))
        context.setFillColor(stack.open ? CGColor(gray: 0, alpha: 1) : CGColor(gray: 0.94, alpha: 1))
        context.fill(card); context.stroke(card)
        // The count (the context is flipped: text is drawn upright).
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        let ascent = CTFontGetAscent(bold), descent = CTFontGetDescent(bold)
        context.textPosition = CGPoint(x: badge.minX + height * 0.45 + glyph + height * 0.2, y: badge.midY + (ascent - descent) / 2)
        CTLineDraw(line, context)
        context.restoreGState()
    }

    /// The colour label: a round sticker laid on the picture's top left corner, as on a print, with a dark rim so it
    /// reads on a bright sky. In every style, and printed.
    func drawLabel(_ context: CGContext, _ content: SheetFrameContent, picture: CGRect) {
        guard ColorLabel.inInterface, let label = content.label else { return }
        let diameter = min(max(layout.frame.width * 0.065, 7), 15)
        let inset = max(diameter * 0.45, 3)
        let dot = CGRect(x: picture.minX + inset, y: picture.minY + inset, width: diameter, height: diameter)
        context.saveGState()
        context.setFillColor(label.cgColor)
        context.fillEllipse(in: dot)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.6))
        context.setLineWidth(max(diameter * 0.1, 0.8))
        context.strokeEllipse(in: dot.insetBy(dx: 0.4, dy: 0.4))
        context.restoreGState()
    }

    /// The edge print of a 35 mm strip, outside the perforations as the film carries it: along the top, the frame's
    /// number and the stock's name; along the bottom, the file's name where a still film has its DX code, the frame's
    /// number by its arrow (▸12A) and the stars.
    private func drawFilmEdge(_ context: CGContext, index: Int, _ content: SheetFrameContent, window: CGRect, strip: CGRect) {
        let mm = layout.millimetre, u = window.minX - mm
        let ink = edgeInk.color
        let top = strip.minY + 1.62 * mm, bottom = strip.maxY - 0.45 * mm
        let edge = SheetFonts.edge(1.75 * mm / 1.12), small = SheetFonts.edge(1.5 * mm / 1.12)
        if showsNumbers {
            Self.draw(content.number, font: edge, color: ink, at: CGPoint(x: u + 1.3 * mm, y: top), tracking: 0.105 * mm, in: context)
            Self.draw(content.number + "A", font: small, color: ink, at: CGPoint(x: u + 22.1 * mm, y: bottom), tracking: 0.09 * mm, in: context)
            let arrow = CGMutablePath()
            let ay = bottom - 0.83 * mm
            arrow.move(to: CGPoint(x: u + 21.3 * mm, y: ay))
            arrow.addLine(to: CGPoint(x: u + 21.92 * mm, y: ay + 0.36 * mm))
            arrow.addLine(to: CGPoint(x: u + 21.3 * mm, y: ay + 0.72 * mm))
            arrow.closeSubpath()
            context.setFillColor(ink)
            context.addPath(arrow)
            context.fillPath()
        }
        if !edgeLabel.isEmpty {
            Self.draw(edgeLabel.uppercased(), font: edge, color: ink, at: CGPoint(x: u + 6.5 * mm, y: top), tracking: 0.105 * mm,
                      maxWidth: 28 * mm, in: context)
        }
        if layout.showsNames && !layout.namesUnder {
            Self.draw(Self.stem(content.name), font: small, color: ink, at: CGPoint(x: u + 1.3 * mm, y: bottom), tracking: 0.03 * mm,
                      maxWidth: 18.9 * mm, in: context)
        }
        if content.rating > 0 {
            Self.draw(String(repeating: "★", count: content.rating), font: SheetFonts.text(1.6 * mm), color: ink,
                      at: CGPoint(x: u + 36.6 * mm, y: bottom), align: .right, in: context)
        }
    }

    /// Under the frame: on the sheet, below the strip, in the sheet's own writing.
    private func drawNameUnder(_ context: CGContext, _ content: SheetFrameContent, window: CGRect) {
        let size = min(max(ContactSheetLayout.nameBand(min(layout.frame.width, layout.frame.height)) * 0.7, 8), 12)
        Self.draw(Self.stem(content.name), font: SheetFonts.text(size, weight: .medium), color: palette.writingDim,
                  at: CGPoint(x: window.minX + 1, y: window.maxY + layout.printBand + layout.perforation + size + 2), maxWidth: window.width, in: context)
    }

    /// A frame's number, its name, its stars and the stock's name, on the film or the sheet round `window`. Develop's film
    /// strip prints its edges with it too.
    func drawEdgePrint(_ context: CGContext, index: Int, _ content: SheetFrameContent, window: CGRect, strip: CGRect) {
        let h = min(layout.frame.width, layout.frame.height)
        // Without the film the edge print is written on the sheet itself.
        let ink = layout.showsFilm ? palette.ink : palette.writing, inkDim = layout.showsFilm ? palette.inkDim : palette.writingDim
        switch layout.style {
        case .classic where layout.showsFilm && layout.design == .realistic:
            drawFilmEdge(context, index: index, content, window: window, strip: strip)
            if layout.namesUnder { drawNameUnder(context, content, window: window) }
        case .classic, .compact:
            let compact = layout.style == .compact
            if showsNumbers {
                let size = min(max(layout.numberBand * 0.78, 8), 17)
                let baseline = window.minY - (layout.numberBand - size * 0.72) / 2
                Self.draw(content.number, font: SheetFonts.edge(size), color: ink,
                          at: CGPoint(x: compact ? window.minX + 2 : window.midX, y: baseline), align: compact ? .left : .center, tracking: size * 0.06, in: context)
            }
            if compact, content.rating > 0, showsNumbers {
                // No band under a compact frame: the stars go beside its number.
                let size = min(max(layout.numberBand * 0.6, 7), 12)
                Self.draw(String(repeating: "★", count: content.rating), font: SheetFonts.text(size), color: ink,
                          at: CGPoint(x: window.maxX - 2, y: window.minY - (layout.numberBand - size * 0.72) / 2), align: .right, in: context)
            }
            if layout.namesUnder {
                drawNameUnder(context, content, window: window)
            } else if compact, layout.showsNames, content.rating == 0, window.width >= 90 {
                // Compact has no band under its frames: on the edge, the name runs beside the number.
                let size = min(max(layout.numberBand * 0.6, 7), 11)
                Self.draw(Self.stem(content.name), font: SheetFonts.text(size, weight: .medium), color: inkDim,
                          at: CGPoint(x: window.maxX - 2, y: window.minY - (layout.numberBand - size * 0.72) / 2), align: .right,
                          maxWidth: window.width * 0.6, in: context)
            }
            guard !compact, layout.printBand >= 10 else { return }
            let size = min(max(layout.printBand * 0.62, 7.5), 11)
            let baseline = window.maxY + (layout.printBand + size * 0.7) / 2
            // The stock's name runs along the film's lower edge, every third frame, where no stars are.
            let labelled = !edgeLabel.isEmpty && index % 3 == 0 && content.rating == 0 && window.width >= 110
            if layout.showsNames && !layout.namesUnder {
                Self.draw(Self.stem(content.name), font: SheetFonts.text(size, weight: .medium), color: inkDim,
                          at: CGPoint(x: window.minX + 1, y: baseline), maxWidth: window.width * (content.rating > 0 || labelled ? 0.5 : 0.96), in: context)
            }
            if content.rating > 0 {
                Self.draw(String(repeating: "★", count: content.rating), font: SheetFonts.text(size * 1.15), color: ink,
                          at: CGPoint(x: window.maxX - 1, y: baseline), align: .right, in: context)
            } else if labelled {
                Self.draw(edgeLabel.uppercased(), font: SheetFonts.edge(size * 0.92), color: inkDim,
                          at: CGPoint(x: window.maxX - 1, y: baseline), align: .right, tracking: size * 0.1,
                          maxWidth: window.width * (layout.showsNames ? 0.48 : 0.96), in: context)
            }
        case .detail, .grid:
            let y = window.maxY + 17
            if showsNumbers {
                Self.draw(content.number, font: SheetFonts.edge(13), color: palette.writing, at: CGPoint(x: window.minX, y: y), in: context)
            }
            if layout.showsNames {
                Self.draw(content.name, font: SheetFonts.text(11, weight: .medium), color: palette.writing,
                          at: CGPoint(x: window.minX + (showsNumbers ? 30 : 0), y: y), maxWidth: window.width - (showsNumbers ? 30 : 0) - (content.rating > 0 ? 62 : 0), in: context)
            }
            if content.rating > 0 {
                Self.draw(String(repeating: "★", count: content.rating), font: SheetFonts.text(10.5), color: palette.writing,
                          at: CGPoint(x: window.maxX, y: y), align: .right, in: context)
            }
            if let caption = content.caption, !caption.isEmpty {
                Self.draw(caption, font: SheetFonts.text(10.5), color: palette.writingDim, at: CGPoint(x: window.minX, y: y + 16), maxWidth: window.width, in: context)
            }
            _ = h
        }
    }

    // MARK: Pencil

    /// The red pencil: a ring round a pick, a cross over a reject. Drawn over every frame, since a ring reaches past its own.
    func drawMark(_ context: CGContext, index: Int, _ content: SheetFrameContent) {
        guard showsMarks, let flag = content.flag else { return }
        for stroke in Self.strokes(flag, picture: layout.picture(index), name: content.name, tight: layout.style == .detail) {
            context.setFillColor(palette.pencil.copy(alpha: CGFloat(stroke.opacity)) ?? palette.pencil)
            context.addPath(stroke.path(progress: content.markProgress))
            context.fillPath()
        }
    }

    /// What's drawn by hand on a frame, over the film as over the picture. Without its `image`, the picture is where its
    /// shape, `fallback`, puts it.
    func drawAnnotations(_ context: CGContext, index: Int, _ marks: [SheetMark], image: CGImage?, fallback: CGFloat = 1.5, clip: CGRect? = nil) {
        guard !marks.isEmpty else { return }
        let aspect = image.map { CGFloat($0.width) / CGFloat(max($0.height, 1)) } ?? fallback
        let (rect, turned) = ContactSheetLayout.fit(aspect: aspect, in: layout.picture(index), sideways: sidewaysVerticals)
        SheetMarkDrawing.draw(marks, at: SheetMarkDrawing.place(rect, turned: turned), scale: clip == nil ? 8 : 1, clip: clip, in: context)
    }

    /// `tight`: the ring stays close to the picture, where there is no film round it to draw on.
    static func strokes(_ flag: PhotoSidecar.Flag, picture: CGRect, name: String, tight: Bool = false) -> [GreasePencil.Stroke] {
        let weight = GreasePencil.weight(forFrameWidth: max(picture.width, picture.height))
        switch flag {
        case .pick:
            let rect = tight ? picture.insetBy(dx: -picture.width * 0.025, dy: -picture.height * 0.04) : GreasePencil.ringRect(around: picture)
            return GreasePencil.ring(in: rect, seed: name, weight: weight)
        case .reject: return GreasePencil.cross(in: picture, seed: name, weight: weight * 1.45)
        }
    }

    /// Everything a frame's mark can cover, to redraw when it changes.
    func markBounds(_ index: Int) -> CGRect {
        let picture = layout.picture(index)
        let ring = GreasePencil.ringRect(around: picture)
        // Upright, a frame's number and name are along its sides on the film, or over and under it without.
        return layout.runsDown ? ring.insetBy(dx: -picture.width * 0.1 - 6, dy: -picture.height * 0.08 - 6 - layout.numberBand)
            : ring.insetBy(dx: -picture.width * 0.08 - 6, dy: -picture.height * 0.1 - 6)
    }

    /// Where a frame's picture lies in its window: fitted whole, an upright one perhaps on its side.
    func pictureRect(_ index: Int, _ content: SheetFrameContent) -> CGRect {
        let window = layout.picture(index)
        guard let image = content.image else { return window }
        return ContactSheetLayout.fit(aspect: CGFloat(image.width) / CGFloat(max(image.height, 1)), in: window, sideways: sidewaysVerticals).rect
    }

    /// The pencil that boxes the frame the keys act on: the lab's red, as the Grid draws its box in the accent.
    static let boxColour = SheetPalette.pencilRed
    /// In grey while the red is for annotating, so the box isn't taken for a drawing.
    var boxesInGrey = false

    /// Every selected frame is boxed by hand in red pencil, round the picture itself, so the eye finds the selection
    /// at once; the frame the keys act on has the heavier line, the others a finer one of the same pencil.
    func drawSelection(_ context: CGContext, index: Int, _ content: SheetFrameContent) {
        guard content.current || content.selected else { return }
        let picture = pictureRect(index, content)
        let colour = boxesInGrey ? CGColor(gray: 0.55, alpha: 1) : Self.boxColour
        for stroke in Self.boxStrokes(round: picture, long: layout.long, current: content.current, name: content.name) {
            context.setFillColor(colour.copy(alpha: CGFloat(stroke.opacity)) ?? colour)
            context.addPath(stroke.path())
            context.fillPath()
        }
    }

    /// The box round `picture`, on film whose frames are `long`.
    static func boxStrokes(round picture: CGRect, long: CGFloat, current: Bool, name: String) -> [GreasePencil.Stroke] {
        let full = min(max(long / 70, 1.6), 3.4)
        return GreasePencil.box(in: picture.insetBy(dx: -full * 1.6, dy: -full * 1.6), seed: name, weight: current ? full : max(full * 0.5, 1))
    }

    // MARK: Helpers

    static func stem(_ name: String) -> String { (name as NSString).deletingPathExtension }

    /// Draws `image` upright in a context whose y axis points down.
    static func draw(_ image: CGImage, in rect: CGRect, turned: Bool = false, _ context: CGContext) {
        context.saveGState()
        if turned {
            // A quarter turn anticlockwise, as an upright frame lies on the strip; clockwise for a wide one on a strip
            // that runs down.
            context.translateBy(x: rect.midX, y: rect.midY)
            context.rotate(by: turn(filling: rect))
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(x: -rect.height / 2, y: -rect.width / 2, width: rect.height, height: rect.width))
        } else {
            context.translateBy(x: rect.minX, y: rect.maxY)
            context.scaleBy(x: 1, y: -1)
            context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        }
        context.restoreGState()
    }

    /// The quarter turn of a picture turned to fill `rect`.
    static func turn(filling rect: CGRect) -> CGFloat { rect.height > rect.width ? .pi / 2 : -.pi / 2 }

    enum Align { case left, center, right }

    /// One line of text with its baseline at `point`, in a context whose y axis points down.
    static func draw(_ text: String, font: CTFont, color: CGColor, at point: CGPoint, align: Align = .left, tracking: CGFloat = 0,
                     maxWidth: CGFloat? = nil, in context: CGContext) {
        guard !text.isEmpty else { return }
        var attributes: [NSAttributedString.Key: Any] = [.init(kCTFontAttributeName as String): font, .init(kCTForegroundColorAttributeName as String): color]
        if tracking != 0 { attributes[.init(kCTKernAttributeName as String)] = tracking }
        var line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
        if let maxWidth, CTLineGetTypographicBounds(line, nil, nil, nil) > Double(maxWidth) {
            let ellipsis = CTLineCreateWithAttributedString(NSAttributedString(string: "…", attributes: attributes))
            guard let cut = CTLineCreateTruncatedLine(line, Double(max(maxWidth, 1)), .middle, ellipsis) else { return }
            line = cut
        }
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let x = switch align { case .left: point.x; case .center: point.x - width / 2; case .right: point.x - width }
        context.saveGState()
        context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
        context.textPosition = CGPoint(x: x, y: point.y)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
