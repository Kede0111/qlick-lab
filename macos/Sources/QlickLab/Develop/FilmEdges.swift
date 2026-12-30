// Qlick Lab — GPL-3.0-only.
import AppKit
import Foundation
import ImageIO

/// The photograph as it lies on its film, found in a scan that shows its borders, and the crop there was before it was
/// cut there: Film Edges off, that one comes back.
struct FilmCut: Codable, Equatable, Sendable {
    /// The frame found, a fraction of the unrotated scan turned by `angle`, as `CropSettings.rect` is.
    var rect: CGRect
    var angle: Double
    /// How far inside it the crop is, as a share of the scan's long side.
    var margin: Double
    var before: Before

    struct Before: Equatable, Sendable {
        var rect: CGRect
        var aspect: CropAspect
        var custom: CGSize
        var angle: Double
    }

    /// The frame less its margin, on a scan of `size`: a fraction still.
    func inside(_ size: CGSize) -> CGRect {
        let inset = margin * max(size.width, size.height)
        return rect.insetBy(dx: inset / max(size.width, 1), dy: inset / max(size.height, 1))
    }
}

/// Stored as a list, whole or not at all: a sidecar's changes are merged and undone key by key, and half of it means nothing.
extension FilmCut {
    init(from decoder: Decoder) throws {
        var list = try decoder.unkeyedContainer()
        rect = try list.decode(CGRect.self); angle = try list.decode(Double.self); margin = try list.decode(Double.self)
        before = Before(rect: try list.decode(CGRect.self), aspect: try list.decode(CropAspect.self),
                        custom: try list.decode(CGSize.self), angle: try list.decode(Double.self))
    }
    func encode(to encoder: Encoder) throws {
        var list = encoder.unkeyedContainer()
        try list.encode(rect); try list.encode(angle); try list.encode(margin)
        try list.encode(before.rect); try list.encode(before.aspect); try list.encode(before.custom); try list.encode(before.angle)
    }
}

/// Finds the film's edges in a scan (the engine's `spektrafilm_io::film_edges`).
enum FilmEdges {
    struct Found: Equatable, Sendable {
        var rect: CGRect
        var angle: Double
        /// The picture it was read on: the scan's proportions.
        var size: CGSize
    }

    /// The long side the engine reads a scan at (`ANALYSIS_LONG`).
    static let longSide = 1536
    static let marginKey = "qlick.filmEdgeMargin"
    /// The margin for the next ones, in hundredths of the long side.
    static let usualMargin = 0.4
    static let margins = 0.0...3.0
    static var margin: Double {
        get { min(max(UserDefaults.standard.object(forKey: marginKey) as? Double ?? usualMargin, margins.lowerBound), margins.upperBound) }
        set { UserDefaults.standard.set(newValue, forKey: marginKey) }
    }

    /// The photograph in `file`, or nil when it shows no edges to be sure of. An error when it can't be read.
    static func find(in file: URL, engine: EngineClient) async throws -> Found? {
        let readings = ScanReadings.shared
        let key = await Task.detached(priority: .userInitiated) { ScanReadings.key(file) }.value
        if let key, let known = readings.frame(key) { return known }
        let scratch = engine.directory.appendingPathComponent("film-\(UUID().uuidString).rgb")
        defer { try? FileManager.default.removeItem(at: scratch) }
        let read = await Task.detached(priority: .userInitiated) { () -> CGSize? in
            guard let (bytes, width, height) = picture(of: file).flatMap(pixels), (try? bytes.write(to: scratch)) != nil else { return nil }
            return CGSize(width: width, height: height)
        }.value
        guard let size = read else { throw EngineError(message: "\(file.lastPathComponent) can’t be read.") }
        let (_, answer) = try await engine.request(["command": EngineCommand.filmEdges.json, "input": .string(scratch.path),
                                                    "width": .number(size.width), "height": .number(size.height)])
        let frame = answer["frame"]
        guard case .number(let x) = frame["x"], case .number(let y) = frame["y"], case .number(let width) = frame["width"],
              case .number(let height) = frame["height"] else {
            if let key { readings.keep(nil, for: key) }
            return nil
        }
        let found = Found(rect: CGRect(x: x, y: y, width: width, height: height), angle: frame["angle"].double, size: size)
        if let key { readings.keep(found, for: key) }
        return found
    }

    /// The file's picture, reduced, as it's held upright.
    static func picture(of file: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
        ] as CFDictionary)
    }

    /// `image` as RGB bytes with rows from the top.
    private static func pixels(of image: CGImage) -> (Data, Int, Int)? {
        autoreleasepool {
            let (width, height) = (image.width, image.height)
            var padded = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = padded.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            var bytes = Data(count: width * height * 3)
            bytes.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) in
                for pixel in 0..<width * height {
                    out[pixel * 3] = padded[pixel * 4]; out[pixel * 3 + 1] = padded[pixel * 4 + 1]; out[pixel * 3 + 2] = padded[pixel * 4 + 2]
                }
            }
            return (bytes, width, height)
        }
    }
}

