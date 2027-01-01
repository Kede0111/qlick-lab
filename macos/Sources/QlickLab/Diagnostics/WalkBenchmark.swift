#if DEBUG || SPEKTRAFILM_BENCHMARK
import AppKit

/// SPEKTRAFILM_BENCHMARK_WALK=<folder>: walks through a folder whose previews are built, at several paces, never waiting
/// for a develop, then edits a photograph just opened and one rested on. Run with QLICK_RENDER_LOG=1: the develops of each pace
/// are the log's lines between its marks. One line a measure on stderr, `walk: <name> <value>`.
@MainActor enum WalkBenchmark {
    static func start(_ model: EditorModel) {
        guard let path = ProcessInfo.processInfo.environment["SPEKTRAFILM_BENCHMARK_WALK"] else { return }
        Task { await run(model, URL(fileURLWithPath: path, isDirectory: true)); NSApp.terminate(nil) }
    }

    private static func run(_ model: EditorModel, _ folder: URL) async {
        await until(60) { model.ready }
        guard let first = (try? PhotoFolder.images(in: folder))?.first else { return report("error", "no photographs") }
        model.open(first)
        let lab = model.lab
        func idle() -> Bool {
            model.previewCurrent && !model.rendering && !lab.previewBuilder.running && !lab.proxyMaker.busy && model.thumbnailsLeft == 0 && model.thumbnailsDeveloping.isEmpty
        }
        var since = Date()
        await until(240) { if !idle() { since = Date() }; return Date().timeIntervalSince(since) > 3 }
        report("previews_ready", idle() ? "yes" : "no")
        for pace in [150, 400, 1000] {
            var shown: [Double] = []
            report("begin", "\(pace)")
            for index in 0..<16 {
                let began = Date()
                model.step(by: index < 8 ? 1 : -1)
                await until(5) { model.image != nil || model.showsKeptRender }
                shown.append(Date().timeIntervalSince(began) * 1000)
                try? await Task.sleep(for: .milliseconds(max(0, pace - Int(Date().timeIntervalSince(began) * 1000))))
            }
            report("end", "\(pace)")
            shown.sort()
            report("pace_\(pace)_shown_p50_ms", String(format: "%.1f", shown[8]))
            report("pace_\(pace)_shown_max_ms", String(format: "%.1f", shown[15]))
            await until(30) { model.previewCurrent && !model.rendering }
            try? await Task.sleep(for: .milliseconds(500))
        }
        // An edit 100 ms after opening, then 2 s after: until it shows.
        for wait in [100, 2000] {
            var took: [Double] = []
            for _ in 0..<5 {
                model.step(by: 1)
                try? await Task.sleep(for: .milliseconds(wait))
                let began = Date()
                model.set("camera.exposure_compensation_ev", .number(0.5))
                let revision = model.revision
                await until(20) { model.image != nil && model.revision == revision && model.previewCurrent }
                took.append(Date().timeIntervalSince(began) * 1000)
                model.set("camera.exposure_compensation_ev", .number(0))
                await until(20) { model.previewCurrent && !model.rendering }
                try? await Task.sleep(for: .milliseconds(300))
            }
            report("edit_after_\(wait)_p50_ms", String(format: "%.1f", took.sorted()[2]))
        }
    }

    private static func until(_ seconds: Double, _ done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(for: .milliseconds(2)) }
    }

    private static func report(_ name: String, _ text: String) { FileHandle.standardError.write(Data("walk: \(name) \(text)\n".utf8)) }
}
#endif
