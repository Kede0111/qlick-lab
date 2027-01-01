// Qlick Lab — GPL-3.0-only.
import AppKit
import Observation

/// Builds each photograph's preview ahead, in the background: the develop
/// the lab keeps of a photograph (`renderArchive`, 2560 pixels, uncropped) is made before it's ever opened, so opening
/// or stepping to it shows it developed at once while the editor's own develop follows.
///
/// A helper of its own at utility priority, one photograph at a time, the nearest to the open one first. It waits
/// whenever the editor works (an edit, a develop, an export) and quits a while after the last one. It runs by
/// itself over the open folder (Settings), after a paste of edits, and on demand for a selection.
@MainActor @Observable final class PreviewBuilder {
    @ObservationIgnored unowned let model: EditorModel
    private(set) var done = 0
    private(set) var total = 0
    private(set) var current: URL?
    var running: Bool { task != nil }
    /// A word for a moment after a build was asked for: that every preview is already there, or that it's done.
    private(set) var note: String?
    @ObservationIgnored private var noteTask: Task<Void, Never>?
    /// Asked for by hand (the menus), not by itself: its progress shows wherever you are.
    private(set) var asked = false
    /// Those wanted now (Space on the sheet): built first, without waiting for the editor.
    @ObservationIgnored private var urgent: Set<URL> = []
    @ObservationIgnored private var waiters: [URL: [CheckedContinuation<Void, Never>]] = [:]

    @ObservationIgnored private var queue: [URL] = []
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var runs = 0
    @ObservationIgnored private var engine: EngineClient?
    @ObservationIgnored private var idle: Task<Void, Never>?
    @ObservationIgnored private var failed: Set<String> = []

    static let longSide = EditedThumbnailStore.renderLongSide
    /// Settings: build the open folder's previews by themselves.
    var automatic = UserDefaults.standard.object(forKey: "qlick.autoPreviews") as? Bool ?? true {
        didSet { UserDefaults.standard.set(automatic, forKey: "qlick.autoPreviews"); if automatic { folderChanged() } }
    }

    /// The proxies come first (`ProxyMaker`): the previews are developed from them.
    private var proxies: ProxyMaker { model.lab.proxyMaker }

    init(model: EditorModel) {
        self.model = model
        // Proxies over their share of the limit, from last time.
        if NSClassFromString("XCTestCase") == nil { Task.detached(priority: .background) { PreviewStorage.removeFormerProxies(); PreviewStorage.pruneProxies() } }
    }

    /// The folder's photographs or their edits changed: what's missing is built, if that's on.
    func folderChanged() {
        guard NSClassFromString("XCTestCase") == nil else { return }
        EngineTrace.log("folder changed: \(model.library.items.count) photographs, previews ahead \(automatic), held \(held)")
        // Their proxies, first, whatever the previews setting: the thumbnails wait for them.
        proxies.make(model.library.items.map(\.url))
        guard automatic, !held else { return }
        buildAhead()
    }

    /// A developed preview, 2560 pixels, on the generous side (1.5 MB measured over 1,500 of them).
    nonisolated static let typicalSize = 2 * 1024 * 1024
    /// How many photographs' previews are built by themselves: what the cache keeps once pruned. More, and a large
    /// folder's last previews would push out its first, the nearest to the open photograph, to be built again.
    nonisolated static func room(limit: Int) -> Int { max(1, limit * 3 / 4 / typicalSize) }
    /// The photograph the previews were last built around, when the folder is larger than the room.
    @ObservationIgnored private var centre: URL?

    /// The folder's previews, or the nearest ones to the open photograph as far as there's room.
    private func buildAhead() {
        let items = model.library.items.map(\.url), room = Self.room(limit: model.renderArchive.limit)
        guard items.count > room else { centre = nil; return build(items, front: false) }
        let open = model.sourceItem.flatMap { items.firstIndex(of: $0) } ?? 0
        centre = items[open]
        build(Self.near(items, open: open, direction: model.sourceItem == nil ? nil : model.walkDirection, room: room), front: false)
    }

    nonisolated static func near(_ items: [URL], open: Int, direction: Int?, room: Int) -> [URL] {
        Array(RenderAhead.walkOrder(items.indices.map { ($0, items[$0]) }, from: open, direction: direction).prefix(room))
    }

