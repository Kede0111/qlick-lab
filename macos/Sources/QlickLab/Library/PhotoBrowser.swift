import AppKit
import ImageIO
import os
import SwiftUI

/// Metadata lets live refreshes keep unchanged thumbnails, including when a
/// session sidecar is written in the same folder. No image pixels are read here.
struct PhotoFile: Hashable, Sendable {
    let url: URL
    let name: String
    let modified: Date?
    let size: Int?

    init(url: URL, values: URLResourceValues? = nil) {
        self.url = url
        name = url.lastPathComponent
        let values = values ?? (try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]))
        modified = values?.contentModificationDate
        size = values?.fileSize
    }

    private init(url: URL, name: String, modified: Date?, size: Int?) {
        self.url = url; self.name = name; self.modified = modified; self.size = size
    }

    /// The photograph's `number`th variant, a duplicate: `IMG_0412.CR3 (2)`.
    func duplicate(_ id: String, number: Int) -> PhotoFile {
        PhotoFile(url: url.variant(id), name: "\(name) (\(number))", modified: modified, size: size)
    }

    /// The photograph a duplicate shows.
    var photo: PhotoFile { url.variantID == nil ? self : PhotoFile(url: url.photoFile, name: url.lastPathComponent, modified: modified, size: size) }
}

/// Folder browsing stays separate from the renderer.
enum PhotoFolder {
    static let extensions = Set(["jpg", "jpeg", "png", "tif", "tiff"] + EditorModel.rawExtensions)

    static func images(in directory: URL) throws -> [URL] {
        try snapshot(in: directory).map(\.url)
    }

    static func snapshot(in directory: URL) throws -> [PhotoFile] {
        try listing(in: directory).photos
    }

    /// Lists of photographs that aren't one folder: a whole project's rolls, a selection's frames. A list is
    /// named by a path that needn't exist (`<catalogue>/Views/<id>`, `ProjectStore.listFolder`); its sources are
    /// folders (every photograph in them, a URL with a directory path) or photographs. Nothing is made on disk.
    nonisolated(unsafe) private static var lists: [String: [URL]] = [:]
    private static let listsLock = NSLock()
    static func register(list: URL, sources: [URL]) {
        listsLock.lock(); defer { listsLock.unlock() }
        lists[list.labStandardized.path] = sources
    }
    /// Every list forgotten, when a catalogue closes: its lists name its photographs only.
    static func forgetLists() {
        listsLock.lock(); defer { listsLock.unlock() }
        lists = [:]
    }
    static func sources(ofList directory: URL) -> [URL]? {
        listsLock.lock(); defer { listsLock.unlock() }
        return lists[directory.labStandardized.path]
    }
    static func isList(_ directory: URL) -> Bool { sources(ofList: directory) != nil }
    /// The folders whose photographs a listing shows: the folder itself, or a list's sources' folders.
    static func folders(of directory: URL) -> [URL] {
        guard let sources = sources(ofList: directory) else { return [directory] }
        var seen: Set<String> = [], folders: [URL] = []
        for source in sources {
            let folder = source.hasDirectoryPath ? source : source.deletingLastPathComponent()
            if seen.insert(folder.labStandardized.path).inserted { folders.append(folder) }
        }
        return folders
    }
    /// The photographs removed from the lab (`ProjectStore.removed`), by standardized path: no listing
    /// shows them. Their files stay where they are.
    nonisolated(unsafe) private static var excludedPaths: Set<String> = []
    static var excluded: Set<String> {
        get { listsLock.lock(); defer { listsLock.unlock() }; return excludedPaths }
        set { listsLock.lock(); defer { listsLock.unlock() }; excludedPaths = newValue }
    }
    static func isExcluded(_ photo: URL) -> Bool { excluded.contains(photo.photoFile.labStandardized.path) }

    /// A photograph's key for its sidecar in a listing: its path.
    static func sidecarKey(_ photo: URL) -> String { photo.path }

    /// The folder's photographs in name order (folder by folder for a whole one), and the sidecars beside them
    /// (by `sidecarKey`), from one directory listing.
    static func listing(in directory: URL) throws -> (photos: [PhotoFile], sidecars: [String: PhotoFile]) {
        guard let sources = sources(ofList: directory) else { return try listing(in: directory, own: true) }
        // Each folder is listed once, however many of its photographs the list names. A folder gone (a disk not
        // connected) leaves its photographs out.
        typealias Listed = (photos: [PhotoFile], sidecars: [String: PhotoFile], byPath: [String: PhotoFile])
        var listed: [String: Listed] = [:]
        func folder(_ url: URL) throws -> Listed {
            let key = url.labStandardized.path
            if let known = listed[key] { return known }
            let read: (photos: [PhotoFile], sidecars: [String: PhotoFile])
            do { read = try listing(in: url, own: false) } catch is CancellationError { throw CancellationError() } catch { read = ([], [:]) }
            // Each photograph found by its path at once: a list of thousands from one folder (an import, a Box) once
            // looked through the whole folder for each of them.
            var byPath: [String: PhotoFile] = [:]
            for photo in read.photos {
                let path = photo.url.labStandardized.path
                if byPath[path] == nil { byPath[path] = photo }
            }
            let entry: Listed = (read.photos, read.sidecars, byPath)
            listed[key] = entry
            return entry
        }
        var photos: [PhotoFile] = [], sidecars: [String: PhotoFile] = [:], seen: Set<String> = []
        for source in sources {
            try Task.checkCancellation()
            let listing = try folder(source.hasDirectoryPath ? source : source.deletingLastPathComponent())
            // Both sides standardized: a path through a link (/private/tmp, /tmp) is still the photograph.
            let chosen = source.hasDirectoryPath ? listing.photos : listing.byPath[source.labStandardized.path].map { [$0] } ?? []
            for photo in chosen where seen.insert(photo.url.path).inserted {
                photos.append(photo)
                if let sidecar = listing.sidecars[sidecarKey(photo.url)] { sidecars[sidecarKey(photo.url)] = sidecar }
            }
        }
        return (photos, sidecars)
    }

