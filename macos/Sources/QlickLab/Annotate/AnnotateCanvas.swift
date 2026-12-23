// Qlick Lab — GPL-3.0-only.
import AppKit
import Observation

/// The strips on a light table, looked at from as far or as close as the hand needs, and drawn on.
///
/// The film and its frames are the contact sheet's, drawn by the same renderer in the sheet's own units; the view only
/// moves over them. What's under the hand (the line being drawn, an element being sized, the selection) lies on a
/// sheet of glass over it (`AnnotateGlass`), so following the mouse never redraws the photographs.
@MainActor final class AnnotateCanvas: NSView {
    let model: EditorModel
    let lab: LabState
    private var desk: AnnotateDesk { lab.annotateDesk }

    private(set) var files: [PhotoFile] = []
    private var numbers: [URL: String] = [:]
    private(set) var layout = ContactSheetLayout(style: .classic, count: 0, width: 1, frameWidth: 168)
    private var options = SheetOptions()
    private var choices = AnnotateOptions()
    /// What's drawn on each frame shown.
    private var marks: [[SheetMark]] = []
    private var tracking = 0
    fileprivate let glass = AnnotateGlass()

    // Where the view is over the sheet: a point of the sheet is at `offset` + point × `scale`.
    private(set) var scale: CGFloat = 1
    private(set) var offset = CGPoint.zero
    /// The whole sheet is shown, and stays so when the window changes size.
    private var home = true
    private var flight: (from: (CGFloat, CGPoint), to: (CGFloat, CGPoint), start: CFTimeInterval)?
    private var timer: Timer?
    /// Room for the tools at the foot, and air round the sheet.
    static let insets = NSEdgeInsets(top: 18, left: 18, bottom: 104, right: 18)

    // The pictures: thumbnails, and the large previews of the frames seen from close.
    private var thumbnails: [URL: (image: CGImage, size: PhotoThumbnails.Size, edited: EditedThumbnail?)] = [:]
    private var previews: [URL: (image: CGImage, edited: EditedThumbnail?)] = [:]
    private var asked: [URL: (size: PhotoThumbnails.Size, edited: EditedThumbnail?)] = [:]
    private var previewAsked: Set<URL> = []
    private var onScreen: Set<URL> = []

    init(model: EditorModel) {
        self.model = model
        lab = model.lab
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = true
        setAccessibilityLabel("Annotate")
        glass.canvas = self
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var isOpaque: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: Following the model

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tracking += 1
        guard window != nil else {
            for file in files where onScreen.contains(file.url) { model.thumbnailShown(file, false) }
            onScreen = []
            timer?.invalidate(); timer = nil
            return
        }
        track(tracking)
    }

    override func viewDidUnhide() { super.viewDidUnhide(); loadVisible() }

    private func track(_ token: Int) {
        guard token == tracking, window != nil else { return }
        withObservationTracking { sync() } onChange: { [weak self] in
            Task { @MainActor in self?.track(token) }
        }
    }

    private func sync() {
        let shown = lab.frames, optionsNow = lab.sheet
        if shown != files || numbers.isEmpty { numbers = ContactSheetView.numbers(model.library) }
        let relaid = shown != files || layout.count != shown.count || optionsNow.runsDown != options.runsDown
            || optionsNow.filmDesign != options.filmDesign || optionsNow.fileNames != options.fileNames
        files = shown
        options = optionsNow
        choices = desk.options
        if relaid {
            cancel()
            layout = Self.layout(count: files.count, options: options, view: area.size)
            if home || layout.count == 0 { goHome() } else { clamp() }
        }
        let drawings = lab.projects.annotations
        marks = drawings.isEmpty ? Array(repeating: [], count: files.count) : files.map { lab.projects.annotations(on: $0.url) }
        let standing = Set(marks.joined().map(\.id))
        if !desk.selected.isSubset(of: standing) { DispatchQueue.main.async { [weak self] in self?.desk.selected.formIntersection(standing) } }
        _ = desk.tool
        _ = desk.selected
        _ = desk.sizing
        _ = model.thumbnailVersions
        _ = model.thumbnailStamp
        _ = model.library.looks
        _ = model.aspects.ratios
        if choices.showsFlags { for file in files { _ = model.library.summary(for: file.url).flag } }
        if let url = desk.asked, let index = files.firstIndex(where: { $0.url == url }), bounds.width > 50 {
            desk.asked = nil
            fly(to: index, animated: false)
        }
        redraw()
        loadVisible()
        setCursor()
    }

    /// The strips at a size of their own, whatever the window's: six frames to a strip, as film is cut, lying one
    /// under the other or hanging side by side.
    static func layout(count: Int, options: SheetOptions, view: CGSize) -> ContactSheetLayout {
        let frame: CGFloat = 240, margin: CGFloat = 40
        func make(width: CGFloat, across: Int?) -> ContactSheetLayout {
            ContactSheetLayout(style: .classic, count: count, width: width, frameWidth: frame, showsNames: options.showNames, columns: 6, margin: margin,
                               namesUnder: options.fileNames == .under, runsDown: options.runsDown,
                               length: options.runsDown ? frame * 6.6 : nil, across: across, design: options.filmDesign)
        }
        guard options.runsDown else { return make(width: frame * 6.5 + 2 * margin, across: nil) }
        let strips = max((count + 5) / 6, 1)
        // As many strips side by side as keep the sheet near the window's own proportions.
        let one = make(width: 4000, across: 1), wide = max(view.width / max(view.height, 1), 1)
        var across = strips
        while across > 6, CGFloat(across) * (one.stripHeight + one.gap) / (CGFloat((strips + across - 1) / across) * one.rowPitch) > wide * 1.15 { across -= 1 }
        let probe = make(width: 4000, across: across)
        return make(width: probe.stripLength + 2 * margin, across: across)
    }

    private func redraw() { needsDisplay = true; glass.needsDisplay = true }

    // MARK: Moving over the sheet

