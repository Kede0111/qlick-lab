// Qlick Lab — GPL-3.0-only.
import CoreGraphics
import Foundation

/// The sheet of paper in the bath: a Roll's whole contact sheet, every strip in sight whatever the room, and the
/// strips printed on it, ready to come up.
struct DarkroomSheet {
    let layout: ContactSheetLayout
    /// The paper, a band under its last strip to write on.
    let size: CGSize
    /// How it's seen in the room, and its size there.
    let scale: CGFloat, shown: CGSize
    /// The strips with their edge print, their windows still white; nil until it's drawn.
    var strips: CGImage?

    static let margin: CGFloat = 22, foot: CGFloat = 26
    static let white: CGFloat = 0.965

    /// The largest frames with which `count` of them fit in `room`; six to a strip when that's nearly as large as any.
    /// Nil when their numbers and perforations leave no room for the pictures.
    static func fit(_ count: Int, in room: CGSize) -> ContactSheetLayout? {
        func layout(_ columns: Int, _ width: CGFloat) -> ContactSheetLayout {
            ContactSheetLayout(style: .classic, count: max(count, 1), width: width, frameWidth: 100, showsNames: false, columns: columns, margin: margin)
        }
        func fits(_ layout: ContactSheetLayout) -> Bool { layout.height + foot <= room.height }
        func size(_ layout: ContactSheetLayout) -> CGFloat { layout.frame.width * (layout.columns == 6 ? 1.3 : 1) }
        var best: ContactSheetLayout?
        for columns in 1...min(max(count, 1), 60) {
            // The widest paper whose height still fits.
            var low = 2 * margin + 20 * CGFloat(columns), high = room.width.rounded(.down)
            guard low <= high, fits(layout(columns, low)) else { continue }
            if !fits(layout(columns, high)) {
                for _ in 0..<18 {
                    let middle = (low + high) / 2
                    if fits(layout(columns, middle)) { low = middle } else { high = middle }
                }
                high = low
            }
            let made = layout(columns, high)
            if best.map({ size(made) > size($0) }) ?? true { best = made }
        }
        return best
    }

    init(count: Int, room: CGSize) {
        var scale: CGFloat = 1, found = Self.fit(count, in: room)
        // Hundreds of frames, or a very small room: a larger sheet, seen from further away.
        while found == nil, scale > 0.02 {
            scale /= 1.4
            found = Self.fit(count, in: CGSize(width: max(room.width, 100) / scale, height: max(room.height, 100) / scale))
        }
        layout = found ?? ContactSheetLayout(style: .classic, count: max(count, 1), width: 1000, frameWidth: 100, showsNames: false, columns: 6, margin: Self.margin)
        self.scale = scale
        size = CGSize(width: layout.width, height: layout.height + Self.foot)
        shown = CGSize(width: size.width * scale, height: size.height * scale)
    }

    /// Prints the strips, at twice the size for a sharp screen.
    mutating func print(film: String, ink: EdgeInk) {
        let scale = min(2, 9000 / max(size.width, size.height))
        guard let context = CGContext(data: nil, width: Int(size.width * scale), height: Int(size.height * scale), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        context.translateBy(x: 0, y: size.height * scale)
        context.scaleBy(x: scale, y: -scale)
        var palette = SheetPalette.paper
        palette.blank = CGColor(gray: Self.white, alpha: 1)
        var renderer = ContactSheetRenderer(layout: layout, palette: palette, edgeLabel: film)
        renderer.edgeInk = ink
        for row in 0..<layout.rows { renderer.drawStrip(context, row: row) }
        for index in 0..<layout.count { renderer.drawFrame(context, index: index, SheetFrameContent(name: "", number: "\(index + 1)")) }
        strips = context.makeImage()
    }
}