    private static func listing(in directory: URL, own: Bool) throws -> (photos: [PhotoFile], sidecars: [String: PhotoFile]) {
        // A disk that doesn't answer (a NAS gone away) isn't waited for (`VolumeReach`).
        guard VolumeReach.answers(directory.path) else { throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: directory.path]) }
        var (photos, sidecars) = try sharedRead(directory)
        try Task.checkCancellation()
        // What was removed from the lab isn't listed (its file is still there).
        let excluded = excluded
        if !excluded.isEmpty { photos.removeAll { excluded.contains($0.url.labStandardized.path) } }
        // A DNG without a .qlick file may keep its ratings and edits inside it: it is read as its own sidecar.
        for photo in photos where DNGMetadata.isDNG(photo.url) && sidecars[sidecarKey(photo.url)] == nil { sidecars[sidecarKey(photo.url)] = photo }
        return (photos, sidecars)
    }

    /// A folder on a share read once at a time: what asks for it while it's being read (the sheet, the catalogue's
    /// index, the counts, after an Undo) waits for that reading instead of starting another. On a share, each listing of a
    /// folder of thousands of photographs is long, and several at once only make each one longer.
    private final class Reading: @unchecked Sendable {
        let done = DispatchGroup()
        var result: Result<(photos: [PhotoFile], sidecars: [String: PhotoFile]), Error>?
    }
    nonisolated(unsafe) private static var readings: [String: Reading] = [:]
    #if DEBUG
    /// For the tests: every folder read as one on a share (true) or none (false).
    nonisolated(unsafe) static var forceShared: Bool?
    #endif
    private static let readingsLock = NSLock()

    private static func sharedRead(_ directory: URL) throws -> (photos: [PhotoFile], sidecars: [String: PhotoFile]) {
        // On this Mac's own disks a reading is quick: each asks the disk as it is now.
        var shared = VolumeReach.volume(of: directory.path).map { !VolumeReach.isLocal($0) } ?? false
        #if DEBUG
        if let forced = forceShared { shared = forced }
        #endif
        guard shared else { return try readFolder(directory) }
        let key = directory.path
        readingsLock.lock()
        if let reading = readings[key] {
            readingsLock.unlock()
            // Waits as long as it's wanted: cancelled, it stops waiting.
            while reading.done.wait(timeout: .now() + .milliseconds(200)) == .timedOut { try Task.checkCancellation() }
            // The one reading it was stopped: this one, still wanted, reads it itself.
            if case .failure(let error) = reading.result!, error is CancellationError {
                try Task.checkCancellation()
                return try sharedRead(directory)
            }
            return try reading.result!.get()
        }
        let reading = Reading()
        reading.done.enter()
        readings[key] = reading
        readingsLock.unlock()
        let result = Result { try readFolder(directory) }
        readingsLock.lock()
        reading.result = result
        readings[key] = nil
        readingsLock.unlock()
        reading.done.leave()
        return try result.get()
    }

    /// The folder's photographs in name order and the sidecars beside them, as the disk lists them now.
    private static func readFolder(_ directory: URL) throws -> (photos: [PhotoFile], sidecars: [String: PhotoFile]) {
        let files = try FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey], options: [.skipsHiddenFiles])
        var photos: [PhotoFile] = [], sidecars: [String: PhotoFile] = [:]
        for url in files {
            try Task.checkCancellation()
            let ext = url.pathExtension.lowercased()
            let sidecar = PhotoSidecar.extensions.contains(ext)
            guard sidecar || extensions.contains(ext),
                  let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]),
                  values.isRegularFile == true else { continue }
            // Preserve the opened folder's spelling through symlinks.
            // Said to be a file: asked, the name would cost a look at the disk for each (a round trip on a share).
            let file = PhotoFile(url: directory.appendingPathComponent(url.lastPathComponent, isDirectory: false), values: values)
            if sidecar {
                // A .qsidecar wins over the former .qlick of the same photograph.
                let key = directory.appendingPathComponent(url.deletingPathExtension().lastPathComponent, isDirectory: false).path
                if ext == PhotoSidecar.fileExtension || sidecars[key] == nil { sidecars[key] = file }
            } else { photos.append(file) }
        }
        photos.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return (photos, sidecars)
    }
}

