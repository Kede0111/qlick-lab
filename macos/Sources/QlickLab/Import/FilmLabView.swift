// Qlick Lab — GPL-3.0-only.
import SwiftUI

/// The roll through the gate, at the pace of `FilmPass`. A photograph is dark and numbered while it waits, then comes
/// up on the film as a negative on its orange base; its print comes up on the contact sheet underneath once its copy
/// has been read back and matches. The negative is only how the camera's preview is shown, never a rendering.
struct FilmLabView: View {
    let run: ImportRun
    /// Frames from QLab, as QLab developed them (`ImportSession.developed`).
    var developed: [URL: CGImage] = [:]

    var body: some View {
        GeometryReader { geometry in
            let frameWidth = min(max(geometry.size.width / 5.2, 150), 300)
            let stripHeight = frameWidth / 1.5 + frameWidth * 0.26
            VStack(spacing: 0) {
                Spacer().frame(height: 64)
                FilmGate(run: run, frameWidth: frameWidth, width: geometry.size.width, developed: developed)
                    .frame(height: stripHeight)
                ImportSheet(run: run, frameWidth: min(max((geometry.size.width - 96) / 6, 80), 168).rounded(), developed: developed)
                    .padding(.top, 22)
            }
        }
        .background(Color(white: 0.03))
        .task {
            run.pass.comeBack(finished: run.finished, state: state)
            while !Task.isCancelled, !run.pass.over {
                run.pass.advance(finished: run.finished, state: state)
                try? await Task.sleep(for: .milliseconds(40))
            }
        }
        .onDisappear { run.pass.leave() }
        // What went wrong isn't kept behind the film.
        .onChange(of: run.finished && (run.stopped || run.failed > 0 || !run.notes.isEmpty), initial: true) { _, wrong in if wrong { run.pass.end() } }
    }

    private func state(_ index: Int) -> ImportFrameState { run.state(of: run.order[index]) }
}

/// The strip of film at the gate: a few frames either side of the one coming up.
private struct FilmGate: View {
    let run: ImportRun
    let frameWidth: CGFloat
    let width: CGFloat
    var developed: [URL: CGImage] = [:]

    var body: some View {
        let gate = run.pass.gate
        let pitch = frameWidth * (38.0 / 36.0)
        let reach = Int((width / pitch / 2).rounded(.up)) + 1
        let range = max(gate - reach, 0)...min(gate + reach, max(run.order.count - 1, 0))
        ZStack {
            Rectangle().fill(Color.black)
            Perforations(pitch: pitch, shift: CGFloat(gate) * pitch).fill(Color(white: 0.13))
            if !run.order.isEmpty {
                ForEach(Array(range), id: \.self) { index in
                    let id = run.order[index]
                    FilmFrame(source: id, written: run.written[id], state: run.state(of: id), index: index, pass: run.pass, developed: developed[id])
                        .frame(width: frameWidth, height: frameWidth / 1.5)
                        .offset(x: CGFloat(index - gate) * pitch)
                }
            }
            // The gate: the frame the light is on.
            RoundedRectangle(cornerRadius: 3, style: .continuous).strokeBorder(Theme.accent.opacity(0.9), lineWidth: 1.5)
                .frame(width: frameWidth + 10, height: frameWidth / 1.5 + 10)
        }
        .clipped()
        .animation(.easeInOut(duration: 0.55), value: gate)
    }
}

/// A 135 film's perforations: eight to a frame, along both edges.
private struct Perforations: Shape {
    var pitch: CGFloat
    var shift: CGFloat
    var animatableData: CGFloat { get { shift } set { shift = newValue } }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let step = pitch / 8, hole = CGSize(width: step * 0.42, height: rect.height * 0.062)
        let start = rect.midX - shift.truncatingRemainder(dividingBy: step) - step * ceil(rect.width / step / 2 + 1)
        var x = start
        while x < rect.maxX + step {
            for y in [rect.minY + rect.height * 0.035, rect.maxY - rect.height * 0.035 - hole.height] {
                path.addRoundedRect(in: CGRect(x: x - hole.width / 2 + step / 2, y: y, width: hole.width, height: hole.height), cornerSize: CGSize(width: 1.5, height: 1.5))
            }
            x += step
        }
        return path
    }
}

private func smooth(_ t: Double) -> Double { let t = min(max(t, 0), 1); return t * t * (3 - 2 * t) }

