// Qlick Lab — GPL-3.0-only.
import AppKit
import Observation
import SwiftUI

/// The test strip: the photograph printed in bands, each with more of the enlarger's time than the one before, as a
/// printer uncovers a strip of paper step by step. A click on the right band sets the print's exposure
/// (`PrintTone.printExposure`).
///
/// It stands apart from the rest of Develop: this file, the canvas's `TestStripLayer`, a button in the toolbar, its
/// keys in the window and a line in the automation. The strip lives as long as the edit it was made of: any change to
/// the photograph, or another tool taken, puts it away.
@MainActor @Observable final class TestStrip {
    /// Stops between two bands.
    enum Step: Double, CaseIterable, Identifiable {
        case whole = 1, half = 0.5, quarter = 0.25
        var id: Double { rawValue }
    }

    struct Band: Equatable {
        /// The print's exposure in this band, in stops, as Print Exposure says it.
        var stops: Double
        /// The exposure the print has now.
        var current: Bool
    }

    private struct Visit {
        let id = UUID()
        let item: URL
        let state: EditState
    }

    static let stepKey = "qlick.testStripStep"
    /// Bands on each side of the print's own exposure.
    nonisolated static let reach = 3

    @ObservationIgnored private unowned let model: EditorModel
    private var visit: Visit?
    /// The prints made so far, by their stops: a finer step keeps those it shares with the one before.
    private var prints: [Double: CGImage] = [:]
    /// The band under the pointer, or the one the arrows are on.
    var marked: Int?
    var step: Step {
        didSet {
            guard step != oldValue else { return }
            UserDefaults.standard.set(step.rawValue, forKey: Self.stepKey)
            marked = nil
        }
    }

    init(model: EditorModel) {
        self.model = model
        step = Step(rawValue: UserDefaults.standard.double(forKey: Self.stepKey)) ?? .half
    }

    // MARK: The bands

    /// From the least time to the most: `reach` bands on each side of `current`, within what the enlarger gives.
    nonisolated static func bands(around current: Double, step: Double) -> [Band] {
        let range = PrintTone.stopsRange
        return (-reach...reach).compactMap { offset in
            if offset == 0 { return Band(stops: current, current: true) }
            let wanted = current + Double(offset) * step
            guard wanted > range.lowerBound - 0.001, wanted < range.upperBound + 0.001 else { return nil }
            // As Print Exposure's slider would set it.
            return Band(stops: EditorModel.snap(wanted, to: range, step: PrintTone.stopsStep), current: false)
        }
    }

    /// Where the bands lie across `photo`, side by side from the left, on whole points.
    nonisolated static func places(_ count: Int, in photo: CGRect) -> [CGRect] {
        guard count > 0 else { return [] }
        let edges = (0...count).map { index in
            index == 0 ? photo.minX : index == count ? photo.maxX : (photo.minX + photo.width * CGFloat(index) / CGFloat(count)).rounded()
        }
        return (0..<count).map { CGRect(x: edges[$0], y: photo.minY, width: edges[$0 + 1] - edges[$0], height: photo.height) }
    }