    /// The view less the room kept round the sheet.
    private var area: CGRect {
        let i = Self.insets
        return CGRect(x: i.left, y: i.top, width: max(bounds.width - i.left - i.right, 50), height: max(bounds.height - i.top - i.bottom, 50))
    }

    private var whole: CGFloat { min(area.width / layout.width, area.height / max(layout.height, 1)) }
    /// The sheet as it opens: whole, or as wide as the view when it's a long roll whose frames would be too small to tell.
    private var homeScale: CGFloat { min(max(whole, 110 / layout.long), max(area.width / layout.width, whole)) }
    private var scales: ClosedRange<CGFloat> { whole * 0.9...max(bounds.width / layout.long * 5, whole * 2) }

    private func goHome() {
        home = true
        flight = nil
        scale = homeScale
        offset = CGPoint(x: area.midX - layout.width * scale / 2, y: area.minY)
        clamp()
    }

    private func clamp() {
        (scale, offset) = clamped(scale, offset)
        desk.zoomed = layout.count > 0 && layout.long * scale > min(area.width, area.height) * 0.6
    }

    private func clamped(_ scale: CGFloat, _ offset: CGPoint) -> (CGFloat, CGPoint) {
        let scale = min(max(scale, scales.lowerBound), scales.upperBound)
        func axis(_ at: CGFloat, _ size: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            // Smaller than the view, it lies in the middle; larger, its edge can come well into the view, to draw near it.
            if size <= high - low { return (low + high - size) / 2 }
            let slack = scale > homeScale * 1.05 ? (high - low) * 0.35 : 0
            return min(max(at, high - size - slack), low + slack)
        }
        return (scale, CGPoint(x: axis(offset.x, layout.width * scale, area.minX, area.maxX), y: axis(offset.y, layout.height * scale, area.minY, area.maxY)))
    }

    private func moved() { clamp(); redraw(); loadVisible() }

    func zoom(by factor: CGFloat, about point: CGPoint) {
        flight = nil
        let next = min(max(scale * factor, scales.lowerBound), scales.upperBound), k = next / scale
        guard k != 1 else { return }
        home = false
        offset = CGPoint(x: point.x - (point.x - offset.x) * k, y: point.y - (point.y - offset.y) * k)
        scale = next
        moved()
        setCursor()
    }

    func pan(_ dx: CGFloat, _ dy: CGFloat) {
        flight = nil
        offset.x += dx; offset.y += dy
        home = false
        moved()
    }

    /// Close on a frame, filling the view with it.
    func fly(to index: Int, animated: Bool = true) {
        guard index >= 0, index < layout.count else { return }
        let rect = picture(index).rect.insetBy(dx: -layout.long * 0.035, dy: -layout.long * 0.035)
        let next = min(area.width / rect.width, area.height / rect.height)
        home = false
        model.click(files[index].url)
        go(next, CGPoint(x: area.midX - rect.midX * next, y: area.midY - rect.midY * next), animated: animated)
    }

    /// Back to the whole sheet.
    func flyHome() {
        let before = (scale, offset)
        goHome()
        let to = (scale, offset)
        (scale, offset) = before
        go(to.0, to.1, animated: true)
        home = true
    }

