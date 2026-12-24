// Qlick Lab — GPL-3.0-only.
import CoreText
import Foundation

/// What's written on the sheet: the capitals a photographer prints with a wax pencil, each letter a few strokes of the
/// same nib as the drawings. No letter comes out twice the same, and one typed never changes those before it.
enum InkLetters {
    /// From one line to the next, in heights of a capital.
    static let pitch: CGFloat = 1.55
    private static let gap: CGFloat = 0.19, blank: CGFloat = 0.36

    struct Glyph: Sendable {
        var width: CGFloat
        /// Its strokes, from the top of the capital (0) to its foot (1); `smooth` ones bend through their points.
        var strokes: [(smooth: Bool, points: [CGPoint])]

        /// "0.6|l 0,1 .3,0|s …": its width, then its strokes, straight or smooth.
        init(_ text: String) {
            let parts = text.split(separator: "|")
            width = CGFloat(Double(parts[0]) ?? 0)
            strokes = parts.dropFirst().map { part in
                let words = part.split(separator: " ")
                return (words[0] == "s", words.dropFirst().map { word in
                    let pair = word.split(separator: ",").map { CGFloat(Double($0) ?? 0) }
                    return CGPoint(x: pair[0], y: pair[1])
                })
            }
        }
    }

    /// One letter where it's written, in heights of a capital from the text's top left.
    private struct Place { var letter: Character, glyph: Glyph?, marks: [Glyph], x: CGFloat, y: CGFloat, width: CGFloat }

    /// The text as it's written: capitals, their accents apart.
    static func written(_ text: String) -> String {
        text.replacingOccurrences(of: "œ", with: "oe").replacingOccurrences(of: "Œ", with: "OE").replacingOccurrences(of: "æ", with: "ae")
            .replacingOccurrences(of: "Æ", with: "AE").replacingOccurrences(of: "…", with: "...").uppercased(with: Locale(identifier: "en"))
    }

    private static func places(_ text: String) -> (list: [Place], size: CGSize) {
        var list: [Place] = [], x: CGFloat = 0, y: CGFloat = 0, widest: CGFloat = 0
        for letter in text {
            if letter.isNewline { widest = max(widest, x - gap); x = 0; y += pitch; list.append(Place(letter: letter, glyph: nil, marks: [], x: 0, y: y, width: 0)); continue }
            // A letter can be written as two (ß).
            for one in written(String(letter)) {
                if one.isWhitespace { list.append(Place(letter: " ", glyph: nil, marks: [], x: x, y: y, width: blank)); x += blank; continue }
                let bare = String(one).decomposedStringWithCompatibilityMapping.unicodeScalars
                let glyph = alphabet[one] ?? bare.first.flatMap { alphabet[Character($0)] }
                let marks = alphabet[one] == nil && glyph != nil ? bare.dropFirst().compactMap { accents[$0.value] } : []
                let width = glyph?.width ?? outline(one).width
                list.append(Place(letter: one, glyph: glyph, marks: marks, x: x, y: y, width: width))
                x += width + gap
            }
        }
        return (list, CGSize(width: max(widest, x - gap, 0.2), height: y + 1))
    }

    /// What the text takes, in heights of a capital.
    static func size(_ text: String) -> CGSize { places(text).size }
    static func lines(_ text: String) -> Int { text.count { $0.isNewline } + 1 }

    /// Where the caret stands after the first `count` letters: its top.
    static func caret(_ text: String, after count: Int) -> CGPoint {
        let before = places(String(text.prefix(count))).list
        guard let last = before.last else { return .zero }
        return CGPoint(x: last.letter.isNewline ? 0 : last.x + last.width + gap * 0.5, y: last.y)
    }