    /// The photograph inside its border, centred in the print on screen.
    nonisolated static func photoRect(in print: CGRect, photo: CGSize, document: CGSize) -> CGRect {
        guard photo.width > 0, photo.height > 0, document.width > 0, document.height > 0 else { return print }
        let scale = min(print.width / document.width, print.height / document.height)
        let size = CGSize(width: photo.width * scale, height: photo.height * scale)
        return CGRect(x: print.midX - size.width / 2, y: print.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// "+½", "0", "−1¼"; stops between the quarters in figures, "+0.35".
    nonisolated static func words(_ stops: Double) -> String {
        let hundredths = Int((abs(stops) * 100).rounded())
        guard hundredths > 0 else { return "0" }
        let sign = stops < 0 ? "−" : "+"
        guard let part = [0: "", 25: "¼", 50: "½", 75: "¾"][hundredths % 100] else {
            return sign + (Double(hundredths) / 100).formatted(.number.locale(.lab).precision(.fractionLength(2)))
        }
        return sign + (hundredths >= 100 ? "\(hundredths / 100)" : "") + part
    }

    var bands: [Band] {
        guard let visit else { return [] }
        return Self.bands(around: PrintTone.stops(ofMultiplier: visit.state.params[PrintTone.printExposure].double), step: step.rawValue)
    }

    // MARK: Out and away

    /// There is a paper to expose, and a developed photograph to print on it.
    var available: Bool {
        (model.image != nil || model.awaitsDevelop) && !model.renderFailed && !model.cropping && model.printsOnPaper
    }

    /// The strip is on the canvas: asked for, and still of the photograph as it is.
    var shown: Bool {
        guard let visit else { return false }
        return available && model.sourceItem == visit.item && model.renderState == visit.state && model.mode == .photo
            && model.lab.workspace == .develop && model.retouch.tool == nil && !model.lab.developLoupe && !model.lab.pickingWhite
    }

    func toggle() { shown ? close() : open() }

    func open() {
        if model.awaitsDevelop { return model.onceDeveloped { $0.lab.testStrip.open() } }
        guard available, let item = model.sourceItem, model.mode == .photo, model.lab.workspace == .develop else { return }
        model.lab.annotating = false
        model.retouch.tool = nil
        model.lab.developLoupe = false
        model.lab.pickingWhite = false
        model.endTray(keep: true)
        // The whole print, as it lies under the enlarger.
        if !model.fitImage || !model.canvasScale.fitting { model.zoom(fit: true) }
        prints = [:]; marked = nil
        visit = Visit(item: item, state: model.renderState)
    }

    func close() {
        guard visit != nil else { return }
        visit = nil; prints = [:]; marked = nil
    }

    // MARK: Printing

    /// What a strip is developed for: a new one, or another step, starts again.
    struct Run: Equatable { var visit: UUID?; var step: Step }
    var run: Run { Run(visit: visit?.id, step: step) }

    /// The band's print; none for the print's own exposure, which is the canvas under the strip.
    func print(_ band: Band) -> CGImage? { prints[band.stops] }

    /// The bands' prints, one after the other from the least time, `longSide` pixels long.
    func develop(longSide: CGFloat) async {
        guard let visit, let engine = model.engine else { return }
        for band in bands where !band.current && prints[band.stops] == nil {
            let made = await Self.develop(visit.state, stops: band.stops, source: visit.item.photoFile, generation: model.sourceGeneration,
                                          longSide: longSide, engine: engine)
            guard !Task.isCancelled, self.visit?.id == visit.id else { return }
            if let made { prints[band.stops] = made }
        }
    }

    /// `state` with this exposure, at `stops` from the calibrated time.
    nonisolated static func exposed(_ state: EditState, stops: Double) -> EditState {
        var next = state
        next.params[PrintTone.printExposure] = .number((PrintTone.multiplier(ofStops: stops) * 1000).rounded() / 1000)
        return next
    }

    /// One print, cropped and turned, on the editor's helper, which holds the photograph read already.
    private static func develop(_ state: EditState, stops: Double, source: URL, generation: Int, longSide: CGFloat, engine: EngineClient) async -> CGImage? {
        let state = exposed(state, stops: stops)
        let buffer = engine.directory.appendingPathComponent("strip-\(UUID().uuidString).rgba")
        defer { try? FileManager.default.removeItem(at: buffer) }
        var command: [String: JSONValue] = [
            "command": EngineCommand.thumbnail.json, "input": .string(source.path), "source_generation": .number(Double(generation)),
            "film": .string(state.film), "paper": .string(state.paper), "params": state.params,
            "long_side": .number(Double(min(max(longSide, 256), 2560)).rounded()), "preview_path": .string(buffer.path), "reduced_decode": .bool(true),
        ]
        if let crop = EditorModel.cropJSON(state.crop) { command["crop"] = crop }
        do {
            let (_, result) = try await engine.request(command)
            let reply = ThumbnailReply(result)
            let (width, height, display) = (Int(reply.width), Int(reply.height), reply.displayColorSpace)
            let developed = try await Task.detached(priority: .userInitiated) {
                try EditorModel.thumbnailImage(Data(contentsOf: buffer), width: width, height: height, displaySpace: display)
            }.value
            let turns = Int(state.params["io.rotate_cw"].double)
            guard turns != 0 else { return developed }
            return ThumbnailComposer.compose(developed, size: reply.sourceSize, crop: state.crop, cut: true, rotation: turns, border: nil,
                                             texture: nil, strip: nil, longSide: CGFloat(max(width, height)),
                                             space: developed.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!) ?? developed
        } catch {
            FileHandle.standardError.write(Data("test strip: \(error.localizedDescription)\n".utf8))
            return nil
        }
    }

    // MARK: Choosing

    /// The right band: its exposure is the print's, as one undo step, and the strip is put away. Its own print stands
    /// in on the canvas until the photograph's develop is in.
    func choose(_ index: Int) {
        guard shown, bands.indices.contains(index) else { return }
        let band = bands[index]
        guard !band.current else { return close() }
        guard let print = prints[band.stops] else { return }
        close()
        model.apply(Self.exposed(model.state, stops: band.stops), action: "Test Strip")
        model.trialImage = print
    }

    /// Esc puts the strip away, ← and → go from band to band, Return takes the one marked. True if taken.
    func key(_ code: UInt16) -> Bool {
        guard shown else { return false }
        let bands = bands
        switch code {
        case 53: close()
        case 123, 124:
            let from = marked ?? bands.firstIndex(where: \.current) ?? 0
            marked = min(max(from + (code == 123 ? -1 : 1), 0), bands.count - 1)
        case 36, 76: if let marked { choose(marked) }
        default: return false
        }
        return true
    }
}

// MARK: On the canvas

/// The strip over the fitted print: the bands, the pencil's box round the one pointed at, and under the print a scale
/// of stops with the print's own exposure marked.
struct TestStripLayer: View {
    let model: EditorModel
    /// The print on the canvas, border included.
    let print: CGRect
    let zoomed: Bool
    private var strip: TestStrip { model.lab.testStrip }

    var body: some View {
        let shown = strip.shown && !zoomed
        ZStack(alignment: .topLeading) {
            if shown {
                TestStripView(model: model, strip: strip, print: print).transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.22), value: shown)
        // An edit, another photograph or tool, a zoom: the strip isn't of what's on the canvas any more.
        .onChange(of: strip.shown) { _, shown in if !shown { strip.close() } }
        .onChange(of: zoomed) { _, zoomed in if zoomed { strip.close() } }
        .onDisappear { strip.close() }
    }
}

private struct TestStripView: View {
    let model: EditorModel
    let strip: TestStrip
    let print: CGRect
    @Environment(\.displayScale) private var displayScale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let photo = photo, bands = strip.bands, places = TestStrip.places(bands.count, in: photo)
        ZStack(alignment: .topLeading) {
            ForEach(bands.indices, id: \.self) { index in
                band(bands[index], index: index, place: places[index], photo: photo)
            }
            if let marked = strip.marked, places.indices.contains(marked) {
                GreaseBand(seed: "strip \(marked)").id(marked)
                    .frame(width: places[marked].width, height: places[marked].height)
                    .offset(x: places[marked].minX, y: places[marked].minY)
                    .allowsHitTesting(false)
            }
            TestStripScale(strip: strip, bands: bands, places: places)
                .frame(width: photo.width, height: TestStripScale.height, alignment: .topLeading)
                .offset(x: photo.minX, y: print.maxY + 9)
        }
        .task(id: strip.run) { await strip.develop(longSide: max(photo.width, photo.height) * displayScale) }
    }

    private var photo: CGRect {
        let cropped = model.crop.size(of: model.imageSize)
        let shown = model.imageRotation % 2 != 0 ? CGSize(width: cropped.height, height: cropped.width) : cropped
        let document = model.border.shown(for: cropped).map { border in
            let canvas = border.canvas(for: shown, strip: model.filmStrip)
            return border.instagram ? border.instagramCanvas(for: canvas) : canvas
        } ?? shown
        return TestStrip.photoRect(in: print, photo: shown, document: document)
    }

    /// A band waits under a shade for its print, which then comes up as in the bath. The print's own exposure is the
    /// photograph on the canvas, left as it is.
    private func band(_ band: TestStrip.Band, index: Int, place: CGRect, photo: CGRect) -> some View {
        let made = strip.print(band)
        return Button { strip.choose(index) } label: {
            ZStack(alignment: .topLeading) {
                Color.black.opacity(band.current ? 0 : 0.55)
                if let made {
                    Image(decorative: made, scale: 1).resizable().interpolation(.high)
                        .frame(width: photo.width, height: photo.height)
                        .offset(x: photo.minX - place.minX)
                        .frame(width: place.width, height: place.height, alignment: .topLeading)
                        .transition(.opacity)
                }
            }
            .frame(width: place.width, height: place.height, alignment: .topLeading)
            .clipped()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: made != nil)
        .onHover { over in if over { strip.marked = index } else if strip.marked == index { strip.marked = nil } }
        .offset(x: place.minX, y: place.minY)
        .help("Print Exposure \(TestStrip.words(band.stops))")
        .accessibilityLabel("Print Exposure \(TestStrip.words(band.stops))")
        .accessibilityAddTraits(band.current ? .isSelected : [])
    }
}

/// The red pencil's box round a band, drawn as the pointer comes.
private struct GreaseBand: View {
    let seed: String
    @State private var drawn: CGFloat = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Line(seed: seed, progress: reduceMotion ? 1 : drawn).fill(Theme.accent)
            .onAppear { withAnimation(.easeOut(duration: 0.24)) { drawn = 1 } }
            .accessibilityHidden(true)
    }