    private func go(_ nextScale: CGFloat, _ nextOffset: CGPoint, animated: Bool) {
        let to = clamped(nextScale, nextOffset)
        guard animated, window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            (scale, offset) = to
            moved(); setCursor()
            return
        }
        flight = ((scale, offset), to, CACurrentMediaTime())
        run()
    }

    /// The frame seen from close: the one nearest the middle of the view.
    var near: Int? {
        guard desk.zoomed, layout.count > 0 else { return nil }
        return frame(at: sheet(CGPoint(x: area.midX, y: area.midY)))
    }

    func toggleZoom(at point: CGPoint) {
        if desk.zoomed { return flyHome() }
        if let index = frame(at: sheet(point)) { fly(to: index) }
    }

    private func step(_ by: Int) {
        guard let near, layout.count > 0 else { return }
        let next = min(max(near + by, 0), layout.count - 1)
        if next != near { fly(to: next) }
    }

    override func setFrameSize(_ newSize: NSSize) {
        let old = bounds.size
        super.setFrameSize(newSize)
        guard old != newSize else { return }
        if options.runsDown { layout = Self.layout(count: files.count, options: options, view: area.size) }
        if home { goHome() } else { clamp() }
        if desk.asked != nil { sync() }
        redraw()
        loadVisible()
    }

    // MARK: Places

    func sheet(_ point: CGPoint) -> CGPoint { CGPoint(x: (point.x - offset.x) / scale, y: (point.y - offset.y) / scale) }
    fileprivate func view(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x * scale + offset.x, y: point.y * scale + offset.y) }
    fileprivate var toView: CGAffineTransform { CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: offset.x, ty: offset.y) }

    /// Where a frame's picture lies on the sheet.
    func picture(_ index: Int) -> (rect: CGRect, turned: Bool) {
        let url = files[index].url
        let aspect = thumbnails[url].map { CGFloat($0.image.width) / CGFloat(max($0.image.height, 1)) } ?? model.aspects.ratio(of: url)
        return ContactSheetLayout.fit(aspect: aspect, in: layout.picture(index), sideways: options.sidewaysVerticals)
    }

    /// From a frame's own space to the sheet.
    fileprivate func place(_ index: Int) -> CGAffineTransform {
        let (rect, turned) = picture(index)
        return SheetMarkDrawing.place(rect, turned: turned)
    }

    /// The nib is the film's: as broad on an upright frame, whose picture is smaller on the strip, as on the others.
    private func nib(_ index: Int) -> CGFloat {
        let rect = picture(index).rect
        return layout.long / max(rect.width, rect.height, 1)
    }

    /// The film's width and a whole strip of it, in the strip's unit (a frame's long side).
    private var filmWidth: CGFloat { min(layout.fullStrip.width, layout.fullStrip.height) / layout.long }
    /// The longest anything drawn between two points can be, on the sheet: a whole strip.
    private var longest: CGFloat { max(layout.fullStrip.width, layout.fullStrip.height) }

    /// The element a click at a point of the sheet lays at the size held: its frame and its two points, in the
    /// photograph's space.
    private func placed(_ kind: SheetMark.Kind, at point: CGPoint) -> (frame: Int, points: [CGPoint])? {
        guard let frame = frame(at: point) else { return nil }
        let (rect, turned) = picture(frame), long = max(rect.width, rect.height), k = nib(frame)
        func upright(_ size: CGSize) -> CGSize { turned ? CGSize(width: size.height, height: size.width) : size }
        let picture = upright(rect.size), strip = upright(layout.fullStrip)
        let p = point.applying(place(frame).inverted())
        // At the strip's scale, so an element is as large on an upright frame as on the others.
        let points = AnnotateDesk.placed(kind, at: kind == .frame ? .zero : CGPoint(x: p.x / k, y: p.y / k),
                                         half: CGSize(width: picture.width / long / 2 / k, height: picture.height / long / 2 / k),
                                         strip: CGSize(width: strip.width / layout.long, height: strip.height / layout.long), size: desk.options.scale)
        return (frame, points.map { CGPoint(x: $0.x * k, y: $0.y * k) })
    }

    /// The frame a point of the sheet is on, or the nearest.
    func frame(at point: CGPoint) -> Int? {
        if let index = layout.index(at: point) { return index }
        func away(_ index: Int) -> CGFloat {
            let rect = layout.picture(index)
            return hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
        }
        return (0..<min(layout.count, files.count)).min { away($0) < away($1) }
    }

    /// Where a fraction of a frame's picture (from its top left, as it lies) is in the window, for the lab's automation.
    func windowPoint(frame index: Int, _ u: CGFloat, _ v: CGFloat) -> CGPoint? {
        guard index >= 0, index < min(layout.count, files.count) else { return nil }
        let rect = picture(index).rect
        return convert(view(CGPoint(x: rect.minX + rect.width * u, y: rect.minY + rect.height * v)), to: nil)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        var renderer = ContactSheetRenderer(layout: layout, palette: .of(choices.lightTable ? .lightTable : .dark, design: options.filmDesign),
                                            sidewaysVerticals: options.sidewaysVerticals, edgeLabel: lab.current?.roll.film ?? "")
        renderer.edgeInk = EdgeInk.of(film: renderer.edgeLabel, stocks: model.stocks)
        renderer.drawSheet(context, in: dirtyRect)
        guard layout.count > 0, !files.isEmpty else { return }
        context.saveGState()
        context.concatenate(toView)
        let clip = CGRect(x: (dirtyRect.minX - offset.x) / scale, y: (dirtyRect.minY - offset.y) / scale, width: dirtyRect.width / scale, height: dirtyRect.height / scale)
        var contents: [(Int, SheetFrameContent)] = []
        for row in layout.rows(in: clip.insetBy(dx: 0, dy: -layout.long * 0.3)) where layout.strip(row).insetBy(dx: -layout.gap, dy: -layout.gap).intersects(clip) {
            renderer.drawStrip(context, row: row)
            for index in layout.frames(inRow: row) where index < files.count && layout.cell(index).intersects(clip) {
                let file = files[index], summary = model.library.summary(for: file.url)
                let content = SheetFrameContent(name: file.name, number: numbers[file.url] ?? "", image: image(index), flag: choices.showsFlags ? summary.flag : nil,
                                                rating: choices.showsFlags ? summary.rating : 0)
                renderer.drawFrame(context, index: index, content)
                contents.append((index, content))
            }
        }
        for (index, content) in contents { renderer.drawMark(context, index: index, content) }
        for index in marks.indices where !marks[index].isEmpty && index < files.count {
            SheetMarkDrawing.draw(marks[index].filter { !glass.holds($0.id) }, at: place(index), scale: scale, clip: clip, in: context)
        }
        context.restoreGState()
    }

    /// The best picture held for a frame: its preview when it's seen from close, else its thumbnail.
    private func image(_ index: Int) -> CGImage? {
        let url = files[index].url
        if pixels > 700, let preview = previews[url] { return preview.image }
        return thumbnails[url]?.image
    }

    /// A frame's long side on the screen, in pixels.
    private var pixels: CGFloat { layout.long * scale * (window?.backingScaleFactor ?? 2) }

    /// Reads the pictures in view at the size they're seen: thumbnails, then the large previews from close.
    private func loadVisible() {
        guard window != nil, !files.isEmpty, bounds.width > 1 else { return }
        let from = sheet(.zero), clip = CGRect(x: from.x, y: from.y, width: bounds.width / scale, height: bounds.height / scale)
        let seen = layout.indices(in: clip).filter { $0 < files.count }
        let urls = Set(seen.map { files[$0].url })
        for file in files where urls.contains(file.url) != onScreen.contains(file.url) { model.thumbnailShown(file, urls.contains(file.url)) }
        onScreen = urls
        let size: PhotoThumbnails.Size = pixels <= 400 ? .medium : .large
        for index in seen {
            let file = files[index], url = file.url, edited = model.editedThumbnail(for: url)
            if edited == nil, !model.showsOriginals, !model.library.summariesLoaded, thumbnails[url] != nil { continue }
            let held = thumbnails[url].map { $0.edited == edited && $0.size.rawValue >= size.rawValue } ?? false
            guard !held, asked[url].map({ $0.edited != edited || $0.size != size }) ?? true else { continue }
            asked[url] = (size, edited)
            Task { [weak self] in
                let image = await Task.detached(priority: .userInitiated) {
                    await PhotoThumbnails.shared.image(for: file, size: size, look: edited?.look, edited: edited?.store).map(Self.decoded)
                }.value
                guard let self, let wanted = self.asked[url], wanted.size == size, wanted.edited == edited else { return }
                self.asked[url] = nil
                guard let image else { return }
                self.thumbnails[url] = (image, size, edited)
                self.model.aspects.note(url, image: image)
                self.redraw()
            }
        }
        guard pixels > 800, seen.count <= 6 else { return }
        for index in seen {
            let url = files[index].url, edited = model.editedThumbnail(for: url)
            guard previews[url].map({ $0.edited != edited }) ?? true, !previewAsked.contains(url), !model.showsOriginals else { continue }
            previewAsked.insert(url)
            Task { [weak self, model, lab] in
                var image = await model.keptPreview(url)
                if image == nil {
                    // Passing over frames asks for none of them.
                    try? await Task.sleep(for: .milliseconds(250))
                    guard let self, self.near.map({ self.files[$0].url == url }) == true else { self?.previewAsked.remove(url); return }
                    await lab.previewBuilder.ensure(url)
                    image = await model.keptPreview(url)
                }
                let ready = image
                let decoded = await Task.detached(priority: .userInitiated) { ready.map(Self.decoded) }.value
                guard let self else { return }
                self.previewAsked.remove(url)
                guard let decoded else { return }
                if self.previews.count > 7 { for old in self.previews.keys where !self.onScreen.contains(old) { self.previews[old] = nil } }
                self.previews[url] = (decoded, edited)
                self.redraw()
            }
        }
    }

    /// How many of the frames in view have their picture, for the automation's `state`.
    var picturesInView: (held: Int, shown: Int, large: Int) {
        (onScreen.count { thumbnails[$0] != nil }, onScreen.count, onScreen.count { previews[$0] != nil })
    }

    /// Read and in the screen's colours once, off the main thread, rather than at every drawing.
    nonisolated private static func decoded(_ image: CGImage) -> CGImage {
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.displayP3)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return image }
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage() ?? image
    }

    // MARK: Time

    private func run() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = CACurrentMediaTime()
        if let flight {
            let t = min((now - flight.start) / 0.32, 1), e = CGFloat(t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2)
            // The scale by equal shares, so the approach is as steady far as near; the middle of the view follows it.
            let s = flight.from.0 * pow(flight.to.0 / flight.from.0, e)
            let k = abs(flight.to.0 - flight.from.0) < 1e-6 ? e : (s - flight.from.0) / (flight.to.0 - flight.from.0)
            func centre(_ at: (CGFloat, CGPoint)) -> CGPoint { CGPoint(x: (area.midX - at.1.x) / at.0, y: (area.midY - at.1.y) / at.0) }
            let a = centre(flight.from), b = centre(flight.to), w = abs(flight.to.0 - flight.from.0) < 1e-6 ? k : k * flight.to.0 / s
            let c = CGPoint(x: a.x + (b.x - a.x) * w, y: a.y + (b.y - a.y) * w)
            scale = s
            offset = CGPoint(x: area.midX - c.x * s, y: area.midY - c.y * s)
            if t >= 1 { (scale, offset) = flight.to; self.flight = nil; moved(); setCursor() } else { redraw() }
        }
        if !glass.drawing.isEmpty {
            let done = glass.drawing.filter { now - $0.start >= $0.duration }
            glass.drawing.removeAll { now - $0.start >= $0.duration }
            if !done.isEmpty { needsDisplay = true }
            glass.needsDisplay = true
        }
        if flight == nil, glass.drawing.isEmpty { timer?.invalidate(); timer = nil }
    }

    /// Nothing is moving any more, for the automation's `state`.
    var still: Bool { flight == nil && glass.drawing.isEmpty }

    // MARK: The hand

    private enum Gesture {
        case none
        case pan(last: CGPoint, start: CGPoint, moved: Bool)
        /// A line drawn along the hand's way, on a frame.
        case line(frame: Int, last: CGPoint, time: TimeInterval, press: CGFloat)
        /// An element from the press to the pointer; laid at its own size if the hand never moves.
        case element(start: CGPoint, mark: SheetMark, moved: Bool)
        case move(start: CGPoint, moved: Bool)
        /// A handle of the drawing selected, dragged.
        case handle(frame: Int, before: SheetMark, handle: Int)
        case erase
        /// The size changed by hand (⌃⌥-drag), from where it was pressed.
        case size(start: CGPoint, scale: Double)
    }
    private var gesture = Gesture.none
    private var spaceDown = false, spaceUsed = false
    private var pointer = CGPoint.zero
    /// The pointer is over the sheet, and hasn't just laid something there.
    private var hovering = false

    /// The drawings selected, each with its frame.
    fileprivate var selection: [(frame: Int, mark: SheetMark)] {
        guard !desk.selected.isEmpty else { return [] }
        return marks.indices.flatMap { index in marks[index].filter { desk.selected.contains($0.id) }.map { (index, $0) } }
    }

    /// The drawing under a point of the view, the last drawn first.
    private func hit(_ point: CGPoint, reach: CGFloat = 6) -> (frame: Int, mark: SheetMark)? {
        for index in marks.indices.reversed() where !marks[index].isEmpty && index < files.count {
            let place = place(index), long = hypot(place.a, place.b) * scale
            let p = sheet(point).applying(place.inverted())
            for mark in marks[index].reversed() where SheetMarkDrawing.ink(mark).bounds.insetBy(dx: -reach / long, dy: -reach / long).contains(p) {
                if SheetMarkDrawing.distance(mark, to: p) * long <= reach { return (index, mark) }
            }
        }
        return nil
    }

    /// The handles of a drawing, in the view: the ends of an arrow or a line, else the corners round it.
    fileprivate func handles(_ frame: Int, _ mark: SheetMark) -> [CGPoint] {
        let place = place(frame)
        if mark.kind.directed { return mark.points.map { view($0.applying(place)) } }
        let r = box(mark)
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { view($0.applying(place)) }
    }

    private func box(_ mark: SheetMark) -> CGRect {
        guard !mark.kind.freehand, mark.points.count == 2 else { return SheetMarkDrawing.ink(mark).bounds }
        let a = mark.points[0], b = mark.points[1]
        return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        flight = nil
        guard !files.isEmpty, layout.count > 0 else { return }
        if desk.tool.kind != nil, event.modifierFlags.contains([.control, .option]) { gesture = .size(start: point, scale: desk.options.scale); return redraw() }
        if spaceDown { spaceUsed = true; gesture = .pan(last: point, start: point, moved: true); NSCursor.closedHand.set(); return }
        switch desk.tool {
        case .pointer:
            if selection.count == 1, let one = selection.first,
               let handle = handles(one.frame, one.mark).firstIndex(where: { hypot($0.x - point.x, $0.y - point.y) < 9 }) {
                gesture = .handle(frame: one.frame, before: one.mark, handle: handle)
                glass.lifted = [(one.frame, one.mark)]
                return redraw()
            }
            if let hit = hit(point) {
                if event.modifierFlags.contains(.shift) {
                    if desk.selected.contains(hit.mark.id) { desk.selected.remove(hit.mark.id) } else { desk.selected.insert(hit.mark.id) }
                } else if !desk.selected.contains(hit.mark.id) { desk.selected = [hit.mark.id] }
                gesture = .move(start: point, moved: false)
                return redraw()
            }
            if event.clickCount == 2 { gesture = .none; return toggleZoom(at: point) }
            gesture = .pan(last: point, start: point, moved: false)
        case .eraser:
            gesture = .erase
            erase(point)
        case .draw(let kind) where kind.freehand:
            guard let frame = frame(at: sheet(point)) else { return }
            var mark = desk.mark(kind, [sheet(point).applying(place(frame).inverted())], film: filmWidth)
            mark.weight *= nib(frame)
            let press = pressure(event, speed: 0)
            mark.pressure = [press]
            glass.lifted = [(frame, mark)]
            gesture = .line(frame: frame, last: point, time: event.timestamp, press: press)
            glass.needsDisplay = true
        case .draw(let kind):
            gesture = .element(start: point, mark: desk.mark(kind, [], film: filmWidth), moved: false)
            glass.needsDisplay = true
        }
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        switch gesture {
        case .none: break
        case .pan(let last, let start, let moved):
            let moves = moved || hypot(point.x - start.x, point.y - start.y) > 4
            if moves { pan(point.x - last.x, point.y - last.y); NSCursor.closedHand.set() }
            gesture = .pan(last: moves ? point : last, start: start, moved: moves)
        case .line(let frame, let last, let time, let press):
            guard var mark = glass.lifted.first?.mark else { return }
            // The hand's tremor is taken in: the line follows the pointer a little behind, and never by less than a point.
            let next = CGPoint(x: last.x + (point.x - last.x) * 0.62, y: last.y + (point.y - last.y) * 0.62)
            let far = hypot(next.x - last.x, next.y - last.y)
            guard far > 1.4 else { return }
            let speed = far / CGFloat(max(event.timestamp - time, 0.002))
            let pressed = press + (pressure(event, speed: speed) - press) * 0.25
            mark.points.append(sheet(next).applying(place(frame).inverted()))
            mark.pressure.append(pressed)
            glass.lifted = [(frame, mark)]
            gesture = .line(frame: frame, last: next, time: event.timestamp, press: pressed)
            glass.needsDisplay = true
        case .element(let start, var mark, let moved):
            guard moved || hypot(point.x - start.x, point.y - start.y) > 5 else { return }
            guard let placed = element(mark, from: start, to: point, modifiers: event.modifierFlags) else { return }
            mark = placed.mark
            glass.lifted = [placed]
            gesture = .element(start: start, mark: mark, moved: true)
            glass.needsDisplay = true
        case .move(let start, let moved):
            guard moved || hypot(point.x - start.x, point.y - start.y) > 3 else { return }
            let from = sheet(start), to = sheet(point)
            glass.lifted = selection.map { frame, mark in
                let back = place(frame).inverted(), a = from.applying(back), b = to.applying(back)
                return (frame, mark.applying(CGAffineTransform(translationX: b.x - a.x, y: b.y - a.y)))
            }
            if !moved { needsDisplay = true }
            gesture = .move(start: start, moved: true)
            glass.needsDisplay = true
        case .handle(let frame, let before, let handle):
            let p = sheet(point).applying(place(frame).inverted())
            glass.lifted = [(frame, Self.resized(before, box: box(before), handle: handle, to: p, square: event.modifierFlags.contains(.shift),
                                                   most: longest / layout.long * nib(frame)))]
            glass.needsDisplay = true
        case .erase: erase(point)
        case .size(let start, let scale):
            pointer = start
            desk.options.scale = scale + Double(point.x - start.x) / 320
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let ended = gesture, lifted = glass.lifted
        gesture = .none
        glass.lifted = []
        hovering = false
        defer { redraw(); setCursor() }
        switch ended {
        case .none, .size: break
        case .pan(_, _, let moved):
            guard !moved else { return }
            desk.selected = []
            if let index = layout.index(at: sheet(point)), index < files.count { model.click(files[index].url) }
        case .line(let frame, _, _, let press):
            guard var mark = lifted.first?.mark else { return }
            // The line ends where the hand lifted.
            if mark.points.count > 1 { mark.points.append(sheet(point).applying(place(frame).inverted())); mark.pressure.append(press) }
            add(mark, to: frame, name: mark.kind == .brush ? "Brush Stroke" : "Pencil Line")
        case .element(let start, var mark, let moved):
            if moved {
                guard let one = lifted.first, one.mark.points.count == 2 else { return }
                add(one.mark, to: one.frame, name: mark.kind.title)
            } else {
                guard let placed = placed(mark.kind, at: sheet(start)) else { return }
                mark.points = placed.points
                mark.weight *= nib(placed.frame)
                add(mark, to: placed.frame, name: mark.kind.title, drawn: true)
            }
        case .move(_, let moved): if moved { put(lifted, name: "Move Annotation") }
        case .handle: put(lifted, name: "Resize Annotation")
        case .erase:
            let gone = glass.erased
            glass.erased = []
            remove(gone, name: "Erase")
        }
    }

    /// Lets go of what's under way, leaving the sheet as it was.
    private func cancel() {
        gesture = .none
        glass.lifted = []; glass.erased = []
    }

    /// The element between two points of the view, in the space of the frame it points at or lies on.
    private func element(_ mark: SheetMark, from start: CGPoint, to end: CGPoint, modifiers: NSEvent.ModifierFlags) -> (frame: Int, mark: SheetMark)? {
        var end = end
        if modifiers.contains(.shift) {
            let dx = end.x - start.x, dy = end.y - start.y
            if mark.kind.directed {
                let turn = (atan2(dy, dx) / (.pi / 12)).rounded() * (.pi / 12), far = hypot(dx, dy)
                end = CGPoint(x: start.x + cos(turn) * far, y: start.y + sin(turn) * far)
            } else {
                let side = max(abs(dx), abs(dy))
                end = CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
            }
        }
        // Never longer than a whole strip of film.
        let most = longest * scale, dx = end.x - start.x, dy = end.y - start.y
        if mark.kind.directed {
            let k = min(most / max(hypot(dx, dy), 1e-6), 1)
            end = CGPoint(x: start.x + dx * k, y: start.y + dy * k)
        } else {
            end = CGPoint(x: start.x + min(max(dx, -most), most), y: start.y + min(max(dy, -most), most))
        }
        let anchor = mark.kind == .arrow ? end : CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
        guard let frame = frame(at: sheet(anchor)) else { return nil }
        let back = place(frame).inverted()
        var mark = mark
        mark.points = [sheet(start).applying(back), sheet(end).applying(back)]
        // A small element keeps its shape with a broad nib in hand.
        let a = mark.points[0], b = mark.points[1]
        mark.weight = min(SheetMark.weight(desk.options.scale, kind: mark.kind, film: filmWidth) * nib(frame), max(abs(b.x - a.x), abs(b.y - a.y)) * 0.25)
        return (frame, mark)
    }

    /// A drawing with one of its handles brought to `p`: an end moved, or its box stretched from the opposite corner. A
    /// line drawn by hand keeps its proportions. Nothing gets longer than `most`.
    static func resized(_ mark: SheetMark, box: CGRect, handle: Int, to p: CGPoint, square: Bool, most: CGFloat = .infinity) -> SheetMark {
        var mark = mark
        if mark.kind.directed {
            guard mark.points.indices.contains(handle), mark.points.count == 2 else { return mark }
            let other = mark.points[1 - handle], far = hypot(p.x - other.x, p.y - other.y), k = most / max(far, 1e-6)
            mark.points[handle] = far <= most ? p : CGPoint(x: other.x + (p.x - other.x) * k, y: other.y + (p.y - other.y) * k)
            return mark
        }
        let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        let fixed = corners[(handle + 2) % 4], held = corners[handle]
        let w = held.x - fixed.x, h = held.y - fixed.y, least: CGFloat = 0.02
        var kx = abs(w) < 1e-6 ? 1 : (p.x - fixed.x) / w, ky = abs(h) < 1e-6 ? 1 : (p.y - fixed.y) / h
        if mark.kind.freehand || square { kx = max(kx, ky); ky = kx }
        kx = max(kx, least / max(abs(w), 1e-6)); ky = max(ky, least / max(abs(h), 1e-6))
        if mark.kind.freehand { kx = max(kx, ky); ky = kx }
        // What's drawn by hand can already be longer: it then only gets smaller.
        let mostX = max(most / max(abs(w), 1e-6), 1), mostY = max(most / max(abs(h), 1e-6), 1)
        if mark.kind.freehand || square { kx = min(kx, mostX, mostY); ky = min(ky, mostX, mostY) } else { kx = min(kx, mostX); ky = min(ky, mostY) }
        mark.points = mark.points.map { CGPoint(x: fixed.x + ($0.x - fixed.x) * kx, y: fixed.y + ($0.y - fixed.y) * ky) }
        return mark
    }

    /// A pen's own pressure; with a mouse, a quick hand presses less.
    private func pressure(_ event: NSEvent, speed: CGFloat) -> CGFloat {
        if event.subtype == .tabletPoint { return 0.4 + 1.1 * CGFloat(event.pressure) }
        return 1.1 - 0.3 * min(speed / 2600, 1)
    }

    private func erase(_ point: CGPoint) {
        while let hit = hit(point, reach: 7), !glass.erased.contains(hit.mark.id) {
            glass.erased.insert(hit.mark.id)
            marks[hit.frame].removeAll { $0.id == hit.mark.id }
        }
        redraw()
    }

    // MARK: Changes

    private func key(_ frame: Int) -> String { ProjectStore.annotationKey(files[frame].url) }
    private func drawn(_ frame: Int) -> [SheetMark] { lab.projects.annotations(on: files[frame].url) }

    private func add(_ mark: SheetMark, to frame: Int, name: String, drawn drawsItself: Bool = false) {
        guard frame < files.count, !mark.points.isEmpty else { return }
        if drawsItself, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let length = mark.strokes.reduce(0) { $0 + $1.length }
            glass.drawing.append((frame, mark, CACurrentMediaTime(), min(max(Double(length) * 0.5, 0.22), 0.7)))
            run()
        }
        lab.annotate(name, [key(frame): drawn(frame) + [mark]])
    }

    /// The drawings lifted put down where they are, each on the frame it now lies on.
    private func put(_ lifted: [(frame: Int, mark: SheetMark)], name: String) {
        var changes: [String: [SheetMark]] = [:]
        func list(_ frame: Int) -> [SheetMark] { changes[key(frame)] ?? drawn(frame) }
        for (frame, mark) in lifted {
            let ink = SheetMarkDrawing.ink(mark).bounds, place = place(frame)
            let anchor = mark.kind == .arrow ? mark.points[1] : CGPoint(x: ink.midX, y: ink.midY)
            // It changes frames only once it's off its own picture.
            let on = anchor.applying(place)
            let next = picture(frame).rect.contains(on) ? frame : self.frame(at: on) ?? frame
            if next == frame {
                changes[key(frame)] = list(frame).map { $0.id == mark.id ? mark : $0 }
            } else {
                let there = place.concatenating(self.place(next).inverted())
                var moved = mark.applying(there)
                moved.weight *= hypot(there.a, there.b)
                changes[key(frame)] = list(frame).filter { $0.id != mark.id }
                changes[key(next)] = list(next) + [moved]
            }
        }
        lab.annotate(name, changes)
    }

    private func remove(_ ids: Set<UUID>, name: String) {
        guard !ids.isEmpty else { return }
        var changes: [String: [SheetMark]] = [:]
        for index in files.indices {
            let before = drawn(index), after = before.filter { !ids.contains($0.id) }
            if after.count != before.count { changes[key(index)] = after }
        }
        lab.annotate(name, changes)
    }

    func removeSelected() { let ids = desk.selected; desk.selected = []; remove(ids, name: "Delete Annotation") }

    /// Every drawing off a frame, or off all those shown.
    private func clear(_ frames: [Int]) {
        remove(Set(frames.flatMap { drawn($0).map(\.id) }), name: "Clear Annotations")
    }

    // MARK: Scrolling, keys, menu, cursor

    override func scrollWheel(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // As in Compare: a mouse's wheel zooms, a trackpad pans unless Settings say otherwise; ⌘ or ⌥ always zooms.
        let wheel = !event.hasPreciseScrollingDeltas && event.phase == [] && event.momentumPhase == []
        let zooms = switch CanvasScale.scrollZoom { case .always: true; case .wheel: wheel; case .option: false }
        if event.momentumPhase != [], zooms { return }
        if zooms || !event.modifierFlags.isDisjoint(with: [.command, .option]) {
            zoom(by: pow(1.0025, event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 8)), about: point)
        } else {
            let precise = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
            pan(event.scrollingDeltaX * precise, event.scrollingDeltaY * precise)
        }
    }

    override func magnify(with event: NSEvent) { zoom(by: 1 + event.magnification, about: convert(event.locationInWindow, from: nil)) }
    override func smartMagnify(with event: NSEvent) { toggleZoom(at: convert(event.locationInWindow, from: nil)) }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 49:
            if !event.isARepeat { spaceDown = true; spaceUsed = false; setCursor() }
            return
        case 53: return escape()
        case 51, 117: if !desk.selected.isEmpty { return removeSelected() }
        case 123, 124, 125, 126:
            if !desk.selected.isEmpty { return nudge(event) }
            if desk.zoomed { return step(event.keyCode == 123 ? -1 : event.keyCode == 124 ? 1 : event.keyCode == 125 ? layout.columns : -layout.columns) }
        default:
            let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if let tool = AnnotateTool.all.first(where: { $0.key == typed }) { desk.tool = tool; return }
            switch typed {
            case "[", "-": desk.options.scale -= AnnotateSize.step; return
            case "]", "+", "=": desk.options.scale += AnnotateSize.step; return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49, spaceDown else { return super.keyUp(with: event) }
        spaceDown = false
        // Space alone comes close to the frame under the pointer, and goes back; held, it's the hand.
        if !spaceUsed { toggleZoom(at: pointer == .zero ? CGPoint(x: area.midX, y: area.midY) : pointer) }
        setCursor()
    }

    override func resignFirstResponder() -> Bool { spaceDown = false; return super.resignFirstResponder() }

    /// One step back at a time: what's under way, the selection, the tool, the frame, then the room.
    private func escape() {
        if case .none = gesture {} else { let line = marks; cancel(); marks = line; return sync() }
        if !desk.selected.isEmpty { desk.selected = [] }
        else if desk.tool != .pointer { desk.tool = .pointer }
        else if desk.zoomed { flyHome() }
        else { lab.show(.contactSheet) }
    }

    private func nudge(_ event: NSEvent) {
        let far: CGFloat = (event.modifierFlags.contains(.shift) ? 10 : 1) / scale
        let by = switch event.keyCode { case 123: CGPoint(x: -far, y: 0); case 124: CGPoint(x: far, y: 0); case 125: CGPoint(x: 0, y: far); default: CGPoint(x: 0, y: -far) }
        put(selection.map { frame, mark in
            let back = place(frame).inverted(), a = CGPoint.zero.applying(back), b = by.applying(back)
            return (frame, mark.applying(CGAffineTransform(translationX: b.x - a.x, y: b.y - a.y)))
        }, name: "Move Annotation")
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // ⌃⌥ with a tool in hand is the size drag, not a right-click.
        if event.type == .leftMouseDown, event.modifierFlags.contains([.control, .option]), desk.tool.kind != nil { return nil }
        let point = convert(event.locationInWindow, from: nil)
        guard let index = frame(at: sheet(point)), index < files.count else { return nil }
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)
        if let hit = hit(point) {
            if !desk.selected.contains(hit.mark.id) { desk.tool = .pointer; desk.selected = [hit.mark.id] }
            menu.addItem(ClosureMenuItem("Delete") { [weak self] in self?.removeSelected() })
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem(desk.zoomed ? "Whole Sheet" : "Zoom to Frame") { [weak self] in self?.toggleZoom(at: point) })
        menu.addItem(ClosureMenuItem("Open in Develop") { [weak self] in
            guard let self else { return }
            self.model.click(self.files[index].url)
            self.lab.show(.develop)
        })
        menu.addItem(.separator())
        menu.autoenablesItems = false
        let one = ClosureMenuItem("Clear Frame") { [weak self] in self?.clear([index]) }
        one.isEnabled = !marks[index].isEmpty
        menu.addItem(one)
        let all = ClosureMenuItem("Clear Sheet") { [weak self] in guard let self else { return }; self.clear(Array(self.files.indices)) }
        all.isEnabled = marks.contains { !$0.isEmpty }
        menu.addItem(all)
        return menu
    }

    private var hoverArea: NSTrackingArea?
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect, .cursorUpdate], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseMoved(with event: NSEvent) {
        pointer = convert(event.locationInWindow, from: nil)
        hovering = isUnderPointer
        setCursor()
        if desk.tool.kind != nil { glass.needsDisplay = true }
    }
    override func mouseExited(with event: NSEvent) { hovering = false; glass.needsDisplay = true }
    override func cursorUpdate(with event: NSEvent) { setCursor() }

    /// The pointer is over the sheet, and not over the tools laid on it, whose arrow is theirs.
    private var isUnderPointer: Bool {
        guard let window, window.isKeyWindow, let content = window.contentView else { return false }
        return content.hitTest(content.superview?.convert(window.mouseLocationOutsideOfEventStream, from: nil) ?? .zero)?.isDescendant(of: self) == true
    }

    private func setCursor() {
        guard isUnderPointer else { return }
        if case .none = gesture {} else { return }
        cursor.set()
    }

    private var cursor: NSCursor {
        if spaceDown { return .openHand }
        switch desk.tool {
        case .pointer: return .arrow
        case .eraser: return Self.ring(14)
        case .draw(let kind) where kind.freehand && nibOnScreen(kind) <= Self.widestCursor: return Self.ring(nibOnScreen(kind))
        case .draw: return .crosshair
        }
    }

    /// The largest nib the pointer itself shows; a broader one is drawn on the glass.
    private static let widestCursor: CGFloat = 90
    private func nibOnScreen(_ kind: SheetMark.Kind) -> CGFloat { SheetMark.weight(desk.options.scale, kind: kind, film: filmWidth) * layout.long * scale }

    /// How large the tool in hand draws: the nib too broad for the pointer, or the place an element takes at a click;
    /// under the pointer, or in the middle of the view while the bar changes the size.
    fileprivate var outline: CGPath? {
        guard let kind = desk.tool.kind, layout.count > 0, !files.isEmpty, !spaceDown else { return nil }
        var at = pointer, always = false
        switch gesture {
        case .none:
            if desk.sizing { at = CGPoint(x: area.midX, y: area.midY); always = true } else if !hovering { return nil }
        case .size: always = true
        case .line: break
        default: return nil
        }
        if kind.freehand {
            let d = nibOnScreen(kind)
            return always || d > Self.widestCursor ? CGPath(ellipseIn: CGRect(x: at.x - d / 2, y: at.y - d / 2, width: d, height: d), transform: nil) : nil
        }
        guard let placed = placed(kind, at: sheet(at)) else { return nil }
        let place = place(placed.frame), a = view(placed.points[0].applying(place)), b = view(placed.points[1].applying(place))
        let box = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y)), path = CGMutablePath()
        switch kind {
        case .ring, .star: path.addEllipse(in: box)
        case .arrow, .line: path.addLines(between: [a, b])
        case .cross:
            path.addLines(between: [box.origin, CGPoint(x: box.maxX, y: box.maxY)])
            path.addLines(between: [CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.minX, y: box.maxY)])
        default: path.addRect(box)
        }
        return path
    }

    /// The nib's own size, in two hairlines that read on black and on white.
    private static func ring(_ size: CGFloat) -> NSCursor {
        let d = min(max(size, 5), widestCursor), side = d + 4
        let image = NSImage(size: CGSize(width: side, height: side), flipped: false) { rect in
            let circle = NSBezierPath(ovalIn: rect.insetBy(dx: 2, dy: 2))
            circle.lineWidth = 2.4; NSColor(white: 1, alpha: 0.85).setStroke(); circle.stroke()
            circle.lineWidth = 1; NSColor(white: 0, alpha: 0.9).setStroke(); circle.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: CGPoint(x: side / 2, y: side / 2))
    }

    /// How long one drawing of the view takes, for the automation.
    func benchmark(passes: Int = 20) -> Double {
        guard let bitmap = bitmapImageRepForCachingDisplay(in: bounds) else { return 0 }
        let start = CACurrentMediaTime()
        for _ in 0..<passes { cacheDisplay(in: bounds, to: bitmap) }
        return (CACurrentMediaTime() - start) / Double(passes) * 1000
    }
}

