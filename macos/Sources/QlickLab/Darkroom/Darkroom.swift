// Qlick Lab — GPL-3.0-only.
import AppKit
import Observation

/// The development of a sealed Roll: its film is given to its photographs, each one is developed by the engine in the
/// background, and comes up on the contact sheet in the bath as it's ready, one after the other. At the end the light
/// goes on and the Roll is unsealed.
///
/// Until then nothing has changed for the catalogue: a development left half way leaves the Roll sealed, to be taken up
/// again (what was developed is kept, and comes up at once). The photographs are developed as the contact sheet does
/// (`EditorModel.developThumbnail`), so the sheet that follows shows the same pictures.
@MainActor @Observable final class Darkroom {
    enum Stage: Int, Comparable {
        case developer, stop, fix, lights
        static func < (a: Stage, b: Stage) -> Bool { a.rawValue < b.rawValue }
    }

    /// One frame in the bath.
    struct Frame {
        let photo: URL
        var image: CGImage?
        /// Neither developed nor its own picture could be read: it stays blank.
        var failed = false
        /// When it started to come up.
        var since: Date?
        /// Seconds gained by agitating the bath over it.
        var gained: Double = 0

        var ready: Bool { image != nil || failed }
    }

    @ObservationIgnored unowned let model: EditorModel
    /// The Roll being developed, from the first bath until its contact sheet has taken the darkroom's place.
    private(set) var holder: Holder?
    /// The Roll whose sheet is in the bath: as `holder`, and still while the darkroom fades out in front of the contact sheet.
    private(set) var paper: Holder?
    private(set) var frames: [Frame] = []
    private(set) var stage = Stage.developer
    /// When the paper went into the bath, and when the bath it's in started.
    private(set) var began = Date.distantPast
    private(set) var stageBegan = Date.distantPast
    @ObservationIgnored private var run: Task<Void, Never>?
    @ObservationIgnored private var workers: [Int] = []

    init(model: EditorModel) { self.model = model }

    // MARK: Time

    /// The sheet's strips come up before its first frame.
    nonisolated static let lead = 1.5
    /// How long one frame takes to come up.
    nonisolated static let rise = 2.6
    /// The least time between two frames: a whole Roll takes about a quarter of a minute, however many it has.
    nonisolated static func spacing(_ count: Int) -> Double { count < 2 ? 0 : min(0.42, 14 / Double(count)) }

    /// How far a frame has come up at `now`, 0…1.
    nonisolated static func progress(_ frame: Frame, at now: Date) -> Double {
        guard let since = frame.since else { return 0 }
        return min(max((now.timeIntervalSince(since) + frame.gained) / rise, 0), 1)
    }

    func progress(_ index: Int, at now: Date) -> Double { Self.progress(frames[index], at: now) }

    /// Frames that have started to come up, for the counter.
    var shown: Int { frames.count { $0.since != nil } }

    // MARK: Developing

    /// Puts the Roll in the bath. Nothing happens for one that isn't sealed or has no photograph.
    func develop(_ holder: Holder) {
        guard self.holder == nil, model.lab.projects.isSealed(holder), case .roll(let id, let box) = holder,
              let roll = model.lab.projects.boxRoll(id, in: box)?.roll, !roll.frames.isEmpty, !model.cropping else { return }
        frames = roll.frames.map { Frame(photo: URL(fileURLWithPath: $0, isDirectory: false)) }
        stage = .developer
        began = Date(); stageBegan = began
        self.holder = holder; paper = holder
        run = Task { [weak self] in await self?.run(roll) }
    }