/// One decode at a time, with a bounded, disposable cache. RAW thumbnails use
/// only embedded previews: browsing must never trigger a full RAW development.
actor PhotoThumbnails {
    static let shared = PhotoThumbnails()
    private final class Cached {
        let file: PhotoFile
        /// The edited thumbnail's name (`previous(_:)` for the last engine's
        /// standing in for it), or nil for the embedded preview.
        let look: String?
        let image: CGImage
        init(file: PhotoFile, look: String?, image: CGImage) { self.file = file; self.look = look; self.image = image }
    }
    /// The film strip's size (its frames are 140 pt tall, up to about 210
    /// wide), and the grid's two (for pictures up to about 190 and 380
    /// points on their long side on a Retina screen).
    enum Size: Int, CaseIterable, Sendable {
        case strip = 432, medium = 384, large = 768
        static func grid(points: CGFloat, scale: CGFloat) -> Size { points * scale <= 384 ? .medium : .large }
    }
    /// `NSCache` takes calls from any thread: `held` reads it without waiting for the decodes.
    private nonisolated(unsafe) let caches: [Size: NSCache<NSURL, Cached>] = {
        var caches: [Size: NSCache<NSURL, Cached>] = [:]
        for (size, megabytes, count) in [(Size.strip, 48, 120), (.medium, 128, 400), (.large, 256, 200)] {
            let cache = NSCache<NSURL, Cached>()
            cache.totalCostLimit = megabytes * 1024 * 1024
            cache.countLimit = count
            caches[size] = cache
        }
        return caches
    }()

    private static func previous(_ key: String) -> String { "previous|" + key }

    #if DEBUG || SPEKTRAFILM_BENCHMARK
    /// Cells' requests, and those the in-memory cache answered, for GridBenchmark.
    static let cellCounts = OSAllocatedUnfairLock(initialState: (requests: 0, hits: 0))
    private func count(_ ahead: Bool, hit: Bool) {
        guard !ahead else { return }
        Self.cellCounts.withLock { $0.requests += 1; if hit { $0.hits += 1 } }
    }
    #else
    @inline(__always) private func count(_ ahead: Bool, hit: Bool) {}
    #endif

    /// The thumbnail `image(for:)` would give, if it's in memory: a cell made anew (the grid opened again) shows it at
    /// once, rather than blank until the reads before its own are done. Never asks the disk.
    nonisolated func held(for item: PhotoFile, size: Size = .strip, edited: EditedThumbnail?) -> CGImage? {
        guard let cache = caches[size] else { return nil }
        guard let edited else {
            let file = item.photo
            guard let cached = cache.object(forKey: file.url as NSURL), cached.look == nil, cached.file.keepsSame(as: file) else { return nil }
            return cached.image
        }
        guard let key = edited.store.key(for: item, look: edited.look), let cached = cache.object(forKey: item.url as NSURL),
              cached.look == key, cached.file.keepsSame(as: item) else { return nil }
        return cached.image
    }

    func image(for url: URL) -> CGImage? {
        image(for: PhotoFile(url: url))
    }

    /// An edited photograph's thumbnail when `edited` has one for `look`
    /// (its stored edits), else the embedded preview. `ahead`: read before
    /// a cell asks.
    func image(for item: PhotoFile, size: Size = .strip, look: String? = nil, edited: EditedThumbnailStore? = nil, ahead: Bool = false) -> CGImage? {
        guard !Task.isCancelled, let cache = caches[size] else { return nil }
        if let look, let edited, let key = edited.key(for: item, look: look) {
            if let cached = cache.object(forKey: item.url as NSURL), cached.file.keepsSame(as: item),
               cached.look == key || cached.look == Self.previous(key) && !edited.contains(key) { count(ahead, hit: true); return cached.image }
            if let image = edited.image(key, maxPixels: size.rawValue) {
                count(ahead, hit: false)
                cache.setObject(Cached(file: item, look: key, image: image), forKey: item.url as NSURL, cost: image.bytesPerRow * image.height)
                return image
            }
            // After an update, the last engine's until this one's is made.
            if let previous = edited.previousKey(for: item, look: look), let image = edited.image(previous, maxPixels: size.rawValue) {
                count(ahead, hit: false)
                cache.setObject(Cached(file: item, look: Self.previous(key), image: image), forKey: item.url as NSURL, cost: image.bytesPerRow * image.height)
                return image
            }
        }
        // A duplicate shows its photograph's embedded preview.
        let file = item.photo
        let url = file.url
        if let cached = cache.object(forKey: url as NSURL), cached.file.keepsSame(as: file), cached.look == nil { count(ahead, hit: true); return cached.image }
        count(ahead, hit: false)
        // The copy kept on this Mac first; else the file is read once, and its copy kept for next time.
        var image = EmbeddedThumbnails.cached(file, maxPixels: size.rawValue)
        if image == nil, let read = EmbeddedThumbnails.read(file) {
            EmbeddedThumbnails.store(read, for: file)
            image = size.rawValue >= EmbeddedThumbnails.side ? read : EmbeddedThumbnails.cached(file, maxPixels: size.rawValue) ?? read
        }
        guard !Task.isCancelled else { return nil }
        if let image { cache.setObject(Cached(file: file, look: nil, image: image), forKey: url as NSURL, cost: image.bytesPerRow * image.height) }
        return image
    }
}

/// The film strip (§4.4): the library's photographs, as filtered, laid edge
/// to edge on black film at their own proportions, the current frame at full
/// strength and the others dimmed. A 12 pt rebate under the frames carries
/// the pencil under the current one. No numbers, no names. The library lists
/// the folder (`EditorCanvas` keeps it current); thumbnails never wait for
/// the ratings.
struct PhotoBrowser: View {
    let model: EditorModel
    /// A click takes the keys, so ← and → move on from there.
    @FocusState private var focused: Bool
    /// Brings the current frame back to the middle once the window has
    /// stopped changing size.
    @State private var settling = StripSettling()
    /// Where the strip is scrolled to: which frames are built.
    @State private var watch = ScrollWatch()
    /// The strip's width, once it has one.
    @State private var viewWidth: CGFloat?
    /// The strip's scroll view, for its scrollbar.
    @State private var scrubber = StripScrubberLink()

