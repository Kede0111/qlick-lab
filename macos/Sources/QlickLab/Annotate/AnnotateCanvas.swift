// Qlick Lab — GPL-3.0-only.
import AppKit
import Observation

/// The strips on a light table, or one photograph alone on it, upright and whole: looked at from as far or as close as
/// the hand needs, and drawn on. A drawing is the photograph's, so it shows in both.
///
/// The film and its frames are the contact sheet's, drawn by the same renderer in the sheet's own units; the view only
/// moves over them. What's under the hand (the line being drawn, an element being sized, the selection) lies on a
/// sheet of glass over it (`AnnotateGlass`), so following the mouse never redraws the photographs.
@MainActor final class AnnotateCanvas: NSView, NSMenuItemValidation {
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
    /// The photograph alone on the table; none, and the strips are.
    private(set) var alone: Int?
    /// Where the view was over the strips when a photograph was taken from them.
    private var left: (scale: CGFloat, offset: CGPoint, home: Bool)?
    /// The whole sheet, or the whole photograph, is shown, and stays so when the window changes size.
    private var home = true
    private var flight: (from: (CGFloat, CGPoint), to: (CGFloat, CGPoint), start: CFTimeInterval)?
    private var timer: Timer?
    /// Room for the tools at the foot, and air round the sheet.
    static let insets = NSEdgeInsets(top: 18, left: 18, bottom: 74, right: 18)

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
        let open = desk.alone
        let relaid = shown != files || layout.count != shown.count || optionsNow.runsDown != options.runsDown
            || optionsNow.filmDesign != options.filmDesign || optionsNow.fileNames != options.fileNames
        files = shown
        options = optionsNow
        choices = desk.options
        if relaid {
            cancel()
            layout = Self.layout(count: files.count, options: options, view: area.size)
            alone = open.flatMap { url in files.firstIndex { $0.url == url } }
            left = nil
            if home || layout.count == 0 || alone != nil { goHome() } else { clamp() }
        }
        if alone.map({ files[$0].url }) != open, !files.isEmpty { turnTo(open.flatMap { url in files.firstIndex { $0.url == url } }) }
        // The photograph alone has left the folder or its filter: the strips are back.
        if let open, !files.isEmpty, alone == nil { DispatchQueue.main.async { [weak self] in if self?.desk.alone == open { self?.desk.alone = nil } } }
        let before = marks
        readMarks()
        // An undo on another photograph than the one alone brings it back.
        if !relaid, let alone, before.count == marks.count, before[alone] == marks[alone], let other = marks.indices.first(where: { before[$0] != marks[$0] }) {
            DispatchQueue.main.async { [weak self] in self?.show(other) }
        }
        let standing = Set(marks.joined().map(\.id))
        if !desk.selected.isSubset(of: standing) { DispatchQueue.main.async { [weak self] in self?.desk.selected.formIntersection(standing) } }
        _ = desk.tool
        _ = desk.selected
        _ = desk.coming
        _ = model.thumbnailVersions
        _ = model.thumbnailStamp
        _ = model.library.looks
        _ = model.aspects.ratios
        if choices.showsFlags { for file in files { _ = model.library.summary(for: file.url).flag } }
        if let url = desk.asked, let index = files.firstIndex(where: { $0.url == url }), bounds.width > 50 {
            desk.asked = nil
            show(index)
        }
        redraw()
        loadVisible()
        setCursor()
    }

    private func readMarks() {
        marks = lab.projects.annotations.isEmpty ? Array(repeating: [], count: files.count) : files.map { lab.projects.annotations(on: $0.url) }
    }

    /// Changes the drawings, there at once for whatever the hand does next.
    private func change(_ name: String, _ changes: [String: [SheetMark]]) {
        lab.annotate(name, changes)
        readMarks()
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

    /// What lies on the table: the sheet, or the photograph with a little air round it.
    private var extent: CGSize {
        guard let alone else { return CGSize(width: layout.width, height: layout.height) }
        let rect = picture(alone).rect
        return CGSize(width: rect.maxX + Self.air, height: rect.maxY + Self.air)
    }
    private static let air: CGFloat = 5
    private var whole: CGFloat { min(area.width / extent.width, area.height / max(extent.height, 1)) }
    /// The sheet as it opens: whole, or as wide as the view when it's a long roll whose frames would be too small to tell.
    private var homeScale: CGFloat { alone != nil ? whole : min(max(whole, 110 / layout.long), max(area.width / layout.width, whole)) }
    private var scales: ClosedRange<CGFloat> { (alone != nil ? whole : whole * 0.9)...max(bounds.width / layout.long * 5, whole * 2) }

    private func goHome() {
        home = true
        flight = nil
        scale = homeScale
        offset = CGPoint(x: area.midX - extent.width * scale / 2, y: area.minY)
        clamp()
    }

    private func clamp() {
        (scale, offset) = clamped(scale, offset)
        desk.zoomed = alone == nil && layout.count > 0 && layout.long * scale > min(area.width, area.height) * 0.6
    }

    private func clamped(_ scale: CGFloat, _ offset: CGPoint) -> (CGFloat, CGPoint) {
        let scale = min(max(scale, scales.lowerBound), scales.upperBound)
        func axis(_ at: CGFloat, _ size: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            // Smaller than the view, it lies in the middle; larger, its edge can come well into the view, to draw near it.
            if size <= high - low { return (low + high - size) / 2 }
            let slack = scale > homeScale * 1.05 ? (high - low) * 0.35 : 0
            return min(max(at, high - size - slack), low + slack)
        }
        return (scale, CGPoint(x: axis(offset.x, extent.width * scale, area.minX, area.maxX), y: axis(offset.y, extent.height * scale, area.minY, area.maxY)))
    }

    private func moved() { clamp(); redraw(); loadVisible(); look() }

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

    // MARK: One photograph

    /// Takes a photograph from the strips, or another in its place.
    func show(_ index: Int) {
        guard files.indices.contains(index) else { return }
        model.click(files[index].url)
        desk.alone = files[index].url
        turnTo(index)
    }

    /// Puts it back; the strips are as they were left, with that frame in sight.
    func showSheet() {
        guard alone != nil else { return flyHome() }
        desk.alone = nil
        turnTo(nil)
    }

    private func turnTo(_ index: Int?) {
        guard index != alone, layout.count > 0 else { return }
        cancel()
        desk.selected = []
        if window != nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let fade = CATransition()
            fade.type = .fade; fade.duration = 0.16
            layer?.add(fade, forKey: "turn")
        }
        if alone == nil { left = (scale, offset, home) }
        let was = alone
        alone = index
        under = .nothing
        if index != nil { goHome() }
        else if let left, !left.home {
            (scale, offset, home) = left
            flight = nil
            if let was, !area.intersects(picture(was).rect.applying(toView)) {
                let rect = picture(was).rect
                offset = CGPoint(x: area.midX - rect.midX * scale, y: area.midY - rect.midY * scale)
            }
        } else { goHome() }
        moved()
    }

    // MARK: From near or far

    /// Close on a frame of the strips, filling the view with it.
    func fly(to index: Int, animated: Bool = true) {
        guard alone == nil, index >= 0, index < layout.count else { return }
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

    /// The photograph alone, or the frame seen from close: the one nearest the middle of the view.
    var near: Int? {
        if let alone { return alone }
        guard desk.zoomed, layout.count > 0 else { return nil }
        return frame(at: sheet(CGPoint(x: area.midX, y: area.midY)))
    }

    /// From the strips to the photograph under a point, and back.
    func toggle(at point: CGPoint) {
        if alone != nil { showSheet() } else if let index = frame(at: sheet(point)) { show(index) }
    }

    /// A double click: takes the photograph, then comes close to that place of it, and back.
    private func approach(at point: CGPoint) {
        guard alone != nil else { return toggle(at: point) }
        if !home { return flyHome() }
        let next = scale * 2.5, p = sheet(point)
        home = false
        go(next, CGPoint(x: area.midX - p.x * next, y: area.midY - p.y * next), animated: true)
    }

    /// Another photograph, that many further.
    func step(_ by: Int) {
        guard let near, layout.count > 0 else { return }
        let next = min(max(near + by, 0), layout.count - 1)
        guard next != near else { return }
        if alone != nil { show(next) } else { fly(to: next) }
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
        if index == alone {
            // Upright, its long side a frame's: a drawing has the same line on both.
            let ratio = thumbnails[url].map { CGFloat($0.image.width) / CGFloat(max($0.image.height, 1)) } ?? model.aspects.ratio(of: url), long = layout.long
            return (CGRect(x: Self.air, y: Self.air, width: ratio >= 1 ? long : long * ratio, height: ratio >= 1 ? long / ratio : long), false)
        }
        let aspect = thumbnails[url].map { CGFloat($0.image.width) / CGFloat(max($0.image.height, 1)) } ?? model.aspects.ratio(of: url)
        return ContactSheetLayout.fit(aspect: aspect, in: layout.picture(index), sideways: options.sidewaysVerticals)
    }

    /// From a frame's own space to the sheet.
    fileprivate func place(_ index: Int) -> CGAffineTransform {
        let (rect, turned) = picture(index)
        return SheetMarkDrawing.place(rect, turned: turned)
    }

    /// The film's width and a whole strip of it, in the strip's unit (a frame's long side).
    private var filmWidth: CGFloat { min(layout.fullStrip.width, layout.fullStrip.height) / layout.long }
    /// The longest anything drawn between two points can be, on the sheet: a whole strip.
    private var longest: CGFloat { max(layout.fullStrip.width, layout.fullStrip.height) }

    /// Well away from the photograph alone: a drawing begun there would lie over its neighbours on the strip.
    private func offPhoto(_ point: CGPoint) -> Bool {
        guard let alone else { return false }
        return !picture(alone).rect.insetBy(dx: -layout.long * 0.07, dy: -layout.long * 0.07).contains(sheet(point))
    }

    /// The frames there are to draw on.
    private var shown: [Int] { alone.map { [$0] } ?? Array(0..<min(marks.count, files.count)) }

    /// The frame a point of the sheet is on, or the nearest.
    func frame(at point: CGPoint) -> Int? {
        if let alone { return alone }
        if let index = layout.index(at: point) { return index }
        func away(_ index: Int) -> CGFloat {
            let rect = layout.picture(index)
            return hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
        }
        return (0..<min(layout.count, files.count)).min { away($0) < away($1) }
    }

    /// Where a fraction of a frame's picture (from its top left, as it lies) is in the window, for the lab's automation.
    func windowPoint(frame index: Int, _ u: CGFloat, _ v: CGFloat) -> CGPoint? {
        guard index >= 0, index < min(layout.count, files.count), alone == nil || alone == index else { return nil }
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
        if let alone {
            let rect = picture(alone).rect
            context.setFillColor(CGColor(gray: choices.lightTable ? 0.8 : 0.1, alpha: 1))
            context.fill(rect)
            if let image = image(alone) { ContactSheetRenderer.draw(image, in: rect, context) }
        } else {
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
        }
        for (index, content) in contents { renderer.drawMark(context, index: index, content) }
        for index in shown where !marks[index].isEmpty {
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
        // Alone, a photograph has the ones before and after it ready.
        let seen = alone.map { at in [at, at + 1, at - 1].filter(files.indices.contains) } ?? layout.indices(in: clip).filter { $0 < files.count }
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
                if self.home, self.alone.map({ self.files[$0].url == url }) == true { self.goHome() }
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
        case pan(last: CGPoint)
        /// A line drawn along the hand's way, on a frame.
        case line(frame: Int, last: CGPoint, time: TimeInterval, press: CGFloat)
        /// An element drawn from the press to the pointer; the last one again if the hand never moves.
        case element(start: CGPoint, id: UUID, whole: Bool, moved: Bool)
        /// Letters as high as the hand draws, or as high as the last; then typed.
        case letters(start: CGPoint, moved: Bool)
        case move(start: CGPoint, copies: [UUID: UUID]?, moved: Bool)
        /// A handle of the drawing selected, held `grip` away from where it is.
        case handle(frame: Int, before: SheetMark, handle: Int, grip: CGPoint)
        case turn(frame: Int, before: SheetMark, middle: CGPoint, from: CGFloat)
        /// A box drawn round what's to be selected, added to `kept`.
        case marquee(start: CGPoint, kept: Set<UUID>, moved: Bool)
        case erase
        /// The size changed by hand (⌃⌥-drag), from where it was pressed: a line's thickness, or the next element's.
        case size(start: CGPoint, scale: Double, element: CGSize?)
    }
    private var gesture = Gesture.none { didSet { glass.needsDisplay = true } }
    private var idle: Bool { if case .none = gesture { return true }; return false }
    private var spaceDown = false, spaceUsed = false
    private var pointer = CGPoint.zero
    private var modifiers: NSEvent.ModifierFlags = []
    /// The pointer is over the sheet, and hasn't just laid something there.
    private var hovering = false

    /// What the pointer would take hold of where it is.
    private enum Under: Equatable { case nothing, handle(Int), drawing(UUID) }
    private var under = Under.nothing

    /// The tool a press uses: ⌘ held is the pointer, whatever's in hand.
    private var tool: AnnotateTool { modifiers.contains(.command) ? .pointer : desk.tool }

    /// The drawings selected, each with its frame.
    fileprivate var selection: [Held] {
        guard !desk.selected.isEmpty else { return [] }
        return shown.flatMap { index in marks[index].filter { desk.selected.contains($0.id) }.map { (index, $0) } }
    }
    typealias Held = (frame: Int, mark: SheetMark)

    /// The drawing under a point of the view, the last drawn first.
    private func hit(_ point: CGPoint, reach: CGFloat = 6, among ids: Set<UUID>? = nil) -> Held? {
        for index in shown.reversed() where !marks[index].isEmpty {
            let place = place(index), long = hypot(place.a, place.b) * scale
            let p = sheet(point).applying(place.inverted())
            for mark in marks[index].reversed() where ids?.contains(mark.id) ?? true && SheetMarkDrawing.ink(mark).bounds.insetBy(dx: -reach / long, dy: -reach / long).contains(p) {
                if SheetMarkDrawing.distance(mark, to: p) * long <= reach { return (index, mark) }
            }
        }
        return nil
    }

    private func toView(_ frame: Int) -> CGAffineTransform { place(frame).concatenating(toView) }

    /// The corners of a drawing in the view, from its own top left.
    fileprivate func corners(_ frame: Int, _ mark: SheetMark) -> [CGPoint] {
        let r = Self.box(mark), to = mark.spin.concatenating(toView(frame))
        return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)].map { $0.applying(to) }
    }

    /// The handles of a drawing, a little off its ink so a small one stays in sight: the ends of an arrow or a line, else
    /// the corners round it and, over its top, the one that turns it.
    fileprivate func handles(_ frame: Int, _ mark: SheetMark) -> [CGPoint] {
        func off(_ a: CGPoint, _ b: CGPoint, _ far: CGFloat) -> CGPoint {
            let d = max(hypot(b.x - a.x, b.y - a.y), 1e-6)
            return CGPoint(x: b.x + (b.x - a.x) / d * far, y: b.y + (b.y - a.y) / d * far)
        }
        if mark.kind.directed, mark.points.count == 2 {
            let a = mark.points[0].applying(toView(frame)), b = mark.points[1].applying(toView(frame))
            return [off(b, a, 11), off(a, b, 11)]
        }
        let c = corners(frame, mark), out: CGFloat = 7
        func unit(_ a: CGPoint, _ b: CGPoint, _ spare: CGPoint) -> CGPoint {
            let d = hypot(b.x - a.x, b.y - a.y)
            return d < 1e-6 ? spare : CGPoint(x: (b.x - a.x) / d, y: (b.y - a.y) / d)
        }
        let u = unit(c[0], c[1], CGPoint(x: 1, y: 0)), v = unit(c[0], c[3], CGPoint(x: 0, y: 1))
        func at(_ p: CGPoint, _ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: p.x + u.x * x + v.x * y, y: p.y + u.y * x + v.y * y) }
        return [at(c[0], -out, -out), at(c[1], out, -out), at(c[2], out, out), at(c[3], -out, out),
                at(CGPoint(x: (c[0].x + c[1].x) / 2, y: (c[0].y + c[1].y) / 2), 0, -out - 20)]
    }

    static func box(_ mark: SheetMark) -> CGRect { mark.kind.freehand || mark.points.count != 2 ? SheetMarkDrawing.ink(mark).bounds : mark.box }

    /// The one drawing selected shows its handles, unless a line is being drawn over it.
    fileprivate var handled: Held? {
        guard desk.selected.count == 1, desk.tool != .eraser, typing == nil else { return nil }
        return selection.first
    }

    private func handle(at point: CGPoint) -> Int? {
        guard let one = handled else { return nil }
        let all = handles(one.frame, one.mark).enumerated().map { ($0.offset, hypot($0.element.x - point.x, $0.element.y - point.y)) }
        return all.filter { $0.1 < 10 }.min { $0.1 < $1.1 }?.0
    }

    // MARK: What comes next

    /// The line a tool draws, in points of the view. Seen from closer it's finer on the photograph, as a hand that leans
    /// in; a small element has a finer one too. The thickest reaches across the film.
    private func nib(_ kind: SheetMark.Kind, extent: CGFloat = .infinity) -> CGFloat {
        let seen = layout.long * scale, t = CGFloat(desk.options.scale)
        let near = pow(min(240 / max(seen, 1), 1), 0.45 * (1 - t * t * t))
        let small = kind.freehand || kind == .text ? 1 : pow(min(extent / 90, 1), 0.5)
        return SheetMark.weight(desk.options.scale, kind: kind, film: filmWidth) * seen * near * small
    }

    /// The size a click lays an element at, on the view: the last one drawn, never past the photograph's edges.
    private func size(_ kind: SheetMark.Kind, on frame: Int) -> CGSize {
        let picture = picture(frame).rect, far = min(max(layout.long * scale * 0.24, 34), 130)
        let usual: CGSize = switch kind {
        case .arrow: CGSize(width: far * 0.8, height: -far * 0.6)
        case .line: CGSize(width: far * 1.2, height: 0)
        case .frame: CGSize(width: far * 1.2, height: far * 0.8)
        case .ring: CGSize(width: far, height: far * 0.86)
        case .block: CGSize(width: far * 1.2, height: far * 0.55)
        case .scribble: CGSize(width: far * 1.1, height: far * 0.7)
        case .text: CGSize(width: 0, height: min(max(layout.long * scale * 0.07, 14), 30))
        default: CGSize(width: far * 0.75, height: far * 0.75)
        }
        let size = desk.options[kind] ?? usual
        let k = min(picture.width * scale * 0.94 / max(abs(size.width), 1), picture.height * scale * 0.94 / max(abs(size.height), 1), 1)
        return CGSize(width: size.width * k, height: size.height * k)
    }

    /// An element of a kind as it comes next, from `a` to `b` of the view, in the space of `frame`. It stands upright as
    /// seen, whichever way its photograph lies.
    private func made(_ kind: SheetMark.Kind, from a: CGPoint, to b: CGPoint, on frame: Int, id: UUID = UUID()) -> SheetMark {
        let coming = desk.upcoming(kind), to = toView(frame), back = to.inverted(), unit = hypot(to.a, to.b)
        var mark = SheetMark(id: id, kind: kind, variant: coming.variant, seed: coming.seed, ink: desk.options.ink, weight: 0, points: [])
        mark.weight = nib(kind, extent: max(abs(b.x - a.x), abs(b.y - a.y))) / unit
        guard kind.boxed else { mark.points = [a.applying(back), b.applying(back)]; return mark }
        let middle = CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2).applying(back), w = abs(b.x - a.x) / unit / 2, h = abs(b.y - a.y) / unit / 2
        mark.points = [CGPoint(x: middle.x - w, y: middle.y - h), CGPoint(x: middle.x + w, y: middle.y + h)]
        mark.turn = SheetMark.wrapped(-atan2(to.b, to.a))
        return mark
    }

    /// What a click at a point lays: the last element again, its tip or its middle there; `whole`, round the photograph.
    private func next(_ kind: SheetMark.Kind, at point: CGPoint, whole: Bool, id: UUID = UUID()) -> Held? {
        guard let frame = frame(at: sheet(point)) else { return nil }
        if whole, kind.boxed {
            let r = picture(frame).rect.insetBy(dx: layout.long * 0.025, dy: layout.long * 0.025)
            return (frame, made(kind, from: view(r.origin), to: view(CGPoint(x: r.maxX, y: r.maxY)), on: frame, id: id))
        }
        let size = size(kind, on: frame), k: CGFloat = kind == .arrow ? 1 : 0.5
        let a = CGPoint(x: point.x - size.width * k, y: point.y - size.height * k)
        return (frame, made(kind, from: a, to: CGPoint(x: a.x + size.width, y: a.y + size.height), on: frame, id: id))
    }

    /// The element drawn between two points of the view: ⇧ keeps it square or its line at a round angle, ⌥ draws it from
    /// its middle.
    private func element(_ kind: SheetMark.Kind, from start: CGPoint, to end: CGPoint, id: UUID, modifiers: NSEvent.ModifierFlags) -> Held? {
        var dx = end.x - start.x, dy = end.y - start.y
        if modifiers.contains(.shift) {
            if kind.directed {
                let turn = (atan2(dy, dx) / (.pi / 12)).rounded() * (.pi / 12), far = hypot(dx, dy)
                dx = cos(turn) * far; dy = sin(turn) * far
            } else {
                let side = max(abs(dx), abs(dy))
                dx = dx < 0 ? -side : side; dy = dy < 0 ? -side : side
            }
        }
        // Never longer than a whole strip of film.
        let most = longest * scale, middle = modifiers.contains(.option) && kind != .arrow, times: CGFloat = middle ? 2 : 1
        let k = min(most / max(kind.directed ? hypot(dx, dy) * times : max(abs(dx), abs(dy)) * times, 1e-6), 1)
        dx *= k; dy *= k
        let a = middle ? CGPoint(x: start.x - dx, y: start.y - dy) : start, b = CGPoint(x: start.x + dx, y: start.y + dy)
        guard let frame = frame(at: sheet(kind == .arrow ? b : CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2))) else { return nil }
        return (frame, made(kind, from: a, to: b, on: frame, id: id))
    }

    /// The size just drawn is the next one's.
    private func remember(_ one: Held) {
        let to = toView(one.frame), unit = hypot(to.a, to.b), mark = one.mark
        guard !mark.kind.freehand, mark.points.count == 2 else { return }
        if mark.kind == .text { desk.options[.text] = CGSize(width: 0, height: mark.capital * unit) }
        else if mark.kind.directed {
            let a = mark.points[0].applying(to), b = mark.points[1].applying(to)
            desk.options[mark.kind] = CGSize(width: b.x - a.x, height: b.y - a.y)
        } else { desk.options[mark.kind] = CGSize(width: mark.box.width * unit, height: mark.box.height * unit) }
    }

    // MARK: The mouse

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        modifiers = event.modifierFlags
        flight = nil
        // A press away from the words being typed keeps them, and does nothing else.
        if typing != nil { endTyping(); return }
        window?.makeFirstResponder(self)
        guard !files.isEmpty, layout.count > 0 else { return }
        if desk.showsVersions { desk.showsVersions = false }
        if let kind = desk.tool.kind, event.modifierFlags.contains([.control, .option]) {
            gesture = .size(start: point, scale: desk.options.scale, element: kind.freehand ? nil : size(kind, on: frame(at: sheet(point)) ?? 0))
            return
        }
        if spaceDown { spaceUsed = true; gesture = .pan(last: point); NSCursor.closedHand.set(); return }
        if let one = handled, let handle = handle(at: point) {
            glass.lifted = [one]
            let c = corners(one.frame, one.mark), middle = CGPoint(x: (c[0].x + c[2].x) / 2, y: (c[0].y + c[2].y) / 2)
            if handle == 4 { gesture = .turn(frame: one.frame, before: one.mark, middle: middle, from: atan2(point.y - middle.y, point.x - middle.x)) }
            else {
                let held = one.mark.kind.directed ? one.mark.points[handle].applying(toView(one.frame)) : c[handle]
                gesture = .handle(frame: one.frame, before: one.mark, handle: handle, grip: CGPoint(x: point.x - held.x, y: point.y - held.y))
            }
            return redraw()
        }
        // What's selected is still in hand, whatever the tool.
        if tool != .pointer, tool != .eraser, let hit = hit(point, among: desk.selected) {
            if event.clickCount == 2, hit.mark.kind == .text { return write(on: hit.frame, hit.mark, new: false) }
            return hold(point, copying: event.modifierFlags.contains(.option))
        }
        if tool.kind != nil, offPhoto(point) { desk.selected = []; return }
        switch tool {
        case .pointer:
            let adds = event.modifierFlags.contains(.shift)
            if let hit = hit(point) {
                if event.clickCount == 2, hit.mark.kind == .text { return write(on: hit.frame, hit.mark, new: false) }
                if adds {
                    if desk.selected.contains(hit.mark.id) { desk.selected.remove(hit.mark.id); return } else { desk.selected.insert(hit.mark.id) }
                } else if !desk.selected.contains(hit.mark.id) { desk.selected = [hit.mark.id] }
                return hold(point, copying: event.modifierFlags.contains(.option))
            }
            if event.clickCount == 2 { return approach(at: point) }
            gesture = .marquee(start: point, kept: adds ? desk.selected : [], moved: false)
        case .eraser:
            gesture = .erase
            glass.faded = nil
            erase(point)
        case .draw(let kind) where kind.freehand:
            guard let frame = frame(at: sheet(point)) else { return }
            let to = toView(frame), press = pressure(event, speed: 0)
            var mark = SheetMark(kind: kind, seed: .random(in: 1...UInt32.max), ink: desk.options.ink, weight: nib(kind) / hypot(to.a, to.b), points: [point.applying(to.inverted())])
            mark.pressure = [press]
            desk.selected = []
            glass.lifted = [(frame, mark)]
            gesture = .line(frame: frame, last: point, time: event.timestamp, press: press)
        case .draw(.text):
            if let hit = hit(point), hit.mark.kind == .text { return write(on: hit.frame, hit.mark, new: false) }
            desk.selected = []
            gesture = .letters(start: point, moved: false)
        case .draw:
            desk.selected = []
            gesture = .element(start: point, id: UUID(), whole: event.modifierFlags.contains(.option), moved: false)
        }
    }

    /// Takes hold of what's selected; `copying`, of another of each.
    private func hold(_ point: CGPoint, copying: Bool) {
        gesture = .move(start: point, copies: copying ? Dictionary(uniqueKeysWithValues: desk.selected.map { ($0, UUID()) }) : nil, moved: false)
        NSCursor.closedHand.set()
        redraw()
    }

    override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        pointer = point
        modifiers = event.modifierFlags
        func away(_ start: CGPoint) -> CGFloat { hypot(point.x - start.x, point.y - start.y) }
        switch gesture {
        case .none: break
        case .pan(let last):
            pan(point.x - last.x, point.y - last.y); NSCursor.closedHand.set()
            gesture = .pan(last: point)
        case .line(let frame, let last, let time, let press):
            guard var mark = glass.lifted.first?.mark else { return }
            // The hand's tremor is taken in: the line follows the pointer a little behind, and never by less than a point.
            let next = CGPoint(x: last.x + (point.x - last.x) * 0.62, y: last.y + (point.y - last.y) * 0.62)
            let far = hypot(next.x - last.x, next.y - last.y)
            guard far > 1.4 else { return }
            let speed = far / CGFloat(max(event.timestamp - time, 0.002))
            let pressed = press + (pressure(event, speed: speed) - press) * 0.25
            mark.points.append(next.applying(toView(frame).inverted()))
            mark.pressure.append(pressed)
            glass.lifted = [(frame, mark)]
            gesture = .line(frame: frame, last: next, time: event.timestamp, press: pressed)
        case .element(let start, let id, let whole, let moved):
            guard moved || away(start) > 3, let kind = desk.tool.kind, let one = element(kind, from: start, to: point, id: id, modifiers: event.modifierFlags) else { return }
            glass.lifted = [one]
            gesture = .element(start: start, id: id, whole: whole, moved: true)
        case .letters(let start, let moved):
            gesture = .letters(start: start, moved: moved || away(start) > 6)
        case .move(let start, let copies, let moved):
            guard moved || away(start) > 3 else { return }
            var dx = point.x - start.x, dy = point.y - start.y
            if event.modifierFlags.contains(.shift) { if abs(dx) > abs(dy) { dy = 0 } else { dx = 0 } }
            glass.lifted = selection.map { frame, mark in
                var mark = shifted(mark, on: frame, dx, dy)
                if let id = copies?[mark.id] { mark.id = id }
                return (frame, mark)
            }
            if !moved { needsDisplay = true }
            gesture = .move(start: start, copies: copies, moved: true)
        case .handle(let frame, let before, let handle, let grip):
            let p = CGPoint(x: point.x - grip.x, y: point.y - grip.y).applying(toView(frame).inverted())
            glass.lifted = [(frame, Self.resized(before, handle: handle, to: p, square: event.modifierFlags.contains(.shift), most: longest / hypot(place(frame).a, place(frame).b)))]
            glass.needsDisplay = true
        case .turn(let frame, let before, let middle, let from):
            let upright = before.turn + atan2(toView(frame).b, toView(frame).a)
            var turn = upright + atan2(point.y - middle.y, point.x - middle.x) - from
            // It settles upright and flat, and by twelfths with ⇧.
            let step: CGFloat = event.modifierFlags.contains(.shift) ? .pi / 12 : .pi / 2, near = (turn / step).rounded() * step
            if event.modifierFlags.contains(.shift) || abs(turn - near) < 0.05 { turn = near }
            glass.lifted = [(frame, Self.turned(before, by: turn - upright))]
            glass.needsDisplay = true
        case .marquee(let start, let kept, let moved):
            guard moved || away(start) > 3 else { return }
            gesture = .marquee(start: start, kept: kept, moved: true)
            let box = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
            let inside = shown.flatMap { index in marks[index].filter { SheetMarkDrawing.ink($0).bounds.applying(toView(index)).intersects(box) }.map(\.id) }
            let now = kept.union(inside)
            if now != desk.selected { desk.selected = now }
        case .erase: erase(point)
        case .size(let start, let scale, let element):
            pointer = start
            if let element, let kind = desk.tool.kind {
                let k = max(pow(2, (point.x - start.x) / 110), 8 / max(abs(element.width), abs(element.height)))
                desk.options[kind] = CGSize(width: element.width * k, height: element.height * k)
            } else { desk.options.scale = scale + Double(point.x - start.x) / 320 }
        }
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let ended = gesture, lifted = glass.lifted
        modifiers = event.modifierFlags
        gesture = .none
        glass.lifted = []
        hovering = false
        under = .nothing
        defer { redraw(); setCursor() }
        switch ended {
        case .none, .size, .pan: break
        case .line(let frame, _, _, let press):
            guard var mark = lifted.first?.mark else { return }
            // The line ends where the hand lifted.
            if mark.points.count > 1 { mark.points.append(point.applying(toView(frame).inverted())); mark.pressure.append(press) }
            add([(frame, mark)], name: mark.kind == .brush ? "Brush Stroke" : "Pencil Line")
        case .element(let start, let id, let whole, let moved):
            guard let kind = desk.tool.kind, let one = moved ? lifted.first : next(kind, at: start, whole: whole, id: id) else { return }
            if moved { remember(one) }
            desk.laid(kind)
            add([one], name: kind.title, drawn: !moved)
            desk.selected = [id]
        case .letters(let start, let moved):
            guard let frame = frame(at: sheet(start)) else { return }
            var high = size(.text, on: frame).height, top = start.y - high / 2
            if moved { high = max(abs(point.y - start.y), 8); top = min(start.y, point.y); desk.options[.text] = CGSize(width: 0, height: high) }
            let left = moved ? min(start.x, point.x) : start.x, size = InkLetters.size("")
            write(on: frame, made(.text, from: CGPoint(x: left, y: top), to: CGPoint(x: left + size.width * high, y: top + high), on: frame), new: true)
        case .move(_, let copies, let moved):
            guard moved else { return }
            if let copies { add(lifted, name: "Duplicate Annotation", moving: true); desk.selected = Set(copies.values) } else { put(lifted, name: "Move Annotation") }
        case .handle(let frame, let before, _, _):
            put(lifted, name: "Resize Annotation")
            if let one = lifted.first, one.mark != before, desk.tool.kind == before.kind { remember((frame, one.mark)) }
        case .turn: put(lifted, name: "Turn Annotation")
        case .marquee(_, let kept, let moved):
            guard !moved else { return }
            desk.selected = kept
            if alone == nil, let index = layout.index(at: sheet(point)), index < files.count { model.click(files[index].url) }
        case .erase:
            let gone = glass.erased
            glass.erased = []
            remove(gone, name: "Erase")
        }
    }

    /// Lets go of what's under way, leaving the sheet as it was.
    private func cancel() {
        endTyping()
        gesture = .none
        thickened = nil
        glass.lifted = []; glass.erased = []; glass.faded = nil
    }

    /// The same drawing, that much further in the view.
    private func shifted(_ mark: SheetMark, on frame: Int, _ dx: CGFloat, _ dy: CGFloat) -> SheetMark {
        let back = toView(frame).inverted(), a = CGPoint.zero.applying(back), b = CGPoint(x: dx, y: dy).applying(back)
        return mark.applying(CGAffineTransform(translationX: b.x - a.x, y: b.y - a.y))
    }

    /// A drawing with one of its handles brought to `p`: an end moved, or its box stretched from the opposite corner. A
    /// line drawn by hand and a text keep their proportions. Nothing gets longer than `most`.
    static func resized(_ mark: SheetMark, handle: Int, to p: CGPoint, square: Bool, most: CGFloat = .infinity) -> SheetMark {
        var mark = mark
        if mark.kind.directed {
            guard mark.points.indices.contains(handle), mark.points.count == 2 else { return mark }
            let other = mark.points[1 - handle]
            var p = p
            if square {
                let turn = (atan2(p.y - other.y, p.x - other.x) / (.pi / 12)).rounded() * (.pi / 12), far = hypot(p.x - other.x, p.y - other.y)
                p = CGPoint(x: other.x + cos(turn) * far, y: other.y + sin(turn) * far)
            }
            let far = hypot(p.x - other.x, p.y - other.y), k = most / max(far, 1e-6)
            mark.points[handle] = far <= most ? p : CGPoint(x: other.x + (p.x - other.x) * k, y: other.y + (p.y - other.y) * k)
            return mark
        }
        let box = box(mark), spin = mark.spin, p = p.applying(spin.inverted())
        let corners = [CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY), CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)]
        let fixed = corners[(handle + 2) % 4], held = corners[handle]
        let w = held.x - fixed.x, h = held.y - fixed.y, least: CGFloat = 0.004, whole = mark.kind.freehand || mark.kind == .text
        var kx = abs(w) < 1e-6 ? 1 : (p.x - fixed.x) / w, ky = abs(h) < 1e-6 ? 1 : (p.y - fixed.y) / h
        if whole || square { kx = max(kx, ky); ky = kx }
        kx = max(kx, least / max(abs(w), 1e-6)); ky = max(ky, least / max(abs(h), 1e-6))
        if whole { kx = max(kx, ky); ky = kx }
        // What's drawn by hand can already be longer: it then only gets smaller.
        let mostX = max(most / max(abs(w), 1e-6), 1), mostY = max(most / max(abs(h), 1e-6), 1)
        if whole || square { kx = min(kx, mostX, mostY); ky = min(ky, mostX, mostY) } else { kx = min(kx, mostX); ky = min(ky, mostY) }
        mark.points = mark.points.map { CGPoint(x: fixed.x + ($0.x - fixed.x) * kx, y: fixed.y + ($0.y - fixed.y) * ky) }
        guard mark.kind.boxed, mark.turn != 0 else { return mark }
        // Turned about its own middle, which has moved: the opposite corner stays where it's seen.
        let was = fixed.applying(spin), now = fixed.applying(mark.spin)
        return mark.applying(CGAffineTransform(translationX: was.x - now.x, y: was.y - now.y))
    }

    /// A drawing turned about its middle.
    static func turned(_ mark: SheetMark, by angle: CGFloat) -> SheetMark {
        let box = box(mark)
        return mark.applying(CGAffineTransform(translationX: box.midX, y: box.midY).rotated(by: angle).translatedBy(x: -box.midX, y: -box.midY))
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

    /// New drawings, on their frames; `drawn`, each draws itself; `moving`, each goes to the frame it lies on.
    private func add(_ new: [Held], name: String, drawn drawsItself: Bool = false, moving: Bool = false) {
        let new = new.filter { $0.frame < files.count && !$0.mark.points.isEmpty }
        if drawsItself, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            for one in new {
                let length = one.mark.strokes.reduce(0) { $0 + $1.length }
                glass.drawing.append((one.frame, one.mark, CACurrentMediaTime(), min(max(Double(length) * 0.4, 0.12), 0.35)))
            }
            run()
        }
        put(new, name: name, moving: moving)
    }

    /// The drawings lifted put down where they are, each on the frame it now lies on.
    private func put(_ lifted: [Held], name: String, moving: Bool = true) {
        var changes: [String: [SheetMark]] = [:]
        func list(_ frame: Int) -> [SheetMark] { changes[key(frame)] ?? drawn(frame) }
        for (frame, mark) in lifted {
            let ink = SheetMarkDrawing.ink(mark).bounds, place = place(frame)
            let anchor = mark.kind == .arrow ? mark.points[1] : CGPoint(x: ink.midX, y: ink.midY)
            // It changes frames only once it's off its own picture.
            let on = anchor.applying(place)
            let next = !moving || picture(frame).rect.contains(on) ? frame : self.frame(at: on) ?? frame
            if next == frame {
                var all = list(frame)
                if let index = all.firstIndex(where: { $0.id == mark.id }) { all[index] = mark } else { all.append(mark) }
                changes[key(frame)] = all
            } else {
                let there = place.concatenating(self.place(next).inverted())
                var moved = mark.applying(there)
                moved.weight *= hypot(there.a, there.b)
                changes[key(frame)] = list(frame).filter { $0.id != mark.id }
                changes[key(next)] = list(next) + [moved]
            }
        }
        change(name, changes)
    }

    private func remove(_ ids: Set<UUID>, name: String) {
        guard !ids.isEmpty else { return }
        var changes: [String: [SheetMark]] = [:]
        for index in files.indices {
            let before = drawn(index), after = before.filter { !ids.contains($0.id) }
            if after.count != before.count { changes[key(index)] = after }
        }
        change(name, changes)
    }

    func removeSelected() { let ids = desk.selected; desk.selected = []; remove(ids, name: "Delete Annotation") }

    /// Every drawing off a frame, or off all those shown.
    private func clear(_ frames: [Int]) {
        remove(Set(frames.flatMap { drawn($0).map(\.id) }), name: "Clear Annotations")
    }

    /// Changes what's selected (`only` of a kind), or the words being typed.
    func restyle(_ name: String, only kind: SheetMark.Kind? = nil, _ change: (inout SheetMark) -> Void) {
        if var typed = typing { change(&typed.mark); typing = typed; return glass.needsDisplay = true }
        guard idle else { return }
        put(selection.filter { kind == nil || $0.mark.kind == kind }.map { one in var mark = one.mark; change(&mark); return (one.frame, mark) }, name: name, moving: false)
    }

    /// The drawings whose line the bar is changing, as they were.
    private var thickened: (from: Double, marks: [Held])?
    func holdThickness() {
        thickened = (desk.options.scale, typing.map { [($0.frame, $0.mark)] } ?? selection)
        redraw()
    }
    func showThickness() {
        guard let thickened, !thickened.marks.isEmpty else { return glass.needsDisplay = true }
        let next = thickened.marks.map { frame, mark in
            var mark = mark
            mark.weight = mark.line * SheetMark.weight(desk.options.scale, kind: mark.kind, film: filmWidth) / SheetMark.weight(thickened.from, kind: mark.kind, film: filmWidth)
            return (frame, mark)
        }
        if typing != nil { typing?.mark.weight = next[0].1.weight } else { glass.lifted = next }
        redraw()
    }
    func keepThickness() {
        guard let held = thickened else { return }
        let lifted = glass.lifted
        thickened = nil
        if typing == nil, !held.marks.isEmpty { glass.lifted = []; put(lifted, name: "Annotation Thickness", moving: false) }
        redraw()
    }

    // MARK: Copies

    private static let clipboard = NSPasteboard.PasteboardType("be.jackfrom.qlicklab.annotations")
    private struct Clip: Codable { var frame: Int; var mark: SheetMark }

    @objc func copy(_ sender: Any?) {
        guard !desk.selected.isEmpty else { return pass(#selector(copy(_:)), sender) }
        guard let data = try? JSONEncoder().encode(selection.map { Clip(frame: $0.frame, mark: $0.mark) }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: Self.clipboard)
    }
    @objc func cut(_ sender: Any?) { copy(sender); removeSelected() }

    private var copied: [Clip] {
        NSPasteboard.general.data(forType: Self.clipboard).flatMap { try? JSONDecoder().decode([Clip].self, from: $0) } ?? []
    }

    /// Drawings from one photograph are laid at the same place on the one under the pointer or seen from close; from
    /// several, or on the same one again, beside themselves.
    @objc func paste(_ sender: Any?) {
        let clips = copied.filter { $0.frame < files.count }
        guard let first = clips.first else { return pass(#selector(paste(_:)), sender) }
        let here = near ?? (hovering ? layout.index(at: sheet(pointer)) : nil), one = clips.allSatisfy { $0.frame == first.frame }
        repeated(clips.map { ($0.frame, $0.mark) }, to: one ? here.flatMap { $0 < files.count ? $0 : nil } : nil, name: "Paste Annotation")
    }

    private func duplicate() { repeated(selection, to: nil, name: "Duplicate Annotation") }

    private func repeated(_ list: [Held], to target: Int?, name: String) {
        let new = list.map { frame, mark -> Held in
            let next = target ?? frame
            var mark = mark
            if next != frame {
                // At the same place as seen on the strip, whichever way each photograph lies.
                let from = picture(frame).rect, to = picture(next).rect, k = max(to.width, to.height) / max(from.width, from.height, 1)
                let over = CGAffineTransform(translationX: to.midX, y: to.midY).scaledBy(x: k, y: k).translatedBy(x: -from.midX, y: -from.midY)
                mark = mark.applying(place(frame).concatenating(over).concatenating(place(next).inverted()))
            }
            // Beside the one that's already there.
            let taken = drawn(next).contains { $0.kind == mark.kind && $0.points.count == mark.points.count && zip($0.points, mark.points).allSatisfy { hypot($0.x - $1.x, $0.y - $1.y) < 1e-4 } }
            return (next, (taken ? shifted(mark, on: next, 16, 16) : mark).copy)
        }
        guard !new.isEmpty else { return }
        add(new, name: name)
        desk.selected = Set(new.map(\.mark.id))
    }

    override func selectAll(_ sender: Any?) {
        // On the frame seen from close, or on the whole sheet.
        desk.tool = .pointer
        desk.selected = Set((near.map { marks[$0] } ?? marks.flatMap { $0 }).map(\.id))
    }
    @objc func deselectAll(_ sender: Any?) { desk.selected = [] }

    private func pass(_ action: Selector, _ sender: Any?) { _ = nextResponder?.tryToPerform(action, with: sender) }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(copy(_:)), #selector(cut(_:)): !desk.selected.isEmpty
        case #selector(paste(_:)): !copied.isEmpty
        case #selector(selectAll(_:)): marks.contains { !$0.isEmpty }
        case #selector(deselectAll(_:)): !desk.selected.isEmpty
        default: true
        }
    }

    // MARK: Words

    /// The words being typed: written on the sheet as they come, by a field that isn't seen.
    fileprivate var typing: (frame: Int, mark: SheetMark, before: SheetMark?, field: InkField)?

    private func write(on frame: Int, _ mark: SheetMark, new: Bool) {
        let field = InkField(frame: CGRect(origin: view(CGPoint(x: mark.box.midX, y: mark.box.midY).applying(place(frame))), size: CGSize(width: 2, height: 20)))
        field.string = mark.text
        field.changed = { [weak self, weak field] in
            guard let self, let field, var typed = self.typing else { return }
            typed.mark = typed.mark.saying(field.string)
            self.typing = typed
            field.blink = CACurrentMediaTime()
            self.glass.needsDisplay = true
        }
        field.ended = { [weak self] in self?.endTyping() }
        desk.selected = []
        typing = (frame, mark, new ? nil : mark, field)
        if new { desk.laid(.text) }
        glass.addSubview(field)
        window?.makeFirstResponder(field)
        field.selectedRange = NSRange(location: (mark.text as NSString).length, length: 0)
        redraw()
    }

    func endTyping() {
        guard let done = typing else { return }
        typing = nil
        if window?.firstResponder === done.field { window?.makeFirstResponder(self) }
        done.field.removeFromSuperview()
        redraw()
        guard done.frame < files.count else { return }
        let text = done.mark.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { if let before = done.before { remove([before.id], name: "Delete Annotation") }; return }
        let mark = text == done.mark.text ? done.mark : done.mark.saying(text)
        if mark != done.before { put([(done.frame, mark)], name: done.before == nil ? "Text" : "Edit Text", moving: false) }
        desk.selected = [mark.id]
    }

    /// Types into the words open, for the lab's automation.
    func type(_ text: String) { if let field = typing?.field { field.insertText(text, replacementRange: field.selectedRange()) } }

    /// The caret, from its top to its foot, and what's selected in the words, in the view.
    fileprivate var caret: (line: (CGPoint, CGPoint)?, chosen: [CGPoint])? {
        guard let typing else { return nil }
        let mark = typing.mark, k = mark.capital, to = mark.spin.concatenating(toView(typing.frame)), range = typing.field.selectedRange()
        func at(_ index: Int) -> CGPoint { InkLetters.caret(mark.text, after: String(decoding: Array(mark.text.utf16.prefix(index)), as: UTF16.self).count) }
        func edge(_ p: CGPoint) -> (CGPoint, CGPoint) {
            let x = mark.box.minX + p.x * k, y = mark.box.minY + p.y * k
            return (CGPoint(x: x, y: y - k * 0.12).applying(to), CGPoint(x: x, y: y + k * 1.12).applying(to))
        }
        let end = edge(at(NSMaxRange(range)))
        guard range.length > 0 else {
            let on = (CACurrentMediaTime() - typing.field.blink).truncatingRemainder(dividingBy: 1.06) < 0.6
            return (on ? end : nil, [])
        }
        let start = edge(at(range.location))
        return (nil, [start.0, end.0, end.1, start.1])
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
    override func smartMagnify(with event: NSEvent) { approach(at: convert(event.locationInWindow, from: nil)) }

    /// The keys are the room's before they're the menus'.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift]), typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if held == .command, typed == "d", !desk.selected.isEmpty { duplicate(); return true }
        if held.isDisjoint(with: [.command, .control, .option]), ["n", "[", "]"].contains(typed) || AnnotateTool.all.contains(where: { $0.key == typed }) { keyDown(with: event); return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return super.keyDown(with: event) }
        switch event.keyCode {
        case 49:
            if !event.isARepeat { spaceDown = true; spaceUsed = false; setCursor() }
            return
        case 53: return escape()
        case 36, 76: if let one = handled, one.mark.kind == .text { return write(on: one.frame, one.mark, new: false) }
        case 51, 117: if !desk.selected.isEmpty { return removeSelected() }
        case 123, 124, 125, 126:
            // With a tool in hand they go on to the next photograph; the pointer moves what it holds.
            if !desk.selected.isEmpty, desk.tool == .pointer || near == nil { return nudge(event) }
            if alone != nil { return step(event.keyCode == 123 || event.keyCode == 126 ? -1 : 1) }
            if desk.zoomed { return step(event.keyCode == 123 ? -1 : event.keyCode == 124 ? 1 : event.keyCode == 125 ? layout.columns : -layout.columns) }
        default:
            let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if let tool = AnnotateTool.all.first(where: { $0.key == typed }) {
                // The tray stays folded for a hand on the keys; N goes through the versions.
                desk.tool = tool; desk.showsVersions = false
                return
            }
            switch typed {
            case "n": return desk.another()
            case "[", "-": desk.thickness(desk.options.scale - AnnotateSize.step); return
            case "]", "+", "=": desk.thickness(desk.options.scale + AnnotateSize.step); return
            default: break
            }
        }
        super.keyDown(with: event)
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        modifiers = event.modifierFlags
        look()
    }

    override func keyUp(with event: NSEvent) {
        guard event.keyCode == 49, spaceDown else { return super.keyUp(with: event) }
        spaceDown = false
        // Space alone takes the photograph under the pointer, and puts it back; held, it's the hand.
        if !spaceUsed { toggle(at: pointer == .zero ? CGPoint(x: area.midX, y: area.midY) : pointer) }
        setCursor()
    }

    override func resignFirstResponder() -> Bool { spaceDown = false; modifiers = []; return super.resignFirstResponder() }

    /// One step back at a time: what's under way, the selection, the tool, the frame, then the room.
    private func escape() {
        if !idle { cancel(); return sync() }
        if desk.showsVersions { desk.showsVersions = false; return }
        if !desk.selected.isEmpty { desk.selected = [] }
        else if desk.tool != .pointer { desk.tool = .pointer }
        else if alone != nil { showSheet() }
        else if desk.zoomed { flyHome() }
        else { lab.show(.contactSheet) }
    }

    private func nudge(_ event: NSEvent) {
        let far: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        let by = switch event.keyCode { case 123: CGPoint(x: -far, y: 0); case 124: CGPoint(x: far, y: 0); case 125: CGPoint(x: 0, y: far); default: CGPoint(x: 0, y: -far) }
        put(selection.map { frame, mark in (frame, shifted(mark, on: frame, by.x, by.y)) }, name: "Move Annotation")
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        // ⌃⌥ with a tool in hand is the size drag, not a right-click.
        if event.type == .leftMouseDown, event.modifierFlags.contains([.control, .option]), desk.tool.kind != nil { return nil }
        endTyping()
        let point = convert(event.locationInWindow, from: nil)
        guard let index = frame(at: sheet(point)), index < files.count else { return nil }
        let menu = NSMenu()
        menu.appearance = NSAppearance(named: .darkAqua)
        if let hit = hit(point) {
            if !desk.selected.contains(hit.mark.id) { desk.tool = .pointer; desk.selected = [hit.mark.id] }
            if hit.mark.kind == .text { menu.addItem(ClosureMenuItem("Edit Text") { [weak self] in self?.write(on: hit.frame, hit.mark, new: false) }) }
            else if !hit.mark.kind.freehand { menu.addItem(ClosureMenuItem("Another Version") { [weak self] in self?.desk.another() }) }
            menu.addItem(ClosureMenuItem("Duplicate") { [weak self] in self?.duplicate() })
            menu.addItem(ClosureMenuItem("Delete") { [weak self] in self?.removeSelected() })
            menu.addItem(.separator())
        }
        menu.addItem(ClosureMenuItem(alone != nil ? "Show Sheet" : "Show Photo") { [weak self] in self?.toggle(at: point) })
        if alone == nil {
            menu.addItem(ClosureMenuItem(desk.zoomed ? "Whole Sheet" : "Zoom to Frame") { [weak self] in
                guard let self else { return }
                if self.desk.zoomed { self.flyHome() } else { self.fly(to: index) }
            })
        }
        menu.addItem(ClosureMenuItem("Open in Develop") { [weak self] in
            guard let self else { return }
            self.model.click(self.files[index].url)
            self.lab.show(.develop)
        })
        menu.addItem(.separator())
        menu.autoenablesItems = false
        let one = ClosureMenuItem(alone != nil ? "Clear Photo" : "Clear Frame") { [weak self] in self?.clear([index]) }
        one.isEnabled = !marks[index].isEmpty
        menu.addItem(one)
        guard alone == nil else { return menu }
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
        modifiers = event.modifierFlags
        hovering = isUnderPointer
        look()
    }

    /// The pointer at a point of the window, for the lab's automation.
    func hover(at point: CGPoint, _ flags: NSEvent.ModifierFlags = []) { pointer = convert(point, from: nil); modifiers = flags; hovering = true; look() }

    /// What's under the pointer shows it can be taken, or what would be laid there.
    private func look() {
        guard idle else { return }
        var now = Under.nothing
        if hovering, typing == nil, !spaceDown {
            if let handle = handle(at: pointer) { now = .handle(handle) }
            else if tool == .pointer { now = hit(pointer).map { .drawing($0.mark.id) } ?? .nothing }
            else if tool != .eraser { now = hit(pointer, among: desk.selected).map { .drawing($0.mark.id) } ?? .nothing }
        }
        under = now
        let faded = hovering && tool == .eraser ? hit(pointer, reach: 7) : nil
        if faded?.mark.id != glass.faded?.mark.id { glass.faded = faded; needsDisplay = true }
        glass.needsDisplay = true
        setCursor()
    }
    /// The drawing under the pointer that a press would select.
    fileprivate var offered: Held? {
        guard idle, case .drawing(let id) = under, !desk.selected.contains(id) else { return nil }
        for index in marks.indices { if let mark = marks[index].first(where: { $0.id == id }) { return (index, mark) } }
        return nil
    }

    override func mouseExited(with event: NSEvent) { hovering = false; look() }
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
        if typing != nil { return .iBeam }
        switch under {
        case .handle(4): return .openHand
        case .handle: return .crosshair
        case .drawing(let id): if desk.selected.contains(id) { return .openHand }
        case .nothing: if tool.kind != nil, offPhoto(pointer) { return .arrow }
        }
        switch tool {
        case .pointer: return .arrow
        case .eraser: return Self.ring(14)
        case .draw(let kind) where kind.freehand && nib(kind) <= Self.widestCursor: return Self.ring(nib(kind))
        case .draw(.text): return .iBeam
        case .draw: return .crosshair
        }
    }

    /// The largest nib the pointer itself shows; a broader one is drawn on the glass.
    private static let widestCursor: CGFloat = 90

    /// What a click would lay under the pointer; in the middle of the view while the bar changes the line.
    fileprivate var ghost: Held? {
        guard let kind = tool.kind, !kind.freehand, kind != .text, layout.count > 0, !files.isEmpty, !spaceDown, typing == nil else { return nil }
        switch gesture {
        case .none:
            if desk.sizing { return desk.selected.isEmpty ? next(kind, at: CGPoint(x: area.midX, y: area.midY), whole: false) : nil }
            guard hovering, under == .nothing, !offPhoto(pointer) else { return nil }
            return next(kind, at: pointer, whole: modifiers.contains(.option))
        case .size: return next(kind, at: pointer, whole: false)
        case .element(let start, _, let whole, let moved): return moved ? nil : next(kind, at: start, whole: whole)
        default: return nil
        }
    }

    /// How large the tool in hand draws, in hairlines: the nib too broad for the pointer, the height of the letters.
    fileprivate var outline: CGPath? {
        if case .marquee(let start, _, true) = gesture {
            return CGPath(rect: CGRect(x: min(start.x, pointer.x), y: min(start.y, pointer.y), width: abs(start.x - pointer.x), height: abs(start.y - pointer.y)), transform: nil)
        }
        guard let kind = tool.kind, layout.count > 0, !files.isEmpty, !spaceDown, typing == nil else { return nil }
        var at = pointer, always = false
        switch gesture {
        case .none:
            if desk.sizing { guard desk.selected.isEmpty else { return nil }; at = CGPoint(x: area.midX, y: area.midY); always = true } else if !hovering || offPhoto(pointer) { return nil }
        case .size: always = true
        case .letters(let start, true): return CGPath(rect: CGRect(x: min(start.x, at.x), y: min(start.y, at.y), width: max(abs(at.x - start.x), 1), height: abs(at.y - start.y)), transform: nil)
        case .line, .letters: break
        default: return nil
        }
        let path = CGMutablePath()
        if kind.freehand {
            let d = nib(kind)
            guard always || d > Self.widestCursor else { return nil }
            path.addEllipse(in: CGRect(x: at.x - d / 2, y: at.y - d / 2, width: d, height: d))
        } else if kind == .text, under == .nothing, let frame = frame(at: sheet(at)) {
            let h = size(.text, on: frame).height
            path.addLines(between: [CGPoint(x: at.x, y: at.y - h / 2), CGPoint(x: at.x, y: at.y + h / 2)])
        } else { return nil }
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

/// What's under the hand, over the sheet: the line being drawn, what a click would lay, an element drawing itself, the
/// selection and its handles.
@MainActor final class AnnotateGlass: NSView {
    weak var canvas: AnnotateCanvas?
    /// The drawings in the hand, as they are now.
    var lifted: [AnnotateCanvas.Held] = []
    /// The elements just laid, drawing themselves.
    var drawing: [(frame: Int, mark: SheetMark, start: CFTimeInterval, duration: CFTimeInterval)] = []
    var erased: Set<UUID> = []
    /// The drawing the eraser would take.
    var faded: AnnotateCanvas.Held?
    /// The last ghost's ink: the same drawing follows the pointer.
    private var ghost: (mark: SheetMark, ink: SheetMarkDrawing.Ink)?

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// The sheet leaves these to the glass.
    func holds(_ id: UUID) -> Bool {
        erased.contains(id) || faded?.mark.id == id || lifted.contains { $0.mark.id == id } || drawing.contains { $0.mark.id == id } || canvas?.typing?.mark.id == id
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let canvas else { return }
        context.saveGState()
        context.concatenate(canvas.toView)
        let now = CACurrentMediaTime()
        for one in drawing where one.frame < canvas.files.count {
            let t = CGFloat(min(max((now - one.start) / one.duration, 0), 1))
            SheetMarkDrawing.draw(one.mark, progress: 1 - pow(1 - t, 1.6), at: canvas.place(one.frame), in: context)
        }
        for one in lifted + (canvas.typing.map { [($0.frame, $0.mark)] } ?? []) where one.frame < canvas.files.count {
            SheetMarkDrawing.draw(one.mark, progress: 1, at: canvas.place(one.frame), in: context)
        }
        if let faded, faded.frame < canvas.files.count { faint(SheetMarkDrawing.ink(faded.mark), faded, .identity, 0.3, context) }
        if let next = canvas.ghost {
            // Its ink is made about its first point, and carried from there.
            let p = next.mark.points[0]
            var still = next.mark.applying(CGAffineTransform(translationX: -p.x, y: -p.y))
            if let ghost, same(ghost.mark, still) { still = ghost.mark } else { ghost = (still, SheetMarkDrawing.Ink(still, plain: false)) }
            let q = still.points[0]
            if let ghost { faint(ghost.ink, next, CGAffineTransform(translationX: p.x - q.x, y: p.y - q.y), 0.42, context) }
        }
        context.restoreGState()
        if let outline = canvas.outline { context.addPath(outline); hairline(context) }
        if let caret = canvas.caret {
            if let line = caret.line { context.addLines(between: [line.0, line.1]); hairline(context) }
            if !caret.chosen.isEmpty { context.addLines(between: caret.chosen); context.closePath(); hairline(context) }
        }
        if let one = canvas.offered { frame(one, canvas, context) }
        guard canvas.typing == nil else { return }
        let selection = canvas.selection.map { one in lifted.first { $0.mark.id == one.mark.id } ?? one }
        let handled = canvas.handled != nil
        for one in selection where one.frame < canvas.files.count {
            if !one.mark.kind.directed || !handled { frame(one, canvas, context) }
            guard handled else { continue }
            let handles = canvas.handles(one.frame, one.mark)
            if handles.count == 5 {
                let top = CGPoint(x: (handles[0].x + handles[1].x) / 2, y: (handles[0].y + handles[1].y) / 2)
                context.addLines(between: [top, handles[4]]); hairline(context)
            }
            for p in handles {
                let dot = CGRect(x: p.x - 3.5, y: p.y - 3.5, width: 7, height: 7)
                context.setFillColor(CGColor(gray: 1, alpha: 1)); context.fillEllipse(in: dot)
                context.setStrokeColor(CGColor(gray: 0, alpha: 0.85)); context.setLineWidth(1); context.strokeEllipse(in: dot)
            }
        }
    }

    /// The same drawing, to what no eye can tell.
    private func same(_ a: SheetMark, _ b: SheetMark) -> Bool {
        a.kind == b.kind && a.variant == b.variant && a.seed == b.seed && a.ink == b.ink && abs(a.turn - b.turn) < 1e-6 && abs(a.weight - b.weight) < 1e-7
            && zip(a.points, b.points).allSatisfy { abs($0.x - $1.x) < 1e-6 && abs($0.y - $1.y) < 1e-6 }
    }

    private func faint(_ ink: SheetMarkDrawing.Ink, _ one: AnnotateCanvas.Held, _ moved: CGAffineTransform, _ alpha: CGFloat, _ context: CGContext) {
        guard let canvas else { return }
        let place = moved.concatenating(canvas.place(one.frame))
        context.saveGState()
        context.clip(to: ink.bounds.applying(place).insetBy(dx: -2, dy: -2))
        context.setAlpha(alpha)
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        SheetMarkDrawing.fill(ink.paths, one.mark.ink, at: place, in: context)
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// The hairline round a drawing, or along one with two ends.
    private func frame(_ one: AnnotateCanvas.Held, _ canvas: AnnotateCanvas, _ context: CGContext) {
        guard one.frame < canvas.files.count else { return }
        if one.mark.kind.directed {
            let to = canvas.place(one.frame).concatenating(canvas.toView), box = SheetMarkDrawing.ink(one.mark).bounds.applying(to)
            context.addRect(box.insetBy(dx: -3, dy: -3))
        } else { context.addLines(between: Array(canvas.handles(one.frame, one.mark).prefix(4))); context.closePath() }
        hairline(context)
    }

    private func hairline(_ context: CGContext) {
        guard let path = context.path else { return }
        context.setStrokeColor(CGColor(gray: 1, alpha: 0.7)); context.setLineWidth(2.5); context.strokePath()
        context.addPath(path)
        context.setStrokeColor(CGColor(gray: 0, alpha: 0.85)); context.setLineWidth(0.75); context.strokePath()
    }
}

/// Takes what's typed, accents, corrections and all, and shows nothing: the sheet writes it.
@MainActor final class InkField: NSTextView {
    var changed: () -> Void = {}, ended: () -> Void = {}
    /// When the caret last moved: it's lit then, and blinks from there.
    var blink = CACurrentMediaTime()
    private let own = UndoManager()
    private var timer: Timer?

    override var undoManager: UndoManager? { own }

    override convenience init(frame: CGRect) {
        let storage = NSTextStorage(), layout = NSLayoutManager(), container = NSTextContainer(size: CGSize(width: 10_000, height: 10_000))
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        self.init(frame: frame, textContainer: container)
        kept = storage
        alphaValue = 0
        isRichText = false
        allowsUndo = true
        isAutomaticQuoteSubstitutionEnabled = false; isAutomaticDashSubstitutionEnabled = false
        isAutomaticSpellingCorrectionEnabled = false; isAutomaticTextReplacementEnabled = false; isContinuousSpellCheckingEnabled = false
    }
    /// A text view doesn't hold what it writes in.
    private var kept: NSTextStorage?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        timer?.invalidate(); timer = nil
        guard window != nil else { return }
        let timer = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.superview?.needsDisplay = true } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    override func didChangeText() { super.didChangeText(); changed() }
    override func setSelectedRange(_ range: NSRange, affinity: NSSelectionAffinity, stillSelecting: Bool) {
        super.setSelectedRange(range, affinity: affinity, stillSelecting: stillSelecting)
        blink = CACurrentMediaTime()
        superview?.needsDisplay = true
    }
    /// Return ends the words; with ⇧ or ⌥, it starts another line.
    override func insertNewline(_ sender: Any?) {
        if NSApp.currentEvent?.modifierFlags.isDisjoint(with: [.shift, .option]) == false { insertText("\n", replacementRange: selectedRange()) } else { ended() }
    }
    override func insertTab(_ sender: Any?) { ended() }
    override func cancelOperation(_ sender: Any?) { ended() }
    override func resignFirstResponder() -> Bool {
        let gone = super.resignFirstResponder()
        if gone { DispatchQueue.main.async { [weak self] in self?.ended() } }
        return gone
    }
}