    private func run(_ roll: BoxRoll) async {
        let photos = frames.map(\.photo)
        await load(roll.look, on: photos)
        guard !Task.isCancelled else { return }
        await readEdits(photos)
        guard !Task.isCancelled else { return }
        startWorkers()
        // Each comes up in its turn, once it's developed; one slower than the others doesn't hold them.
        let spacing = Self.spacing(frames.count)
        while !Task.isCancelled {
            let now = Date(), elapsed = now.timeIntervalSince(began) - Self.lead
            for index in frames.indices where frames[index].since == nil && frames[index].ready && elapsed >= Double(index) * spacing {
                frames[index].since = now
            }
            if frames.allSatisfy({ $0.failed || Self.progress($0, at: now) >= 1 }) { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        guard !Task.isCancelled else { return }
        for (stage, seconds) in [(Stage.stop, 0.9), (.fix, 1.3)] {
            enter(stage)
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
        }
        await finish(hold: 4.4)
    }

    /// The light goes on: the Roll is unsealed, its sheet is made ready behind, then takes the darkroom's place.
    private func finish(hold seconds: Double) async {
        guard let holder, case .roll(let id, let box) = holder else { return }
        enter(.lights)
        model.lab.projects.setDeveloped(roll: id, in: box)
        try? await Task.sleep(for: .seconds(seconds))
        guard !Task.isCancelled, self.holder == holder else { return }
        end()
        model.lab.openDeveloped(holder)
        try? await Task.sleep(for: .seconds(1.5))
        clear()
    }

    private func enter(_ next: Stage) { stage = next; stageBegan = Date() }

    /// Lights on now: the Roll is unsealed without waiting for the rest, which the contact sheet develops as any other.
    func lightsOn() {
        guard holder != nil, stage < .lights else { return }
        run?.cancel()
        stopWorkers()
        run = Task { [weak self] in await self?.finish(hold: 1.2) }
    }

    /// The darkroom is left. The Roll stays sealed if the light wasn't on yet.
    func leave() {
        guard holder != nil else { return }
        run?.cancel()
        end()
        clear()
    }

    private func end() {
        run = nil
        stopWorkers()
        holder = nil
    }

    private func clear() {
        guard holder == nil else { return }
        paper = nil
        frames = []
        stage = .developer
    }

    /// The bath agitated over a frame for `seconds`: it comes up sooner, and faster.
    func agitate(_ index: Int, seconds: Double) {
        guard stage == .developer, frames.indices.contains(index), frames[index].ready else { return }
        if frames[index].since == nil {
            guard Date().timeIntervalSince(began) > Self.lead else { return }
            frames[index].since = Date()
        }
        frames[index].gained += seconds
    }

    // MARK: The film

    /// The Roll's film (or recipe) on its photographs, one undo step, as choosing it on an ordinary Roll does.
    private func load(_ look: String?, on photos: [URL]) async {
        guard let look else { return }
        guard look.hasPrefix("film:") else {
            model.labApplyLook(look, to: photos)
            await model.applyTask?.value
            return
        }
        let film = String(look.dropFirst(5))
        guard let stock = model.films.first(where: { $0.id == film }), model.canChangeOthers else { return }
        var targets = photos
        if film == model.newPhotoFilm, let store = model.sidecarLookup?.store {
            // A photograph with no edits opens on that film already: it's left without any.
            targets = await Task.detached(priority: .userInitiated) {
                photos.filter { photo in (try? store.read(photo: photo))?.variants.first?.edits != nil }
            }.value
        }
        guard !targets.isEmpty else { return }
        // As choosing it from the menu: a slide is scanned, and a film brings its own paper.
        let keepPaper = model.previews.keepPaper, stocks = model.stocks
        let before = await model.changeEditsInBatches(targets, title: nil) { _, base in
            PreviewRules.choosing(film, paper: false, keepPaper: keepPaper, in: base, stocks: stocks)
        }
        if !before.isEmpty { model.registerSidecarUndo(before, action: "Load “\(stock.name)”") }
    }

    /// The photographs' edits, read as the sheet reads them: what their developed pictures are named by.
    private func readEdits(_ photos: [URL]) async {
        guard let store = model.library.store else { return }
        let reads = await Task.detached(priority: .userInitiated) { () -> [URL: [LibraryItemRead]] in
            var reads: [URL: [LibraryItemRead]] = [:]
            for photo in photos where VolumeReach.answers(photo.path) {
                if let sidecar = try? store.read(photo: photo) { reads[photo] = sidecar.items(of: photo) }
                else { reads[photo] = [LibraryItemRead(item: photo)] }
            }
            return reads
        }.value
        model.library.update(reads)
    }

    // MARK: The engine

    /// Helpers of their own, beside those of the open folder's thumbnails (which has none while the Roll is sealed).
    private func startWorkers() {
        workers = (0..<model.thumbnailHelpersNow).map { 100 + $0 }
        let count = workers.count
        for (offset, slot) in workers.enumerated() {
            let task = Task { [weak self] in
                guard let self else { return }
                for index in stride(from: offset, to: self.frames.count, by: count) {
                    guard !Task.isCancelled, self.frames.indices.contains(index) else { return }
                    let image = await self.picture(self.frames[index].photo, slot: slot)
                    guard !Task.isCancelled, self.frames.indices.contains(index) else { return }
                    self.frames[index].image = image
                    self.frames[index].failed = image == nil
                }
                self.release(slot)
            }
            model.thumbnailsDeveloping[slot] = (frames[offset < frames.count ? offset : 0].photo, task)
        }
    }

    private func stopWorkers() {
        for slot in workers {
            model.thumbnailsDeveloping[slot]?.task.cancel()
            release(slot)
        }
        workers = []
    }

    private func release(_ slot: Int) {
        guard workers.contains(slot) else { return }
        workers.removeAll { $0 == slot }
        model.thumbnailsDeveloping[slot] = nil
        if let engine = model.thumbnailEngines.removeValue(forKey: slot) { Task.detached(priority: .utility) { engine.stop() } }
        model.pumpThumbnails()
    }

    /// The photograph developed, as its contact sheet will show it; its own picture when it can't be.
    private func picture(_ photo: URL, slot: Int) async -> CGImage? {
        guard VolumeReach.answers(photo.path) else { return nil }
        let file = await Task.detached(priority: .userInitiated) { PhotoFile(url: photo) }.value
        guard file.size != nil else { return nil }
        for _ in 0..<100 where model.thumbnailStamp == nil {
            model.readThumbnailStamp()
            try? await Task.sleep(for: .milliseconds(100))
            if Task.isCancelled { return nil }
        }
        let store = model.editedThumbnails
        if let look = model.thumbnailLook(for: photo), let paths = model.engine?.paths {
            let there = await Task.detached(priority: .userInitiated) { store.key(for: file, look: look).map(store.contains) ?? false }.value
            if !there { _ = await model.developThumbnail(file, look: look, lookup: model.sidecarLookup, paths: paths, slot: slot) }
        }
        guard !Task.isCancelled else { return nil }
        // Named again: its exposure, once solved, is part of its look.
        let edited = model.developedEditedThumbnail(for: photo)
        return await Task.detached(priority: .userInitiated) {
            await PhotoThumbnails.shared.image(for: file, size: .medium, look: edited?.look, edited: edited?.store)
        }.value
    }
}

extension LabState {
    /// The darkroom is in front of the contact sheet: a sealed Roll is open, or its development is ending.
    var showsDarkroom: Bool { workspace == .contactSheet && darkroomHolder != nil }

    /// The Roll the darkroom shows.
    var darkroomHolder: Holder? {
        if let sealed = openSealedRoll { return sealed.holder }
        guard let holder = darkroom.holder, openView == holder.view else { return nil }
        return holder
    }

    /// The Roll just developed, listed on the contact sheet, its first photograph in hand as any list opened.
    func openDeveloped(_ holder: Holder) {
        guard workspace == .contactSheet, openView == holder.view else { return }
        note("Developed", "“\(projects.shortName(holder) ?? "")”")
        open(holder.view)
    }
}