private struct FilmFrame: View {
    let source: URL
    let written: URL?
    let state: ImportFrameState
    let index: Int
    let pass: FilmPass
    /// QLab's development of it, shown instead of the camera's preview.
    var developed: CGImage?
    @State private var preview: CGImage?

    var body: some View {
        let reached = index < pass.passed, up = pass.negative(index, at: Date()) >= 1
        ZStack {
            Rectangle().fill(Color(white: 0.045))
            if !reached { Text("\(index + 1)").font(Theme.value(13)).foregroundStyle(Color(white: 0.22)) }
            if reached, let image = developed ?? preview {
                TimelineView(.animation(paused: up)) { time in
                    Negative(image: image, progress: up ? 1 : pass.negative(index, at: time.date))
                }
                .opacity(state == .failed ? 0.25 : 1)
            }
            if reached, state == .failed { ImportMark(flag: .reject, seed: source.lastPathComponent) }
        }
        .help(help)
        .task(id: written) {
            guard preview == nil else { return }
            // The grid's own thumbnail, already read: the card isn't asked again while it's being copied. Its copy's
            // when the card is gone before the film came to it.
            for url in [source, written].compactMap({ $0 }) where preview == nil {
                let loaded = await PhotoThumbnails.shared.image(for: PhotoFile(url: url), size: .medium)
                if Task.isCancelled { return }
                preview = loaded
            }
        }
    }

    private var help: String {
        switch state {
        case .waiting: "\(source.lastPathComponent): waiting"
        case .copying: "\(source.lastPathComponent): being copied"
        case .verified: "\(source.lastPathComponent): copied and checked" + (written.map { "\n\($0.path)" } ?? "")
        case .failed: "\(source.lastPathComponent): failed"
        }
    }
}

/// A photograph coming up on the film: the base clears, then the highlights darken it first, and the shadows last.
private struct Negative: View {
    let image: CGImage
    let progress: Double
    static let base = Color(red: 1.0, green: 0.62, blue: 0.36)

    var body: some View {
        let density = smooth((progress - 0.12) / 0.88)
        Image(decorative: image, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
            .brightness(-0.9 * (1 - density))
            .colorInvert()
            .colorMultiply(Self.base)
            .opacity(smooth(progress / 0.4))
    }
}

/// The contact sheet as it builds up: every frame whose copy is checked, on strips of six, read from the copy.
private struct ImportSheet: View {
    let run: ImportRun
    let frameWidth: CGFloat
    var developed: [URL: CGImage] = [:]

    var body: some View {
        let prints = run.pass.prints
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(frameWidth), spacing: 4), count: 6), spacing: 14) {
                    ForEach(prints, id: \.self) { index in
                        let id = run.order[index]
                        SheetPrintFrame(url: run.written[id] ?? id, index: index, pass: run.pass, developed: developed[id])
                            .frame(width: frameWidth, height: (frameWidth / 1.5).rounded())
                            .id(index)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 10)
                .background(Color.black)
                .padding(.bottom, 20)
            }
            .onChange(of: prints.count) { if let last = prints.last { withAnimation(.easeInOut(duration: 0.5)) { proxy.scrollTo(last, anchor: .bottom) } } }
        }
        .frame(maxWidth: .infinity)
    }
}

/// A photograph coming up on the paper: the shadows first, a grey, then the whole range, and its colours last.
private struct SheetPrintFrame: View {
    let url: URL
    let index: Int
    let pass: FilmPass
    var developed: CGImage?
    @State private var preview: CGImage?

    var body: some View {
        let up = pass.print(index, at: Date()) >= 1
        ZStack {
            Color(white: 0.06)
            if let image = developed ?? preview {
                TimelineView(.animation(paused: up)) { time in
                    let p = up ? 1 : pass.print(index, at: time.date)
                    Image(decorative: image, scale: 1).resizable().interpolation(.medium).aspectRatio(contentMode: .fit)
                        .saturation(smooth((p - 0.35) / 0.65))
                        .contrast(0.35 + 0.65 * smooth(p))
                        .brightness(0.62 * pow(1 - p, 1.25))
                        .opacity(smooth(p / 0.45))
                }
            }
        }
        .task(id: url) {
            let file = PhotoFile(url: url)
            let loaded = await PhotoThumbnails.shared.image(for: file, size: .medium)
            if !Task.isCancelled { preview = loaded }
        }
    }
}