    /// The pencil under the current frame: as heavy as the grid's yellow
    /// box, so it still reads under a pick's box (round 21). It sits 3 pt
    /// into the rebate, clear of the box's bottom side.
    static let pencilWidth: CGFloat = 4

    /// The picture's height: the strip less its top padding, its rebate and its scrollbar.
    static let pictureHeight = Theme.Size.strip - Theme.Size.stripTopPadding - Theme.Size.stripRebate - Theme.Size.stripScrubber

    /// Frames are built this far either side of the strip's view, so a
    /// scroll finds the next ones there already.
    static let margin: CGFloat = 400

    /// A frame's width: the picture's height at its photograph's proportions.
    static func frameWidth(_ file: PhotoFile, ratios: [URL: CGFloat]) -> CGFloat {
        (pictureHeight * (ratios[file.url] ?? PhotoAspects.fallback)).rounded()
    }

    /// The photographs the strip shows, and their frames laid out.
    static func row(_ model: EditorModel) -> (shown: [PhotoFile], layout: StripLayout) {
        let shown = model.library.filtering ? [] : model.shownPhotos
        let ratios = model.aspects.ratios
        return (shown, StripLayout(widths: shown.map { frameWidth($0, ratios: ratios) }))
    }

    /// The scroll offset that puts the current frame in the middle, as far
    /// as the row's ends let it; nil without one or before the strip has a width.
    private static func centred(_ model: EditorModel, in watch: ScrollWatch) -> CGFloat? {
        let (shown, layout) = row(model)
        guard let item = model.sourceItem, let visible = watch.visible, visible.width > 0,
              let index = shown.firstIndex(where: { $0.url == item }) else { return nil }
        return StripSettling.target(middle: layout.middle(of: index), visible: visible.width, content: layout.width)
    }

    /// Puts the current frame in the middle at once.
    private static func centre(_ model: EditorModel, in watch: ScrollWatch) {
        if let target = centred(model, in: watch) { watch.scroll(x: target) }
    }

    /// After a resize: the current frame glides back to the middle, in one
    /// movement, unless it's there already (or as near as the row's ends
    /// let it). Not while the grid covers the strip or folds back into it.
    private static func recentre(model: EditorModel, in settling: StripSettling, watch: ScrollWatch) {
        guard model.mode == .photo, !model.sheetFolding, let visible = watch.visible,
              let target = centred(model, in: watch), abs(target - visible.minX) >= 1 else { return }
        settling.glide(to: target)
    }

    /// The row was laid out anew from the same photographs, as their shapes
    /// were read: the current frame, or the one in the middle if it's out
    /// of view, stays where it is on screen, rather than the row sliding
    /// under it.
    private static func hold(_ model: EditorModel, from old: StripLayout, to new: StripLayout, in watch: ScrollWatch) {
        guard old.count == new.count, let visible = watch.visible, visible.width > 0 else { return }
        let current = model.sourceItem.flatMap { item in model.shownPhotos.firstIndex { $0.url == item } }
        let shown = current.map { old.xs[$0] < visible.maxX && old.xs[$0] + old.widths[$0] > visible.minX } ?? false
        guard let index = shown ? current : old.index(at: visible.midX) else { return }
        let x = visible.minX + new.middle(of: index) - old.middle(of: index)
        watch.scroll(x: min(max(x, 0), max(new.width - visible.width, 0)))
    }

    /// The row of frames `widths` wide, edge to edge but for the gaps.
    nonisolated static func rowWidth(_ widths: [CGFloat]) -> CGFloat {
        widths.reduce(0, +) + CGFloat(max(widths.count - 1, 0)) * Theme.Size.stripGap
    }