    /// In a folder larger than the room, the previews built follow the photograph opened, once it's well on its way
    /// out of those built.
    func follow() {
        guard automatic, !held, let centre, let open = model.sourceItem else { return }
        let items = model.library.items
        guard let from = items.firstIndex(where: { $0.url == centre }), let to = items.firstIndex(where: { $0.url == open }) else { return }
        guard abs(to - from) > Self.room(limit: model.renderArchive.limit) / 4 else { return }
        // What's queued around the former place isn't wanted any more, unless it was asked for.
        if !asked { queue.removeAll { !urgent.contains($0) }; total = done + queue.count + (current == nil ? 0 : 1) }
        buildAhead()
    }

    /// Builds `items`' previews; `front` puts them before what's waiting. Asked for by hand, it says so at once,
    /// and says when there was nothing to build.
    func build(_ items: [URL], front: Bool = true) {
        let waiting = Set(queue), files = filesByURL
        let new = items.filter { !waiting.contains($0) && needs($0, files: files) }
        if front {
            asked = true
            heldIn = nil
            if new.isEmpty && queue.isEmpty && task == nil {
                return say(items.isEmpty ? "No photographs to build previews for" : items.count == 1 ? "Its preview is already built" : "All \(items.count) previews are already built")
            }
        }
        guard !new.isEmpty || front else { return }
        // Asked for by hand: their proxies first, before those of the rest of the folder.
        if front { proxies.make(new, first: true) }
        if front { queue = new + queue.filter { !Set(new).contains($0) } } else { queue += new }
        total = done + queue.count + (current == nil ? 0 : 1)
        start()
    }

    /// Builds `item`'s preview now, ahead of the rest and without waiting for the editor, and returns once it's
    /// there (or couldn't be made).
    func ensure(_ item: URL) async {
        guard needs(item) else { return }
        urgent.insert(item)
        queue.removeAll { $0 == item }
        queue.insert(item, at: 0)
        total = done + queue.count + (current == nil ? 0 : 1)
        await withCheckedContinuation { continuation in
            waiters[item, default: []].append(continuation)
            start()
        }
    }

    private func finished(_ item: URL) {
        urgent.remove(item)
        for waiter in waiters.removeValue(forKey: item) ?? [] { waiter.resume() }
    }