extension CropSettings {
    /// What it may store that the defaults table lacks, so that a sidecar loses it when it goes (`SidecarPatch.known`).
    static let keys = JSONValue.object(["film": .bool(true)])

    /// Cropped to `found`, `margin` inside it (a share of the long side). A photograph straightened already keeps its
    /// angle, and one cropped to a ratio its ratio; `turn` is another angle to keep.
    func filmed(_ found: FilmEdges.Found, margin: Double, turn: Double? = nil) -> CropSettings {
        let before = film?.before ?? .init(rect: rect, aspect: aspect, custom: custom, angle: angle)
        let frame = FilmCut(rect: found.rect, angle: found.angle, margin: margin, before: before)
        let size = found.size, inside = frame.inside(size).scaled(to: size)
        var next = self
        next.film = frame
        next.angle = turn ?? (before.angle != 0 ? before.angle : found.angle)
        // The ratio it was cropped to, unless it was the scan's own.
        var ratio: CGFloat?
        if ![.original, .freeform].contains(before.aspect), before.rect != Self.full {
            ratio = before.rect.width * size.width / max(before.rect.height * size.height, 1e-9)
        }
        next.rect = CropGeometry.fill(inside, filmAngle: found.angle, angle: next.angle, ratio: ratio, photo: size).scaled(to: CGSize(width: 1 / size.width, height: 1 / size.height))
        return next
    }

    /// Cut to its film's edges already, and found again: to `found`, with the margin and the angle it has. One cropped
    /// by hand since stays.
    func refilmed(_ found: FilmEdges.Found) -> CropSettings {
        guard let film else { return self }
        let old = unfilmed.filmed(.init(rect: film.rect, angle: film.angle, size: found.size), margin: film.margin, turn: angle)
        let moved = [old.rect.minX - rect.minX, old.rect.minY - rect.minY, old.rect.maxX - rect.maxX, old.rect.maxY - rect.maxY]
        guard moved.allSatisfy({ abs($0) < 0.001 }) else { return self }
        return filmed(found, margin: film.margin, turn: angle == film.angle ? nil : angle)
    }

    /// As it was before Film Edges.
    var unfilmed: CropSettings {
        guard let before = film?.before else { return self }
        return CropSettings(rect: before.rect, aspect: before.aspect, custom: before.custom, angle: before.angle)
    }

    /// Turned to `angle` on a photograph of `size`, as the dial does it. A photograph that was only straightened, never
    /// cropped, starts again from its whole frame.
    @MainActor func straightened(to angle: Double, size: CGSize) -> CropSettings {
        var start = self
        if film == nil, self.angle != 0 {
            let whole = CropGeometry.inscribe(Self.full.scaled(to: size), angle: self.angle, photo: size), now = rect.scaled(to: size), slack = 0.004 * max(size.width, size.height)
            if [whole.minX - now.minX, whole.minY - now.minY, whole.maxX - now.maxX, whole.maxY - now.maxY].allSatisfy({ abs($0) < slack }) { start.rect = Self.full; start.angle = 0 }
        }
        let session = CropSession(start: EditState(params: .object([:]), crop: start), photo: size, rotation: 0)
        session.beginStraightening(); session.straighten(to: angle); session.endStraightening()
        return session.settings
    }

    /// Whether it's a crop made by hand that shows none of the borders `found` leaves out.
    func isInside(_ found: FilmEdges.Found) -> Bool {
        guard film == nil, rect != Self.full else { return false }
        let slack = 0.003 * max(found.size.width, found.size.height)
        return CropGeometry.fits(rect.scaled(to: found.size), angle: angle, on: found.rect.scaled(to: found.size).insetBy(dx: -slack, dy: -slack), filmAngle: found.angle, photo: found.size)
    }
}

extension CGRect {
    func scaled(to size: CGSize) -> CGRect { CGRect(x: minX * size.width, y: minY * size.height, width: width * size.width, height: height * size.height) }
}

/// The same crops, kept on the photograph as it lies on the film rather than on the whole scan. `film` is that frame, in
/// pixels of the scan turned by `filmAngle` about its centre.
extension CropGeometry {
    /// `film` seen with the scan turned by `angle`: upright still, about its own middle, and how far it leans there.
    private static func home(_ film: CGRect, filmAngle: Double, angle: Double, photo: CGSize) -> (rect: CGRect, lean: Double) {
        let lean = angle - filmAngle
        let middle = turn(CGPoint(x: film.midX, y: film.midY), by: lean, about: CGPoint(x: photo.width / 2, y: photo.height / 2))
        return (CGRect(x: middle.x - film.width / 2, y: middle.y - film.height / 2, width: film.width, height: film.height), lean)
    }