    var body: some View {
        let library = model.library
        let selected = model.selection.selected
        let aspects = model.aspects
        // Reads the shapes, so a shape learnt redraws the strip.
        let (shown, layout) = Self.row(model)
        // Only the frames in or near view are built, each where the row puts it.
        let left = watch.origin.x - Self.margin
        let built = layout.indices(from: left, to: left + Self.margin * 2 + ScrollWatch.step + (viewWidth ?? 1600))
        let frames = built.map { (index: $0, file: shown[$0]) }
        ScrollView(.horizontal) {
            ZStack(alignment: .topLeading) {
                ForEach(frames, id: \.file.url) { frame in
                    let file = frame.file
                    StripFrame(file: file, width: layout.widths[frame.index],
                               current: file.url == model.sourceItem, selected: selected.contains(file.url),
                               summary: library.summary(for: file.url), readOnly: library.readOnly,
                               edited: model.editedThumbnail(for: file.url), names: model.lab.sheet.fileNames,
                               lab: model.lab, dragCount: selected.contains(file.url) ? max(selected.count, 1) : 1) { visible in
                        model.thumbnailShown(file, visible)
                    } loaded: { image in
                        aspects.note(file.url, image: image)
                    } placed: { place in
                        model.places.strip[file.url] = place
                    } open: {
                        let modifiers = NSEvent.modifierFlags
                        focused = true
                        model.click(file.url, command: modifiers.contains(.command), shift: modifiers.contains(.shift))
                    }
                    .contextMenu { LibraryContextMenu(model: model, item: file.url) }
                    .offset(x: layout.xs[frame.index])
                }
                // A pick's box reaches past its frame, over the gap and the
                // frames beside it, so the boxes are drawn above every frame,
                // placed as the frames are (as the grid draws its own).
                ForEach(frames, id: \.file.url) { frame in
                    ZStack {
                        if model.lab.sheet.showMarks, library.summary(for: frame.file.url).flag == .pick {
                            BoxInk(name: frame.file.name, picked: true, inStrip: true)
                        }
                    }
                    .frame(width: layout.widths[frame.index], height: Self.pictureHeight)
                    .offset(x: layout.xs[frame.index])
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            // The row's exact width, from the frames' own.
            .frame(width: layout.width, alignment: .topLeading)
            // Inside the scroll view, so the boxes' tops show in it.
            .padding(.top, Theme.Size.stripTopPadding)
            .background(EnclosingScrollView { [model, watch] scrollView in
                settling.scrollView = scrollView
                watch.attach(scrollView)
                scrubber.scrollView = scrollView
                Self.centre(model, in: watch)
            })
        }
        .scrollIndicators(.never)
        // A scrollbar to drag along the roll with the mouse, in its own place under the names.
        .padding(.bottom, Theme.Size.stripScrubber)
        .overlay(alignment: .bottom) { StripScrubber(link: scrubber).frame(height: Theme.Size.stripScrubber) }
        // Centred when it changes, not held there. A resize keeps the row
        // where it is; once it's over, the current frame glides back to the
        // middle (`StripSettling`).
        .onChange(of: model.sourceItem) { _, _ in Self.centre(model, in: watch) }
        .onChange(of: library.loading) { _, loading in if !loading { Self.centre(model, in: watch) } }
        .onChange(of: library.filtering) { _, filtering in if !filtering { Self.centre(model, in: watch) } }
        .onChange(of: layout) { old, new in Self.hold(model, from: old, to: new, in: watch) }
        .onAppear {
            Self.centre(model, in: watch)
            settling.settle = { [model, settling, watch] in Self.recentre(model: model, in: settling, watch: watch) }
        }
        .onGeometryChange(for: CGFloat.self, of: \.size.width) { width in
            let first = viewWidth == nil
            viewWidth = width
            settling.widthChanged(width)
            // The strip appearing: centred once it has a width.
            if first { Self.centre(model, in: watch) }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        // ← and → open the previous and next photograph; with ⇧ they select
        // a range and the current photograph stays.
        .onKeyPress(keys: [.leftArrow, .rightArrow], phases: [.down, .repeat]) { press in
            // Arrow keys also carry the numeric pad and function flags.
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            model.move(by: press.key == .leftArrow ? -1 : 1, extending: press.modifiers.contains(.shift))
            return .handled
        }
        .frame(height: Theme.Size.strip)
        .background(Theme.film)
        .overlay {
            // Only an active filter waits for the ratings.
            if library.loading || library.filtering { ProgressView().controlSize(.small) }
            else if library.failed { StripNote(text: "This folder couldn’t be read.") }
            else if library.files.isEmpty { StripNote(text: library.directory == nil ? "Nothing open. Choose an Archive, a Box or a Roll in the sidebar." : "No supported photographs in this folder.") }
        }
        .disabled(model.cropping)
        .accessibilityLabel("Film Strip")
    }
}

/// Tells the strip when the window has stopped changing size: at the end
/// of a live resize or of the full-screen animation, or a moment after the
/// last change of the strip's width otherwise (zoom, tiling, the inspector
/// sliding in or out). Nothing moves during the change itself.
@MainActor final class StripSettling {
    /// The re-centring's length.
    static let duration: TimeInterval = 0.35
    /// How long the width stays put before a change made without a live
    /// resize counts as over.
    static let quiet: TimeInterval = 0.25

    /// Called once the size has settled.
    var settle: (() -> Void)?
    /// The strip's scroll view, under SwiftUI's.
    weak var scrollView: NSScrollView?
    private var width: CGFloat?
    /// Between the start and the end of the full-screen animation.
    private var transitioning = false
    private var pending: DispatchWorkItem?
    // Written on the main actor; read once more by deinit, when nothing else holds the object.
    nonisolated(unsafe) private var observers: [NSObjectProtocol] = []
    private var glider: Glider?

    init() {
        let centre = NotificationCenter.default
        let observe = { (name: Notification.Name, action: @escaping @MainActor @Sendable (StripSettling) -> Void) in
            self.observers.append(centre.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                // The editing window's own, not Settings'.
                guard note.object is EditorWindow else { return }
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
            observe(name) { $0.transitioning = true; $0.pending?.cancel() }
        }
        for name in [NSWindow.didEnterFullScreenNotification, NSWindow.didExitFullScreenNotification] {
            observe(name) { $0.transitioning = false; $0.settled() }
        }
        // Full screen resizes the window as a live resize too, ended at
        // once, while its animation still has a while to run.
        observe(NSWindow.didEndLiveResizeNotification) { if !$0.transitioning { $0.settled() } }
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    func widthChanged(_ width: CGFloat) {
        let first = self.width == nil
        self.width = width
        pending?.cancel()
        // The first width is the strip appearing, already centred; a live
        // resize and the full-screen animation say when they end.
        guard !first, !transitioning, !NSApp.windows.contains(where: { $0 is EditorWindow && $0.inLiveResize }) else { return }
        settle(after: Self.quiet)
    }

    private func settle(after delay: TimeInterval) {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.settled() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func settled() {
        pending?.cancel()
        pending = nil
        settle?()
    }

    /// Scrolls the strip to `x` over `duration`, easing in and out; at once
    /// with Reduce Motion. Moved frame by frame: SwiftUI's animated
    /// `scrollTo` takes its own quick curve whatever the animation asks,
    /// in steps of 40 pt, and to the lazy stack's idea of the middle.
    func glide(to x: CGFloat) {
        guard let scrollView else { return }
        glider?.stop()
        guard !SheetFlight.reduceMotion else { return Glider.place(scrollView, at: x) }
        let glider = Glider(scrollView: scrollView, to: x, duration: Self.duration)
        self.glider = glider
        glider.start()
    }

    /// The scroll offset that puts `middle` (in the row) in the middle of a
    /// strip `visible` wide, as far as a row `content` wide goes.
    static func target(middle: CGFloat, visible: CGFloat, content: CGFloat) -> CGFloat {
        min(max(middle - visible / 2, 0), max(content - visible, 0))
    }
}

/// One glide of the strip's clip view, a step each display frame.
@MainActor private final class Glider: NSObject {
    private weak var scrollView: NSScrollView?
    private let from: CGFloat, to: CGFloat, duration: TimeInterval
    private var link: CADisplayLink?
    private var began: CFTimeInterval?

    init(scrollView: NSScrollView, to: CGFloat, duration: TimeInterval) {
        self.scrollView = scrollView
        self.from = scrollView.contentView.bounds.origin.x
        self.to = to
        self.duration = duration
    }

    func start() {
        guard let scrollView else { return }
        let link = scrollView.displayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        guard let scrollView else { return stop() }
        let began = self.began ?? link.timestamp
        self.began = began
        let t = min((link.targetTimestamp - began) / duration, 1)
        // Ease in and out (smoothstep).
        let eased = t * t * (3 - 2 * t)
        Self.place(scrollView, at: from + (to - from) * eased)
        if t >= 1 { stop() }
    }

    static func place(_ scrollView: NSScrollView, at x: CGFloat) {
        let clip = scrollView.contentView
        clip.setBoundsOrigin(NSPoint(x: x, y: clip.bounds.origin.y))
        scrollView.reflectScrolledClipView(clip)
    }
}

/// Hands over the AppKit scroll view a SwiftUI one is drawn in.
private struct EnclosingScrollView: NSViewRepresentable {
    let found: (NSScrollView?) -> Void
    func makeNSView(context: Context) -> Probe { Probe(found: found) }
    func updateNSView(_ view: Probe, context: Context) { view.found = found }

    final class Probe: NSView {
        var found: (NSScrollView?) -> Void
        init(found: @escaping (NSScrollView?) -> Void) {
            self.found = found
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            found(enclosingScrollView)
        }
    }
}

private struct StripNote: View {
    let text: String
    var body: some View { Text(text).font(Theme.serif(14, italic: true)).foregroundStyle(Theme.dim) }
}

/// One frame of the strip: the picture, dimmed unless it's current, and the
/// rebate under it.
private struct StripFrame: View {
    let file: PhotoFile
    let width: CGFloat
    /// The open photograph: at full strength, with the pencil under it.
    let current: Bool
    /// Selected for the context menu: at full strength, with a finer pencil under it.
    let selected: Bool
    let summary: LibrarySummary
    let readOnly: Bool
    let edited: EditedThumbnail?
    /// File Names, as the contact sheet has them: on the strip's edge or under the frame.
    let names: SheetOptions.FileNames
    /// Dragged, the photographs go to a Box or a Roll in the sidebar: the selection if it's in it.
    let lab: LabState
    let dragCount: Int
    /// On and off screen: what's shown is developed first.
    let shown: (Bool) -> Void
    let loaded: (CGImage) -> Void
    /// Where its picture is drawn, for the grid's flight; nil once gone.
    let placed: (ThumbnailPlaces.Place?) -> Void
    let open: () -> Void
    @State private var image: CGImage?
    @State private var visible = false

    private struct Load: Hashable { let file: PhotoFile; let edited: EditedThumbnail? }

    var body: some View {
        Button(action: open) {
            VStack(spacing: 0) {
                StripPicture(image: image, width: width, current: current, selected: selected, rejected: summary.flag == .reject)
                    .overlay { PhotoMarks(summary: lab.sheet.showMarks ? summary : summary.unmarked, name: file.name, stack: lab.projects.stackBadge(file.url)) }
                    .modifier(PlaceReport(image: image, placed: placed))
                ZStack(alignment: .top) {
                    if current {
                        PencilStroke().pencil(width: PhotoBrowser.pencilWidth).frame(height: Theme.pencilHeight).padding(.top, 3)
                    } else if selected {
                        // The rest of the selection in the same red pencil, finer.
                        PencilStroke().pencil(width: PhotoBrowser.pencilWidth * 0.5).frame(height: Theme.pencilHeight * 0.7).padding(.top, 3)
                    }
                }
                .frame(width: width, height: Theme.Size.stripRebate, alignment: .top)
                .overlay(alignment: .topLeading) {
                    if names != .off, !current, !selected {
                        Text((file.name as NSString).deletingPathExtension)
                            .font(.system(size: 8, weight: .medium)).foregroundStyle(names == .edge ? Color(white: 0.55) : Theme.label)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth: width, alignment: .leading)
                            .padding(.leading, 1)
                    }
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(StripFrameStyle())
        .photoDrag(lab, file.url, image: image, count: dragCount)
        .help(PhotoMarks.help(file.name, summary: summary, readOnly: readOnly))
        .accessibilityLabel(PhotoMarks.accessibilityLabel(file.name, summary: summary))
        .accessibilityAddTraits(current || selected ? [.isSelected] : [])
        .onAppear { visible = true; shown(true) }
        .onDisappear { visible = false; image = nil; shown(false) }
        .task(id: visible ? Load(file: file, edited: edited) : nil) {
            guard visible else { return }
            let file = file, edited = edited
            if image == nil, let held = PhotoThumbnails.shared.held(for: file, edited: edited) { image = held }
            let request = Task.detached(priority: .utility) {
                await PhotoThumbnails.shared.image(for: file, look: edited?.look, edited: edited?.store)
            }
            let result = await withTaskCancellationHandler {
                await request.value
            } onCancel: { request.cancel() }
            guard !Task.isCancelled else { return }
            // An edited thumbnail on its way keeps the last one shown.
            if let result { image = result; loaded(result) }
        }
    }
}

/// The picture, filling its frame. Frames not current are at 0.42, 0.75
/// under the pointer and 0.9 pressed; a reject is greyed further.
private struct StripPicture: View {
    let image: CGImage?
    let width: CGFloat
    let current: Bool
    let selected: Bool
    let rejected: Bool
    @Environment(\.stripFrameState) private var state

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
            } else {
                Theme.blank
            }
        }
        .frame(width: width, height: PhotoBrowser.pictureHeight)
        .clipped()
        .opacity(opacity)
    }

    private var opacity: Double {
        if rejected { return PhotoMarks.rejectOpacity(inStrip: true, current: current || selected) }
        if current || selected { return 1 }
        return state.pressed ? 0.9 : state.hovered ? 0.75 : Theme.stripDim
    }
}

private struct StripFrameState: Equatable { var hovered = false, pressed = false }

private extension EnvironmentValues {
    @Entry var stripFrameState = StripFrameState()
}

private struct StripFrameStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Hovering(configuration: configuration) }

    private struct Hovering: View {
        let configuration: Configuration
        @State private var hovered = false
        var body: some View {
            configuration.label
                .environment(\.stripFrameState, StripFrameState(hovered: hovered, pressed: configuration.isPressed))
                .onHover { hovered = $0 }
        }
    }
}

/// The grid's handle (§4.4): at the strip's right end the film rises into a
/// tongue cut on the slant, like the start of a roll, with an arrow pointing
/// up. It rises a little under the pointer. A click, or G, opens the grid.
struct StripLeader: View {
    let model: EditorModel
    @State private var hovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    static let width: CGFloat = 92
    static let height: CGFloat = 24
    static let raised: CGFloat = 30
    /// The slant takes the first 28 pt.
    nonisolated static let slant: CGFloat = 28

    var body: some View {
        // The leader shows and hides the film strip (⌥⌘F); its arrow points the way it goes.
        Button { model.toggleFilmstrip() } label: {
            LeaderShape()
                .fill(Theme.film)
                .frame(width: Self.width, height: hovered ? Self.raised : Self.height)
                .overlay(alignment: .topTrailing) {
                    LeaderArrow()
                        .stroke(hovered ? Theme.paper : Theme.label, style: StrokeStyle(lineWidth: 2, lineCap: .square, lineJoin: .miter))
                        .frame(width: 12.7, height: 6.4)
                        .rotationEffect(.degrees(model.filmstripVisible ? 180 : 0))
                        // The arrow's box: 9 pt square, 22 pt from the right, 10 from the top.
                        .padding(.trailing, 22 + 4.5 - 6.35)
                        .padding(.top, 10 + 4.5 - 6.36 - (hovered ? 1 : 0))
                }
                .contentShape(LeaderShape())
                .frame(height: Self.raised, alignment: .bottom)
        }
        .buttonStyle(.plain)
        .onHover { over in
            withAnimation(reduceMotion ? nil : .timingCurve(0.3, 1.5, 0.5, 1, duration: 0.28)) { hovered = over }
        }
        .help(model.filmstripVisible ? "Hide the film strip (⌥⌘F)" : "Show the film strip (⌥⌘F)")
        .accessibilityLabel(model.filmstripVisible ? "Hide the film strip" : "Show the film strip")
    }
}

/// The tongue: `polygon(0 100%, 28px 0, 100% 0, 100% 100%)`.
private struct LeaderShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + StripLeader.slant, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// A chevron, its point at the top middle of the rect; turned over, it points down.
struct LeaderArrow: Shape {
    var down = false
    func path(in rect: CGRect) -> Path {
        var path = Path()
        let (top, bottom) = down ? (rect.maxY, rect.minY) : (rect.minY, rect.maxY)
        path.move(to: CGPoint(x: rect.minX, y: bottom))
        path.addLine(to: CGPoint(x: rect.midX, y: top))
        path.addLine(to: CGPoint(x: rect.maxX, y: bottom))
        return path
    }
}

/// The film strip's and grid's context menu. It acts on the selection if the
/// clicked photograph is in it, otherwise on that photograph alone, as in
/// Finder.
struct LibraryContextMenu: View {
    let model: EditorModel
    let item: URL

    // The contact sheet's menu (`SheetMenu`), the same in the grid and the film strip.
    var body: some View {
        let targets = model.contextTargets(item)
        let lab = model.lab, keys = lab.keys
        let several = targets.count > 1 ? " (\(targets.count) frames)" : ""
        let editing = model.canChangeEdits
        // Kept short, as Develop's: what's reached for at the root, the rest in drawers one step in.
        Button("Open in Develop") { model.click(item); lab.show(.develop); if model.mode == .grid { model.editCurrent() } }
        Button("See Larger") { model.click(item); lab.loupe = item }
        Button(targets.count > 1 ? "Compare the \(targets.count) Frames" : "Compare with the Next") { lab.compareSelection() }
        Divider()
        // The same keys as the menu bar's and Develop's menu.
        Button("Copy Edits") { model.copyEdits(from: item) }.disabled(!editing)
            .keyboardShortcut("c", modifiers: [.command, .shift])
        Button("Paste Edits" + several) { model.pasteEdits(onto: targets) }.disabled(!editing || model.copiedEdits == nil)
            .keyboardShortcut("v", modifiers: [.command, .shift])
        Menu("Apply Recipe" + several) {
            ForEach(model.listedPresets) { preset in Button(preset.name) { model.labApply(preset, to: targets) } }
            RecipePartsMenu(model: model)
        }.disabled(!editing || !model.canChangePresets || model.listedPresets.isEmpty)
        Menu("More Edits") {
            Button("Copy Edits…") { model.copyEditsChoosing(from: item) }.disabled(!editing)
                .keyboardShortcut("c", modifiers: [.command, .shift, .option])
            Button("Paste from Previous" + several) { model.pasteFromPrevious(onto: targets) }.disabled(!editing || model.previousEdits == nil)
                .keyboardShortcut("v", modifiers: [.command, .shift, .option])
            Divider()
            // Each photograph's own, as "Apply Recipe with Auto WB & Exposure" gives them, without a recipe.
            Button("Auto White Balance" + several) { model.labAuto(whiteBalance: true, exposure: nil, to: targets) }.disabled(!editing)
                .help(RecipeParts.autoWhiteBalanceHelp)
            Button(LabExposure.auto.action + several) { model.labAuto(whiteBalance: false, exposure: .auto, to: targets) }.disabled(!editing)
                .help(LabExposure.autoHelp)
            Button(LabExposure.asShot.action + several) { model.labAuto(whiteBalance: false, exposure: .asShot, to: targets) }.disabled(!editing)
                .help(LabExposure.asShotHelp)
            Menu("Apply Recipe with Auto WB & Exposure" + several) {
                ForEach(model.listedPresets) { preset in Button(preset.name) { model.labApply(preset, to: targets, adapting: true) } }
                RecipePartsMenu(model: model)
            }.disabled(!editing || !model.canChangePresets || model.listedPresets.isEmpty)
            .help("The recipe’s look; each photograph keeps its own white balance and exposure")
            ForEach(PresetSection.allCases, id: \.self) { section in
                let presets = SectionPresets.shared.list(section)
                Menu("Apply \(section.title)" + several) {
                    ForEach(presets, id: \.name) { preset in Button(preset.name) { model.labApplySection(preset, section, to: targets) } }
                }.disabled(!editing || presets.isEmpty)
            }
            Divider()
            Button("New Version (Virtual Copy)") { model.duplicate(targets) }.disabled(!editing)
                .keyboardShortcut("d", modifiers: .command)
        }
        Button("Reset Edits" + several) { model.resetEdits(of: targets) }.disabled(!editing)
            .keyboardShortcut("r", modifiers: [.command, .shift])
        Divider()
        Menu("Marks") {
            Button("Pick" + several) { model.setFlag(Self.allFlagged(targets, .pick, model) ? nil : .pick, targets: targets) }
                .keyboardShortcut(Self.key(keys.key(.pick)), modifiers: [])
            Button("Reject" + several) { model.setFlag(Self.allFlagged(targets, .reject, model) ? nil : .reject, targets: targets) }
                .keyboardShortcut(Self.key(keys.key(.reject)), modifiers: [])
            Button("Clear the Mark") { model.setFlag(nil, targets: targets) }
                .keyboardShortcut(Self.key(keys.key(.unmark)), modifiers: [])
            Divider()
            Section("Rating") {
                ForEach(0...5, id: \.self) { stars in
                    Button(stars == 0 ? "None" : String(repeating: "★", count: stars)) { model.setRating(stars, targets: targets) }
                        .keyboardShortcut(KeyEquivalent(Character("\(stars)")), modifiers: [])
                }
            }
            if ColorLabel.inInterface {
                Divider()
                LabelMenuItems(model: model, targets: targets)
            }
        }
        Menu("Boxes & Rolls") { BoxMenuItems(lab: lab, frames: targets.map(\.photoFile)) }
        Divider()
        Button("Export" + several + "…") { model.exportPanel(targets) }.disabled(!model.canExport(targets))
            .keyboardShortcut("e", modifiers: [.command, .shift])
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting(Array(Set(targets.map(\.photoFile)))) }
        Divider()
        Button(targets.count > 1 ? "Remove \(targets.count) Photographs…" : "Remove…") {
            lab.requestRemove(targets)
        }.disabled(!model.canDelete)
    }

    private static func allFlagged(_ targets: [URL], _ flag: PhotoSidecar.Flag, _ model: EditorModel) -> Bool {
        !targets.isEmpty && targets.allSatisfy { model.library.summary(for: $0).flag == flag }
    }

    private static func key(_ key: String) -> KeyEquivalent { KeyEquivalent(Character(key.isEmpty ? " " : String(key.prefix(1)))) }
}