/// What's under the hand, over the sheet: the line being drawn, an element drawing itself, the selection and its handles.
@MainActor final class AnnotateGlass: NSView {
    weak var canvas: AnnotateCanvas?
    /// The drawings in the hand, as they are now.
    var lifted: [(frame: Int, mark: SheetMark)] = []
    /// The elements just laid, drawing themselves.
    var drawing: [(frame: Int, mark: SheetMark, start: CFTimeInterval, duration: CFTimeInterval)] = []
    var erased: Set<UUID> = []

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The sheet leaves these to the glass.
    func holds(_ id: UUID) -> Bool { erased.contains(id) || lifted.contains { $0.mark.id == id } || drawing.contains { $0.mark.id == id } }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let canvas else { return }
        context.saveGState()
        context.concatenate(canvas.toView)
        let now = CACurrentMediaTime()
        for one in drawing where one.frame < canvas.files.count {
            let t = CGFloat(min(max((now - one.start) / one.duration, 0), 1))
            SheetMarkDrawing.draw(one.mark, progress: 1 - pow(1 - t, 1.6), at: canvas.place(one.frame), in: context)
        }
        for one in lifted where one.frame < canvas.files.count {
            SheetMarkDrawing.draw(one.mark, progress: 1, at: canvas.place(one.frame), in: context)
        }
        context.restoreGState()
        if let outline = canvas.outline { context.addPath(outline); hairline(context) }
        let selection = canvas.selection.map { one in lifted.first { $0.mark.id == one.mark.id } ?? one }
        for (frame, mark) in selection where frame < canvas.files.count {
            let handles = canvas.handles(frame, mark)
            if !mark.kind.directed {
                context.addLines(between: handles); context.closePath()
                hairline(context)
            }
            guard selection.count == 1 || mark.kind.directed else { continue }
            for p in handles {
                let dot = CGRect(x: p.x - 4, y: p.y - 4, width: 8, height: 8)
                context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fillEllipse(in: dot)
                context.setStrokeColor(CGColor(gray: 0, alpha: 0.85)); context.setLineWidth(1); context.strokeEllipse(in: dot)
            }
        }
    }

    private func hairline(_ context: CGContext) {
        guard let path = context.path else { return }
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.7)); context.setLineWidth(2.5); context.strokePath()
        context.addPath(path)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.85)); context.setLineWidth(0.75); context.strokePath()
    }
}