    private func say(_ words: String) {
        note = words
        noteTask?.cancel()
        noteTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(3))
            guard !Task.isCancelled else { return }
            self?.note = nil
        }
    }

    /// Stopped by hand: the open folder's previews aren't built by themselves again until they're asked
    /// for, or another folder opens.
    @ObservationIgnored private var heldIn: URL?
    private var held: Bool { heldIn != nil && heldIn == model.library.directory }

    /// Stop, by hand: `cancel`, and the folder's changes don't start it again.
    func stop() {
        heldIn = model.library.directory
        cancel()
    }

    /// Stops building: nothing more is queued, and the preview being developed stops now (its helper is quit).
    func cancel() {
        queue = []
        runs += 1
        task?.cancel(); task = nil
        done = 0; total = 0; current = nil; asked = false
        for item in Array(waiters.keys) { finished(item) }
        if let engine { self.engine = nil; Task.detached(priority: .utility) { engine.stop() } }
    }

    /// The archive's name for `item`'s preview as it opens now, if it has a look to name it by.
    private func key(_ item: URL, files: [URL: PhotoFile]? = nil) -> String? {
        guard let look = model.thumbnailLook(for: item),
              let file = files?[item] ?? model.library.items.first(where: { $0.url == item }) else { return nil }
        return model.renderArchive.key(for: file, look: look)
    }

    /// The folder's photographs by URL: looked up once for a whole build, not once per photograph.
    private var filesByURL: [URL: PhotoFile] { Dictionary(model.library.items.map { ($0.url, $0) }, uniquingKeysWith: { a, _ in a }) }

    func needs(_ item: URL) -> Bool { needs(item, files: nil) }

    private func needs(_ item: URL, files: [URL: PhotoFile]?) -> Bool {
        // A preview that's there isn't built again for its proxy: the proxies are `ProxyMaker`'s, and
        // counted there, once.
        guard let key = key(item, files: files) else { return false }
        return !failed.contains(key) && !model.renderArchive.contains(key)
    }

    /// The next to build: the soonest reached walking on from the open photograph in the direction of travel (those
    /// behind count as three times as far).
    private func next() -> URL? {
        guard !queue.isEmpty else { return nil }
        if let index = queue.firstIndex(where: urgent.contains) { return queue.remove(at: index) }
        var order: [URL: Int] = [:]
        for (index, file) in model.library.items.enumerated() where order[file.url] == nil { order[file.url] = index }
        let centre = model.sourceItem.flatMap { order[$0] } ?? 0
        let ranked = RenderAhead.walkOrder(queue.indices.map { (order[queue[$0]] ?? .max / 4, $0) }, from: centre,
                                           direction: model.sourceItem == nil ? nil : model.walkDirection)
        return queue.remove(at: ranked.first ?? 0)
    }

    /// The Mac saves energy or runs hot (`MachineState`): only the photographs the next steps open are
    /// built ahead; the rest waits.
    private func soon() -> Set<URL> {
        guard let open = model.sourceItem else { return [] }
        let shown = model.shownPhotos
        guard let index = shown.firstIndex(where: { $0.url == open }) else { return [] }
        return Set(RenderAhead.neighbours(of: index, count: shown.count, direction: model.walkDirection).map { shown[$0].url })
    }

    private func start() {
        guard task == nil, !queue.isEmpty else { return }
        idle?.cancel(); idle = nil
        runs += 1
        let run = runs
        task = Task { [weak self] in
            await self?.run()
            // A build stopped and started again since: the new one is under way.
            guard let self, run == self.runs else { return }
            self.task = nil
            self.current = nil
            if self.queue.isEmpty {
                if self.asked, self.total > 0 { self.say(self.total == 1 ? "Preview built" : "\(self.total) previews built") }
                self.done = 0; self.total = 0; self.asked = false
            }
            for item in Array(self.waiters.keys) { self.finished(item) }
            self.stopSoon()
        }
    }

    private func run() async {
        while !Task.isCancelled, !queue.isEmpty {
            guard let item = next() else { break }
            // The editor goes first, unless the preview is wanted now; one wanted now goes before this one.
            var deferred = false
            // The contact sheet's thumbnails go first, as they show the change, and the proxies before
            // them: the previews are developed from those.
            func held() -> Bool {
                guard MachineState.shared.saving else { return false }
                let soon = soon()
                // Another photograph may now be the one wanted soon: it goes first.
                if !soon.contains(item), queue.contains(where: soon.contains) { deferred = true }
                return !soon.contains(item)
            }
            while !Task.isCancelled, !urgent.contains(item), !deferred,
                  !model.backgroundMayRun || model.thumbnailsLeft > 0 || model.backgroundWork != nil || proxies.busy || held() {
                if !urgent.isEmpty { deferred = true; break }
                if deferred { break }
                try? await Task.sleep(for: .milliseconds(300))
            }
            if deferred { queue.append(item); continue }
            defer { finished(item) }
            guard !Task.isCancelled else { return }
            // On a share, one far from the open photograph waits for its proxy (`ProxyMaker.later`): built from the
            // RAW, it would read the whole file over the network. It's built as it's opened.
            if !urgent.contains(item), proxies.waits(item) { done += 1; continue }
            guard let key = key(item), !failed.contains(key), !model.renderArchive.contains(key),
                  let look = model.thumbnailLook(for: item), let file = model.library.items.first(where: { $0.url == item }) else { done += 1; continue }
            guard let paths = model.labEnginePaths else { return }
            if engine == nil { engine = try? EngineClient(paths: paths, quality: .utility); engine?.label = "previews" }
            guard let engine else { return }
            current = item
            var size = CGSize.zero
            let image = await model.labDevelop(item, longSide: Self.longSide, engine: engine, whole: true) { size = $0 }
            guard !Task.isCancelled else { return }
            if let image {
                let archive = model.renderArchive, loose = archive.looseKey(for: file, look: look), photo = archive.photoKey(for: file)
                await Task.detached(priority: .utility) { try? archive.save(image, as: key, loose: loose, photo: photo, photoSize: size) }.value
                // One the next steps open is read into memory now.
                model.prepareAhead()
            } else {
                failed.insert(key)
            }
            done += 1
        }
    }

    private func stopSoon() {
        idle?.cancel()
        idle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            guard let self, !Task.isCancelled, self.task == nil, let engine = self.engine else { return }
            self.engine = nil
            await Task.detached(priority: .utility) { engine.stop() }.value
        }
    }

    func shutdown() {
        cancel()
        if let engine { self.engine = nil; Task.detached(priority: .utility) { engine.stop() } }
    }
}