    static func fits(_ rect: CGRect, angle: Double, on film: CGRect, filmAngle: Double, photo: CGSize) -> Bool {
        let (home, lean) = home(film, filmAngle: filmAngle, angle: angle, photo: photo)
        return fits(rect.offsetBy(dx: -home.minX, dy: -home.minY), angle: lean, photo: home.size)
    }

    static func inscribe(_ rect: CGRect, angle: Double, on film: CGRect, filmAngle: Double, photo: CGSize) -> CGRect {
        let (home, lean) = home(film, filmAngle: filmAngle, angle: angle, photo: photo)
        return inscribe(rect.offsetBy(dx: -home.minX, dy: -home.minY), angle: lean, photo: home.size).offsetBy(dx: home.minX, dy: home.minY)
    }

    /// The whole frame, or the most of it `ratio` allows around `center`.
    static func fill(_ film: CGRect, filmAngle: Double, angle: Double, ratio: CGFloat? = nil, around center: CGPoint? = nil, photo: CGSize) -> CGRect {
        let home = home(film, filmAngle: filmAngle, angle: angle, photo: photo).rect
        let whole = ratio.map { fit(ratio: $0, around: center ?? CGPoint(x: home.midX, y: home.midY), in: home) } ?? home
        return inscribe(whole, angle: angle, on: film, filmAngle: filmAngle, photo: photo)
    }
}

extension EditorModel {
    /// Whether the open photograph has film's edges to find: a lab's scan, or one cut to them already.
    var showsFilmEdges: Bool { isScan || (cropSession?.film ?? crop.film) != nil }

    /// Film Edges on the open photograph while it's cropped; else on `items`: those that aren't cut to the film's edges
    /// are, and when all are, each gets back the crop it had. One undo step.
    func toggleFilmEdges(_ items: [URL]) {
        if let cropSession {
            guard let source, showsFilmEdges else { return NSSound.beep() }
            return cropSession.toggleFilm(source, engine: engine)
        }
        // Those the library hasn't read yet, from their sidecars.
        let items = items.filter { ($0 == sourceItem || library.knows($0)) && onlyScans([$0]) ? true : labEdits(for: $0).state.isScan || labEdits(for: $0).state.crop.film != nil }
        guard canChangeOthers, !items.isEmpty else { return NSSound.beep() }
        let off = items.allSatisfy { labEdits(for: $0).state.crop.film != nil }
        showWork("Finding the film’s edges", items.count)
        inTurn(items) { [weak self] in
            guard let self else { return }
            defer { self.backgroundWork = nil }
            if off { return await self.changeCrops(items, found: items.count) { _, crop in crop.unfilmed } }
            let found = await self.filmEdges(in: items)
            guard !Task.isCancelled else { return }
            let margin = FilmEdges.margin / 100
            await self.changeCrops(items, found: found.count) { item, crop in
                guard crop.film == nil, let frame = found[item.photoFile] else { return crop }
                return crop.filmed(frame, margin: margin)
            }
        }
    }

    /// Changes the crops of `items`, `found` of them for a change, as one undo step.
    private func changeCrops(_ items: [URL], found: Int, _ change: @escaping (URL, CropSettings) -> CropSettings) async {
        let action = "Film Edges"
        if items == sourceItem.map({ [$0] }) {
            // The open photograph alone: an edit like any other, in its own history.
            var next = state
            next.crop = change(items[0], state.crop)
            notByHand { apply(next, action: action) }
            zoom(fit: true)
        } else {
            let changes = await changeEditsInBatches(items, title: nil) { item, base in
                var next = base
                next.crop = change(item, base.crop)
                return next == base ? nil : next
            }
            registerSidecarUndo(changes, action: action)
        }
        libraryNote = found == 0 ? LibraryNote(text: "No film edges found", serial: (libraryNote?.serial ?? 0) + 1)
            : LibraryNote(text: action, detail: found < items.count ? "\(items.count - found) without" : nil, count: found, serial: (libraryNote?.serial ?? 0) + 1)
    }

    /// The film's edges in each of `items` that shows them, read by a helper of their own.
    private func filmEdges(in items: [URL]) async -> [URL: FilmEdges.Found] {
        guard let paths = labEnginePaths, let helper = try? EngineClient(paths: paths, quality: .userInitiated) else { return [:] }
        helper.label = "film"
        defer { Task.detached(priority: .utility) { helper.stop() } }
        let files = items.map(\.photoFile).reduce(into: [URL]()) { if !$0.contains($1) { $0.append($1) } }
        var found: [URL: FilmEdges.Found] = [:]
        for (index, file) in files.enumerated() {
            if Task.isCancelled { break }
            if files.count > 1 { backgroundWork = ("Finding the film’s edges", index, files.count) }
            if let frame = try? await FilmEdges.find(in: file, engine: helper) { found[file] = frame }
        }
        Task.detached(priority: .utility) { ScanReadings.shared.save() }
        return found
    }
}