    /// The text's strokes in `box`, and the outlines of the signs the hand's alphabet lacks.
    static func ink(_ text: String, in box: CGRect, weight: CGFloat, seed: UInt32) -> (strokes: [BristleInk.Stroke], outlines: [CGPath]) {
        let k = box.height / (CGFloat(lines(text) - 1) * pitch + 1)
        var strokes: [BristleInk.Stroke] = [], outlines: [CGPath] = []
        for (index, place) in places(text).list.enumerated() where place.letter != " " && !place.letter.isNewline {
            let hand = Hand(seed: seed &+ UInt32(truncatingIfNeeded: index) &* 104_729, w: weight)
            // Its own lean, height and place on the line.
            let lean = hand.span(-0.045, 0.03), tall = hand.span(0.95, 1.04), drop = hand.span(-0.025, 0.025), skew = hand.span(-0.035, 0.05)
            func at(_ p: CGPoint) -> CGPoint {
                let x = p.x - place.width / 2, y = (p.y - 1) * tall
                let turned = CGPoint(x: x * cos(lean) - y * sin(lean) - y * skew, y: x * sin(lean) + y * cos(lean))
                return CGPoint(x: box.minX + (place.x + place.width / 2 + turned.x) * k, y: box.minY + (place.y + 1 + turned.y + drop) * k)
            }
            guard let glyph = place.glyph else {
                let path = CGMutablePath()
                let to = CGAffineTransform(a: k, b: 0, c: 0, d: k, tx: box.minX + place.x * k, ty: box.minY + place.y * k)
                path.addPath(outline(place.letter).path, transform: to)
                outlines.append(path)
                continue
            }
            for (smooth, points) in glyph.strokes + place.marks.flatMap({ mark in mark.strokes.map { ($0.smooth, $0.points.map { CGPoint(x: $0.x + glyph.width / 2, y: $0.y) }) } }) {
                let j: CGFloat = 0.016
                let way = points.map { at(CGPoint(x: $0.x + hand.span(-j, j), y: $0.y + hand.span(-j, j))) }
                strokes.append(hand.curve(smooth ? way : hand.corners(way), tremble: 0.35, land: 0.3, lift: 0.35))
            }
        }
        return (strokes, outlines)
    }