    private struct Line: Shape {
        let seed: String
        var progress: CGFloat
        var animatableData: CGFloat { get { progress } set { progress = newValue } }

        func path(in rect: CGRect) -> Path {
            var path = Path()
            for stroke in GreasePencil.box(in: rect.insetBy(dx: 4, dy: 5), seed: seed, weight: 3.2) { path.addPath(Path(stroke.path(progress: progress))) }
            return path
        }
    }
}

/// Under the print, a rule of stops as on a camera's display: a tick and a figure to each band, the print's own
/// exposure reversed out, and the step between two bands.
private struct TestStripScale: View {
    let strip: TestStrip
    let bands: [TestStrip.Band]
    let places: [CGRect]
    @Environment(\.sheetInk) private var ink
    static let height: CGFloat = 56

    var body: some View {
        let left = places.first?.minX ?? 0
        ZStack(alignment: .topLeading) {
            Canvas { context, _ in
                let xs = places.map { $0.midX - left }
                guard let first = xs.first, let last = xs.last else { return }
                var rule = Path()
                rule.move(to: CGPoint(x: first, y: 6)); rule.addLine(to: CGPoint(x: last, y: 6))
                for x in xs { rule.move(to: CGPoint(x: x, y: 1)); rule.addLine(to: CGPoint(x: x, y: 6)) }
                context.stroke(rule, with: .color(ink.label), style: StrokeStyle(lineWidth: 1.25, lineCap: .square))
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            ForEach(bands.indices, id: \.self) { index in
                figure(bands[index], marked: strip.marked == index)
                    .frame(width: places[index].width)
                    .offset(x: places[index].minX - left, y: 11)
            }
            steps.frame(maxWidth: .infinity).offset(y: 36)
        }
    }

    private func figure(_ band: TestStrip.Band, marked: Bool) -> some View {
        Text(TestStrip.words(band.stops))
            .font(.system(size: 12, weight: .semibold).width(.condensed).monospacedDigit())
            .foregroundStyle(band.current ? ink.sheet : marked ? ink.accent : ink.paper)
            .lineLimit(1).fixedSize()
            .padding(.horizontal, 5).frame(height: 17)
            .background { if band.current { RoundedRectangle(cornerRadius: 3, style: .continuous).fill(marked ? ink.accent : ink.paper) } }
            .accessibilityHidden(true)
    }

    private var steps: some View {
        HStack(spacing: 2) {
            ForEach(TestStrip.Step.allCases) { step in
                let on = strip.step == step
                Button { strip.step = step } label: {
                    Text(String(TestStrip.words(step.rawValue).dropFirst()))
                        .font(.system(size: 11, weight: on ? .semibold : .regular).width(.condensed))
                        .foregroundStyle(on ? ink.paper : ink.dim)
                        .frame(width: 24, height: 18)
                        .background(Capsule().strokeBorder(on ? ink.label : .clear, lineWidth: 1))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .help("Stops from band to band")
    }
}

/// The strip in the toolbar: a print in bands, from light to dark.
struct TestStripGlyph: View {
    var body: some View {
        HStack(spacing: 0) {
            ForEach(0..<4, id: \.self) { index in Rectangle().opacity(0.1 + 0.3 * Double(index)) }
        }
        .frame(width: 15, height: 10)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .overlay(RoundedRectangle(cornerRadius: 2).strokeBorder(lineWidth: 1.2))
    }
}
