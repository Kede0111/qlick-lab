// Qlick Lab — GPL-3.0-only.
import AppKit
import Observation

/// The Annotate tool's sheet of glass, laid over the photographs where they already are: the contact sheet, or the
/// photograph open in Develop. It shows nothing of its own but what's drawn, and only knows where each picture lies.
///
/// A drawing is the photograph's, so it's the same in both. Scrolling and zooming stay the view's underneath. What's
/// under the hand (the line being drawn, an element being sized, the selection) is on a second glass (`AnnotateGlass`),
/// so following the mouse redraws nothing else.
@MainActor final class AnnotateCanvas: NSView, NSMenuItemValidation {
    let model: EditorModel
    let lab: LabState
    private var desk: AnnotateDesk { lab.annotateDesk }
    /// Laid over Develop's photograph; else over the contact sheet.
    let single: Bool

    /// The photographs under the glass: the sheet's, or the one in Develop.
    private(set) var files: [URL] = []
    /// What's drawn on each.
    private var marks: [[SheetMark]] = []
    private var tracking = 0
    fileprivate let glass = AnnotateGlass()
    private var timer: Timer?

    init(model: EditorModel, single: Bool) {
        self.model = model
        self.single = single
        lab = model.lab
        super.init(frame: .zero)
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        clipsToBounds = true
        setAccessibilityLabel("Annotations")
        glass.canvas = self
        glass.autoresizingMask = [.width, .height]
        addSubview(glass)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // MARK: What it's laid over

    private var sheet: ContactSheetView? { single ? nil : lab.sheetView }
    private var photograph: PhotographView? { single ? model.canvasScale.view?.documentView as? PhotographView : nil }

    /// A Box's shelf, over its photographs, keeps its clicks.
    override func hitTest(_ point: NSPoint) -> NSView? {
        let hit = super.hitTest(point)
        guard hit != nil, idle, let sheet, let superview else { return hit }
        return sheet.shelfFrame.map { convert($0, from: sheet).contains(convert(point, from: superview)) } == true ? nil : hit
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        tracking += 1
        if single, window != nil || desk.canvas === self { model.canvasScale.placed = window == nil ? nil : { [weak self] in self?.follow() } }
        guard window != nil else {
            timer?.invalidate(); timer = nil
            return
        }
        track(tracking)
    }

    private func track(_ token: Int) {
        guard token == tracking, window != nil else { return }
        withObservationTracking { sync() } onChange: { [weak self] in
            Task { @MainActor in self?.track(token) }
        }
    }

    private func sync() {
        if single { _ = model.sourceItem } else { _ = lab.frames }
        _ = lab.projects.annotations
        _ = desk.tool
        _ = desk.selected
        _ = desk.coming
        _ = desk.options
        follow()
    }

    /// The view underneath has moved, or shows other photographs.
    func follow() {
        let now = single ? model.sourceItem.map { [$0] } ?? [] : sheet?.files.map(\.url) ?? []
        if now != files {
            cancel()
            files = now
        }
        readMarks()
        let standing = Set(marks.joined().map(\.id))
        if !desk.selected.isSubset(of: standing) { DispatchQueue.main.async { [weak self] in self?.desk.selected.formIntersection(standing) } }
        redraw()
        setCursor()
    }

    private func readMarks() {
        marks = lab.projects.annotations.isEmpty ? Array(repeating: [], count: files.count) : files.map { lab.projects.annotations(on: $0) }
    }

    /// Whether what's drawn on any of these photographs is in view here.
    func shows(_ keys: some Collection<String>) -> Bool { files.contains { keys.contains(ProjectStore.annotationKey($0)) } }

    /// Changes the drawings, there at once for whatever the hand does next.
    private func change(_ name: String, _ changes: [String: [SheetMark]]) {
        lab.annotate(name, changes)
        readMarks()
    }

    private func redraw() { needsDisplay = true; glass.needsDisplay = true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        redraw()
    }

    // MARK: Places

    /// Where a photograph's picture lies on the glass, and whether it's on its side.
    func picture(_ index: Int) -> (rect: CGRect, turned: Bool) {
        if let photograph { return (convert(photograph.bounds, from: photograph), false) }
        guard let sheet, index < sheet.layout.count else { return (.zero, false) }
        let (rect, turned) = sheet.picture(index)
        return (convert(rect, from: sheet), turned)
    }

    /// From a photograph's own space to the glass.
    fileprivate func place(_ index: Int) -> CGAffineTransform {
        let (rect, turned) = picture(index)
        return SheetMarkDrawing.place(rect.isEmpty ? CGRect(x: 0, y: 0, width: 1, height: 1) : rect, turned: turned)
    }

    /// A photograph's long side here.
    private var long: CGFloat {
        if let photograph { let size = convert(photograph.bounds, from: photograph).size; return max(size.width, size.height, 1) }
        return max(sheet?.layout.long ?? 1, 1)
    }
    /// The film's width, in a frame's long side: 35 mm over 36. The thickest line reaches across it.
    private static let filmWidth: CGFloat = 35.0 / 36
    /// The longest anything drawn between two points can be: a strip of six.
    private var longest: CGFloat { long * 6.5 }
    private var ready: Bool { !files.isEmpty && marks.count == files.count && (photograph != nil || files.count == sheet?.layout.count) }

    /// The photograph a point is on, bands included.
    private func index(at point: CGPoint) -> Int? {
        if single { return files.isEmpty ? nil : 0 }
        guard let sheet else { return nil }
        return sheet.layout.index(at: convert(point, to: sheet)).flatMap { $0 < files.count ? $0 : nil }
    }

    private func away(_ index: Int, _ point: CGPoint) -> CGFloat {
        let rect = picture(index).rect
        return hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }

    /// The photograph a point is on, or the nearest.
    func frame(at point: CGPoint) -> Int? {
        guard ready else { return nil }
        return index(at: point) ?? files.indices.min { away($0, point) < away($1, point) }
    }

    /// Away from every photograph, nothing begins: on the sheet past the film's edge, in Develop past the print's.
    private func offPhoto(_ point: CGPoint) -> Bool {
        guard let frame = frame(at: point) else { return true }
        return away(frame, point) > long * (single ? SheetMarkDrawing.margin : 0.3)
    }

    /// Where a fraction of a photograph's picture (from its top left, as it lies) is in the window, for the lab's automation.
    func windowPoint(frame index: Int, _ u: CGFloat, _ v: CGFloat) -> CGPoint? {
        guard files.indices.contains(index) else { return nil }
        let rect = picture(index).rect
        return convert(CGPoint(x: rect.minX + rect.width * u, y: rect.minY + rect.height * v), to: nil)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, ready else { return }
        clip(context)
        for index in files.indices where !marks[index].isEmpty {
            SheetMarkDrawing.draw(marks[index].filter { !glass.holds($0.id) }, at: place(index), clip: dirtyRect, in: context)
        }
    }

    /// In Develop, what's drawn stops a little past the print, as when the tool is down.
    fileprivate func clip(_ context: CGContext) {
        guard single else { return }
        let far = -long * SheetMarkDrawing.margin
        context.clip(to: picture(0).rect.insetBy(dx: far, dy: far))
    }

    // MARK: Time

    private func run() {
        guard timer == nil else { return }
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func tick() {
        let now = CACurrentMediaTime(), before = glass.drawing.count
        glass.drawing.removeAll { now - $0.start >= $0.duration }
        if glass.drawing.count != before { needsDisplay = true }
        glass.needsDisplay = true
        if glass.drawing.isEmpty { timer?.invalidate(); timer = nil }
    }

    // MARK: The hand

    private enum Gesture {
        case none
        /// Space held in Develop: the photograph is dragged about.
        case pan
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
    private var spaceDown: Bool { single && model.canvasScale.spaceHeld }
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
        return marks.indices.flatMap { index in marks[index].filter { desk.selected.contains($0.id) }.map { (index, $0) } }
    }
    typealias Held = (frame: Int, mark: SheetMark)

    /// The drawing under a point of the view, the last drawn first.
    private func hit(_ point: CGPoint, reach: CGFloat = 6, among ids: Set<UUID>? = nil) -> Held? {
        guard ready else { return nil }
        for index in files.indices.reversed() where !marks[index].isEmpty {
            let place = place(index), long = hypot(place.a, place.b)
            let p = point.applying(place.inverted())
            for mark in marks[index].reversed() where ids?.contains(mark.id) ?? true && SheetMarkDrawing.ink(mark).bounds.insetBy(dx: -reach / long, dy: -reach / long).contains(p) {
                if SheetMarkDrawing.distance(mark, to: p) * long <= reach { return (index, mark) }
            }
        }
        return nil
    }

    /// The corners of a drawing in the view, from its own top left.
    fileprivate func corners(_ frame: Int, _ mark: SheetMark) -> [CGPoint] {
        let r = Self.box(mark), to = mark.spin.concatenating(place(frame))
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
            let a = mark.points[0].applying(place(frame)), b = mark.points[1].applying(place(frame))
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
        let seen = long, t = CGFloat(desk.options.scale)
        let near = pow(min(240 / max(seen, 1), 1), 0.45 * (1 - t * t * t))
        let small = kind.freehand || kind == .text ? 1 : pow(min(extent / 90, 1), 0.5)
        return SheetMark.weight(desk.options.scale, kind: kind, film: Self.filmWidth) * seen * near * small
    }

    /// The size a click lays an element at, on the view: the last one drawn, never past the photograph's edges.
    private func size(_ kind: SheetMark.Kind, on frame: Int) -> CGSize {
        let picture = picture(frame).rect, far = min(max(long * 0.24, 34), 130)
        let usual: CGSize = switch kind {
        case .arrow: CGSize(width: far * 0.8, height: -far * 0.6)
        case .line: CGSize(width: far * 1.2, height: 0)
        case .frame: CGSize(width: far * 1.2, height: far * 0.8)
        case .ring: CGSize(width: far, height: far * 0.86)
        case .block: CGSize(width: far * 1.2, height: far * 0.55)
        case .scribble: CGSize(width: far * 1.1, height: far * 0.7)
        case .text: CGSize(width: 0, height: min(max(long * 0.07, 14), 30))
        default: CGSize(width: far * 0.75, height: far * 0.75)
        }
        let size = desk.options[kind] ?? usual
        let k = min(picture.width * 0.94 / max(abs(size.width), 1), picture.height * 0.94 / max(abs(size.height), 1), 1)
        return CGSize(width: size.width * k, height: size.height * k)
    }

    /// An element of a kind as it comes next, from `a` to `b` of the view, in the space of `frame`. It stands upright as
    /// seen, whichever way its photograph lies.
    private func made(_ kind: SheetMark.Kind, from a: CGPoint, to b: CGPoint, on frame: Int, id: UUID = UUID()) -> SheetMark {
        let coming = desk.upcoming(kind), to = place(frame), back = to.inverted(), unit = hypot(to.a, to.b)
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
        guard let frame = frame(at: point) else { return nil }
        if whole, kind.boxed {
            let r = picture(frame).rect.insetBy(dx: long * 0.025, dy: long * 0.025)
            return (frame, made(kind, from: r.origin, to: CGPoint(x: r.maxX, y: r.maxY), on: frame, id: id))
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
        let most = longest, middle = modifiers.contains(.option) && kind != .arrow, times: CGFloat = middle ? 2 : 1
        let k = min(most / max(kind.directed ? hypot(dx, dy) * times : max(abs(dx), abs(dy)) * times, 1e-6), 1)
        dx *= k; dy *= k
        let a = middle ? CGPoint(x: start.x - dx, y: start.y - dy) : start, b = CGPoint(x: start.x + dx, y: start.y + dy)
        guard let frame = frame(at: kind == .arrow ? b : CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2)) else { return nil }
        return (frame, made(kind, from: a, to: b, on: frame, id: id))
    }

    /// The size just drawn is the next one's.
    private func remember(_ one: Held) {
        let to = place(one.frame), unit = hypot(to.a, to.b), mark = one.mark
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
        // A press away from the words being typed keeps them, and does nothing else.
        if typing != nil { endTyping(); return }
        window?.makeFirstResponder(self)
        guard ready else { return }
        if desk.showsVersions { desk.showsVersions = false }
        if let kind = desk.tool.kind, event.modifierFlags.contains([.control, .option]) {
            gesture = .size(start: point, scale: desk.options.scale, element: kind.freehand ? nil : size(kind, on: frame(at: point) ?? 0))
            return
        }
        if spaceDown { gesture = .pan; photograph?.mouseDown(with: event); return }
        if let one = handled, let handle = handle(at: point) {
            glass.lifted = [one]
            let c = corners(one.frame, one.mark), middle = CGPoint(x: (c[0].x + c[2].x) / 2, y: (c[0].y + c[2].y) / 2)
            if handle == 4 { gesture = .turn(frame: one.frame, before: one.mark, middle: middle, from: atan2(point.y - middle.y, point.x - middle.x)) }
            else {
                let held = one.mark.kind.directed ? one.mark.points[handle].applying(place(one.frame)) : c[handle]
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
            if event.clickCount == 2 { return open(point) }
            gesture = .marquee(start: point, kept: adds ? desk.selected : [], moved: false)
        case .eraser:
            gesture = .erase
            glass.faded = nil
            erase(point)
        case .draw(let kind) where kind.freehand:
            guard let frame = frame(at: point) else { return }
            let to = place(frame), press = pressure(event, speed: 0)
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
        case .pan: photograph?.mouseDragged(with: event)
        case .line(let frame, let last, let time, let press):
            guard var mark = glass.lifted.first?.mark else { return }
            // The hand's tremor is taken in: the line follows the pointer a little behind, and never by less than a point.
            let next = CGPoint(x: last.x + (point.x - last.x) * 0.62, y: last.y + (point.y - last.y) * 0.62)
            let far = hypot(next.x - last.x, next.y - last.y)
            guard far > 1.4 else { return }
            let speed = far / CGFloat(max(event.timestamp - time, 0.002))
            let pressed = press + (pressure(event, speed: speed) - press) * 0.25
            mark.points.append(next.applying(place(frame).inverted()))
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
            let p = CGPoint(x: point.x - grip.x, y: point.y - grip.y).applying(place(frame).inverted())
            glass.lifted = [(frame, Self.resized(before, handle: handle, to: p, square: event.modifierFlags.contains(.shift), most: longest / hypot(place(frame).a, place(frame).b)))]
            glass.needsDisplay = true
        case .turn(let frame, let before, let middle, let from):
            let upright = before.turn + atan2(place(frame).b, place(frame).a)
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
            let inside = marks.indices.flatMap { index in marks[index].filter { SheetMarkDrawing.ink($0).bounds.applying(place(index)).intersects(box) }.map(\.id) }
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
        case .none, .size: break
        case .pan: photograph?.mouseUp(with: event)
        case .line(let frame, _, _, let press):
            guard var mark = lifted.first?.mark else { return }
            // The line ends where the hand lifted.
            if mark.points.count > 1 { mark.points.append(point.applying(place(frame).inverted())); mark.pressure.append(press) }
            add([(frame, mark)], name: mark.kind == .brush ? "Brush Stroke" : "Pencil Line")
        case .element(let start, let id, let whole, let moved):
            guard let kind = desk.tool.kind, let one = moved ? lifted.first : next(kind, at: start, whole: whole, id: id) else { return }
            if moved { remember(one) }
            desk.laid(kind)
            add([one], name: kind.title, drawn: !moved)
            desk.selected = [id]
        case .letters(let start, let moved):
            guard let frame = frame(at: start) else { return }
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
            if !single, let index = index(at: point) { model.click(files[index]) }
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
        let back = place(frame).inverted(), a = CGPoint.zero.applying(back), b = CGPoint(x: dx, y: dy).applying(back)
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

    private func key(_ frame: Int) -> String { ProjectStore.annotationKey(files[frame]) }
    private func drawn(_ frame: Int) -> [SheetMark] { lab.projects.annotations(on: files[frame]) }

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
            mark.weight = mark.line * SheetMark.weight(desk.options.scale, kind: mark.kind, film: Self.filmWidth) / SheetMark.weight(thickened.from, kind: mark.kind, film: Self.filmWidth)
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
    /// `from`, the photograph it was on.
    private struct Clip: Codable { var from: String; var mark: SheetMark }

    @objc func copy(_ sender: Any?) {
        guard !desk.selected.isEmpty else { return pass(#selector(copy(_:)), sender) }
        guard let data = try? JSONEncoder().encode(selection.map { Clip(from: key($0.frame), mark: $0.mark) }) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setData(data, forType: Self.clipboard)
    }
    @objc func cut(_ sender: Any?) { copy(sender); removeSelected() }

    private var copied: [Clip] {
        NSPasteboard.general.data(forType: Self.clipboard).flatMap { try? JSONDecoder().decode([Clip].self, from: $0) } ?? []
    }

    /// Drawings from one photograph are laid at the same place on the one in Develop, or under the pointer; from
    /// several, or on the same one again, beside themselves.
    @objc func paste(_ sender: Any?) {
        let clips = copied
        guard let first = clips.first else { return pass(#selector(paste(_:)), sender) }
        let one = clips.allSatisfy { $0.from == first.from }
        let here = single ? (files.isEmpty ? nil : 0) : one ? (hovering ? index(at: pointer) : nil) ?? model.selection.current.flatMap(files.firstIndex) : nil
        let keys = Dictionary(files.indices.map { (key($0), $0) }) { first, _ in first }
        repeated(clips.map { (keys[$0.from], $0.mark) }, to: here, name: "Paste Annotation")
    }

    private func duplicate() { repeated(selection.map { ($0.frame, $0.mark) }, to: nil, name: "Duplicate Annotation") }

    private func repeated(_ list: [(frame: Int?, mark: SheetMark)], to target: Int?, name: String) {
        let new = list.compactMap { frame, mark -> Held? in
            guard let next = target ?? frame else { return nil }
            var mark = mark
            if let frame, next != frame {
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
        desk.tool = .pointer
        desk.selected = Set(marks.joined().map(\.id))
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
        let field = InkField(frame: CGRect(origin: CGPoint(x: mark.box.midX, y: mark.box.midY).applying(place(frame)), size: CGSize(width: 2, height: 20)))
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
        let mark = typing.mark, k = mark.capital, to = mark.spin.concatenating(place(typing.frame)), range = typing.field.selectedRange()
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

    // Moving about stays the view's underneath.
    override func scrollWheel(with event: NSEvent) { (single ? model.canvasScale.view : sheet?.enclosingScrollView)?.scrollWheel(with: event) }
    override func magnify(with event: NSEvent) { if single { model.canvasScale.view?.magnify(with: event) } else { sheet?.magnify(with: event) } }
    override func smartMagnify(with event: NSEvent) { if single { model.canvasScale.view?.smartMagnify(with: event) } }

    /// A double click beside the drawings does what it does without the tool: the photograph in Develop, then its zoom.
    private func open(_ point: CGPoint) {
        if let photograph { model.canvasScale.view?.doubleClicked(at: convert(point, to: photograph)) }
        else if let index = index(at: point) { model.click(files[index]); lab.show(.develop) }
    }

    /// The keys that are the tool's while it's in hand, before the window's and the menus'.
    func takes(_ event: NSEvent) -> Bool {
        guard event.modifierFlags.isDisjoint(with: [.command, .control, .option]) else { return false }
        switch event.keyCode {
        case 53: return true
        case 51, 117: return !desk.selected.isEmpty
        case 36, 76: return handled?.mark.kind == .text
        case 123, 124, 125, 126: return moves
        default:
            let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
            return ["n", "[", "]"].contains(typed) || AnnotateTool.all.contains { $0.key == typed }
        }
    }

    /// The arrows move what the pointer holds; with nothing in it they're the photographs'.
    private var moves: Bool { !desk.selected.isEmpty && desk.tool == .pointer }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown, window?.firstResponder === self else { return super.performKeyEquivalent(with: event) }
        let held = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if held == .command, event.charactersIgnoringModifiers?.lowercased() == "d", !desk.selected.isEmpty { duplicate(); return true }
        if takes(event) { keyDown(with: event); return true }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        // The rest is the contact sheet's: its arrows, its stars, its large view.
        guard takes(event) else { if let sheet { sheet.keyDown(with: event) } else { super.keyDown(with: event) }; return }
        switch event.keyCode {
        case 53: escape()
        case 36, 76: if let one = handled { write(on: one.frame, one.mark, new: false) }
        case 51, 117: removeSelected()
        case 123, 124, 125, 126: nudge(event)
        default:
            let typed = event.charactersIgnoringModifiers?.lowercased() ?? ""
            if let tool = AnnotateTool.all.first(where: { $0.key == typed }) {
                // The tray stays folded for a hand on the keys; N goes through the versions.
                desk.tool = tool; desk.showsVersions = false
            } else if typed == "n" { desk.another() } else { desk.thickness(desk.options.scale + (typed == "]" ? 1 : -1) * AnnotateSize.step) }
        }
    }

    override func flagsChanged(with event: NSEvent) {
        super.flagsChanged(with: event)
        modifiers = event.modifierFlags
        look()
    }

    override func resignFirstResponder() -> Bool { modifiers = []; return super.resignFirstResponder() }

    /// One step back at a time: what's under way, the versions, the selection, then the tool is put down.
    private func escape() {
        if !idle { cancel(); follow() }
        else if desk.showsVersions { desk.showsVersions = false }
        else if !desk.selected.isEmpty { desk.selected = [] }
        else { lab.annotating = false }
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
        guard let index = frame(at: point) else { return nil }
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
        if !single {
            menu.addItem(ClosureMenuItem("Open in Develop") { [weak self] in
                guard let self else { return }
                self.model.click(self.files[index])
                self.lab.show(.develop)
            })
            menu.addItem(.separator())
        }
        menu.autoenablesItems = false
        let one = ClosureMenuItem("Clear Photograph") { [weak self] in self?.clear([index]) }
        one.isEnabled = !marks[index].isEmpty
        menu.addItem(one)
        if !single {
            let all = ClosureMenuItem("Clear Sheet") { [weak self] in guard let self else { return }; self.clear(Array(self.files.indices)) }
            all.isEnabled = marks.contains { !$0.isEmpty }
            menu.addItem(all)
        }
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
        guard let kind = tool.kind, !kind.freehand, kind != .text, ready, !spaceDown, typing == nil else { return nil }
        switch gesture {
        case .none:
            if desk.sizing { return desk.selected.isEmpty ? next(kind, at: CGPoint(x: bounds.midX, y: bounds.midY), whole: false) : nil }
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
        guard let kind = tool.kind, ready, !spaceDown, typing == nil else { return nil }
        var at = pointer, always = false
        switch gesture {
        case .none:
            if desk.sizing { guard desk.selected.isEmpty else { return nil }; at = CGPoint(x: bounds.midX, y: bounds.midY); always = true } else if !hovering || offPhoto(pointer) { return nil }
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
        } else if kind == .text, under == .nothing, let frame = frame(at: at) {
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
        guard !canvas.files.isEmpty else { return }
        context.saveGState()
        canvas.clip(context)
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
            let to = canvas.place(one.frame), box = SheetMarkDrawing.ink(one.mark).bounds.applying(to)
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