    /// A sign the alphabet lacks, from the system's own hand, a capital high.
    private static func outline(_ letter: Character) -> (path: CGPath, width: CGFloat) {
        let font = CTFontCreateWithName("BradleyHandITCTT-Bold" as CFString, 100, nil)
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: String(letter), attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font]))
        let k = 1 / max(CTFontGetCapHeight(font), 1), path = CGMutablePath()
        for run in CTLineGetGlyphRuns(line) as? [CTRun] ?? [] {
            let used = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName as String].map { $0 as! CTFont } ?? font
            var glyphs = [CGGlyph](repeating: 0, count: CTRunGetGlyphCount(run)), at = [CGPoint](repeating: .zero, count: glyphs.count)
            CTRunGetGlyphs(run, CFRange(), &glyphs); CTRunGetPositions(run, CFRange(), &at)
            for (glyph, p) in zip(glyphs, at) {
                if let shape = CTFontCreatePathForGlyph(used, glyph, nil) { path.addPath(shape, transform: CGAffineTransform(a: k, b: 0, c: 0, d: -k, tx: p.x * k, ty: 1)) }
            }
        }
        return (path, CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil)) * k)
    }

    // MARK: The alphabet

    private static let alphabet: [Character: Glyph] = {
        let bowl = "s .02,.03 .32,0 .52,.2 .42,.46 .07,.54", round = "s .36,0 .12,.14 .02,.5 .14,.88 .38,1 .62,.84 .69,.46 .56,.1 .33,.01"
        let list: [Character: String] = [
            "A": ".66|l 0,1 .33,0 .66,1|l .12,.67 .55,.65",
            "B": ".56|l .05,0 .05,1|s .02,.02 .3,0 .46,.14 .4,.36 .08,.47|s .08,.47 .38,.47 .55,.66 .46,.92 .2,1.01 .03,.99",
            "C": ".6|s .56,.16 .4,0 .18,.08 .03,.38 .07,.74 .28,.99 .58,.86",
            "D": ".62|l .05,0 .05,1|s 0,.02 .3,.02 .56,.22 .6,.52 .46,.86 .2,1 .02,.98",
            "E": ".5|l .48,.02 .05,.02 .05,.98 .5,.97|l .05,.48 .4,.46",
            "F": ".48|l .48,.01 .05,.03 .05,1|l .05,.48 .38,.46",
            "G": ".64|s .57,.16 .4,0 .18,.07 .03,.38 .07,.76 .3,1 .52,.92 .6,.72|l .36,.6 .61,.58 .6,1",
            "H": ".6|l .05,0 .05,1|l .56,0 .55,1|l .05,.5 .56,.47",
            "I": ".12|l .06,0 .06,1",
            "J": ".46|s .42,0 .42,.4 .4,.8 .24,1 .03,.86",
            "K": ".56|l .05,0 .05,1|l .52,0 .07,.55 .55,1",
            "L": ".46|l .05,0 .05,.98 .46,.96",
            "M": ".76|l .03,1 .1,0 .38,.62 .67,0 .74,1",
            "N": ".62|l .05,1 .06,0 .56,1 .57,0",
            "O": ".7|" + round,
            "P": ".54|l .05,0 .05,1|" + bowl,
            "Q": ".72|" + round + "|l .42,.72 .72,1.08",
            "R": ".56|l .05,0 .05,1|" + bowl + "|l .2,.53 .56,1",
            "S": ".52|s .48,.12 .3,0 .08,.1 .08,.34 .3,.5 .48,.66 .44,.9 .22,1 .02,.87",
            "T": ".58|l 0,.03 .58,.01|l .29,.03 .28,1",
            "U": ".6|s .04,0 .04,.4 .08,.82 .3,1 .5,.84 .56,.4 .56,0",
            "V": ".6|l 0,0 .29,1 .6,0",
            "W": ".84|l 0,0 .2,1 .42,.3 .63,1 .84,0",
            "X": ".58|l .02,0 .56,1|l .56,0 0,1",
            "Y": ".58|l 0,0 .29,.5 .58,0|l .29,.5 .28,1",
            "Z": ".56|l .03,.02 .54,.02 .02,.98 .56,.97",
            "0": ".56|s .3,0 .1,.14 .02,.5 .1,.87 .29,1 .48,.86 .55,.48 .47,.12 .27,.01",
            "1": ".22|l .01,.2 .18,0 .18,1",
            "2": ".54|s .04,.2 .22,0 .45,.08 .46,.32 .26,.64 .03,.98|l .03,.98 .54,.95",
            "3": ".5|s .04,.1 .26,0 .44,.14 .38,.38 .16,.46|s .16,.46 .42,.5 .48,.74 .32,.98 .02,.92",
            "4": ".58|l .4,1 .4,0 .01,.68 .58,.66",
            "5": ".52|l .46,.02 .1,.03 .07,.45|s .07,.45 .3,.38 .5,.6 .42,.9 .2,1 .02,.92",
            "6": ".52|s .42,.02 .18,.24 .04,.62 .12,.92 .32,1 .49,.8 .4,.56 .2,.54 .05,.72",
            "7": ".52|l .02,.03 .52,.02 .2,1",
            "8": ".52|s .44,.14 .26,0 .08,.12 .14,.36 .38,.54 .5,.78 .28,1 .04,.84 .12,.58 .38,.38 .46,.16",
            "9": ".5|s .46,.3 .28,.48 .07,.36 .08,.1 .28,0 .45,.14 .46,.3|l .46,.24 .36,1",
            "+": ".5|l 0,.55 .5,.53|l .25,.29 .25,.8",
            "-": ".36|l 0,.55 .36,.54", "–": ".5|l 0,.55 .5,.54", "—": ".7|l 0,.55 .7,.54", "_": ".6|l 0,1.06 .6,1.06",
            "=": ".42|l 0,.42 .42,.41|l 0,.68 .42,.67",
            "×": ".42|l .02,.36 .4,.8|l .4,.36 .02,.8",
            "/": ".42|l .42,-.05 0,1.06", "\\": ".42|l 0,-.05 .42,1.06", "|": ".12|l .06,-.05 .06,1.06",
            ".": ".1|l .04,.88 .07,1", ",": ".14|l .1,.92 .02,1.16", ":": ".1|l .04,.32 .07,.44|l .04,.84 .07,.96", ";": ".14|l .08,.38 .1,.43|l .1,.92 .02,1.16",
            "!": ".12|l .07,0 .05,.66|l .04,.88 .06,1",
            "?": ".44|s .02,.16 .2,0 .42,.12 .36,.38 .2,.54 .2,.7|l .19,.88 .21,1",
            "'": ".1|l .07,0 .04,.24", "’": ".1|l .07,0 .02,.24", "‘": ".1|l .02,0 .07,.24", "\"": ".24|l .06,0 .04,.24|l .2,0 .18,.24", "“": ".24|l .04,0 .06,.24|l .18,0 .2,.24", "”": ".24|l .08,0 .03,.24|l .22,0 .17,.24",
            "«": ".46|l .2,.36 .02,.58 .2,.8|l .42,.36 .24,.58 .42,.8", "»": ".46|l .02,.36 .2,.58 .02,.8|l .24,.36 .42,.58 .24,.8",
            "(": ".24|s .22,-.08 .05,.25 .05,.75 .22,1.08", ")": ".24|s .02,-.08 .19,.25 .19,.75 .02,1.08",
            "[": ".24|l .22,-.05 .04,-.05 .04,1.05 .22,1.05", "]": ".24|l .02,-.05 .2,-.05 .2,1.05 .02,1.05",
            "&": ".66|s .64,1 .4,.72 .14,.3 .14,.08 .3,0 .42,.14 .3,.38 .06,.62 .06,.88 .26,1 .5,.86 .62,.58",
            "%": ".66|l .58,0 .08,1|s .16,.02 .03,.14 .1,.32 .25,.24 .24,.06 .14,.02|s .52,.68 .4,.8 .46,.98 .61,.9 .61,.73 .51,.68",
            "#": ".62|l .24,.05 .12,.98|l .5,.03 .38,.96|l .02,.36 .62,.33|l 0,.68 .58,.65",
            "*": ".42|l .21,.05 .21,.55|l .02,.18 .4,.42|l .4,.18 .02,.42",
            "°": ".24|s .12,0 .02,.1 .08,.24 .2,.2 .2,.05 .1,0", "º": ".24|s .12,0 .02,.1 .08,.24 .2,.2 .2,.05 .1,0",
            "<": ".44|l .42,.28 .03,.55 .42,.82", ">": ".44|l .02,.28 .41,.55 .02,.82", "~": ".5|s 0,.6 .12,.47 .27,.55 .38,.62 .5,.48", "^": ".4|l .02,.3 .2,.02 .38,.3",
            "→": ".9|l 0,.55 .88,.53|l .6,.3 .89,.53 .62,.8", "←": ".9|l .9,.55 .02,.53|l .3,.3 .01,.53 .28,.8",
            "↑": ".5|l .25,1 .25,.04|l .03,.32 .25,.03 .47,.32", "↓": ".5|l .25,0 .25,.96|l .03,.68 .25,.97 .47,.68",
            "✓": ".6|l .02,.6 .2,.95 .58,.08", "√": ".6|l .02,.6 .2,.95 .58,.08",
            "€": ".62|s .58,.16 .42,0 .2,.1 .1,.45 .18,.86 .38,1 .6,.88|l 0,.4 .42,.38|l 0,.6 .4,.58",
            "$": ".52|s .48,.16 .3,.04 .08,.13 .08,.36 .3,.5 .48,.66 .44,.88 .22,.97 .02,.85|l .27,-.1 .25,1.1",
            "£": ".54|s .48,.14 .32,0 .18,.12 .18,.5 .14,.84 .02,.98|l .02,.98 .52,.95|l .02,.52 .38,.5",
            "@": ".86|s .56,.36 .38,.32 .26,.5 .32,.7 .48,.68 .58,.36|s .58,.36 .58,.66 .72,.7 .84,.44 .7,.1 .42,.0 .12,.18 .02,.54 .16,.88 .44,1 .7,.92",
            "⁄": ".42|l .42,-.05 0,1.06",
        ]
        return list.mapValues { Glyph($0) }
    }()

    /// The accents, over (or under) the middle of their letter.
    private static let accents: [UInt32: Glyph] = [
        0x300: "0|l -.12,-.34 .06,-.14", 0x301: "0|l .13,-.34 -.05,-.14", 0x302: "0|l -.16,-.14 0,-.34 .16,-.14", 0x303: "0|s -.2,-.16 -.08,-.28 .07,-.19 .2,-.3",
        0x308: "0|l -.15,-.25 -.12,-.2|l .12,-.25 .15,-.2", 0x30A: "0|s 0,-.36 -.1,-.26 -.02,-.13 .1,-.22 .02,-.36", 0x30C: "0|l -.16,-.34 0,-.14 .16,-.34",
        0x304: "0|l -.17,-.22 .17,-.23", 0x327: "0|s .02,1 .1,1.12 -.02,1.24 -.12,1.2",
    ].mapValues { Glyph($0) }
}
