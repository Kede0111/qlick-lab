// Qlick Lab — GPL-3.0-only.
import AppKit
import SwiftUI

/// Where the previews built ahead are kept, and how much room they may take: on the start-up disk's caches unless
/// another folder (another disk) is chosen. Two kinds:
/// - each photograph's develop, 2560 pixels, about 1 MB: it shows the moment the photograph opens;
/// - its proxy, the RAW's data reduced to 2560 pixels (about 9 MB, a third of what half floats took): Develop edits
///   it at the size it's shown, so opening a photograph and its first edits never wait for the RAW to be read.
///   100 % and export read it.
/// Past the limit the least recently used go first; emptied, they're made again as photographs are opened.
enum PreviewStorage {
    static let folderKey = "qlick.previewsFolder", limitKey = "qlick.previewsLimitGB", proxiesKey = "qlick.proxies"
    /// When proxies are made: ahead for every photograph of a folder, when a photograph is opened, or never. A
    /// proxy is nine times a developed preview's size, which counts after a large import.
    enum ProxyMode: String, CaseIterable, Sendable {
        case all, opened, never
        var title: String {
            switch self {
            case .all: "Ahead, for every photograph"
            case .opened: "When a photograph is opened"
            case .never: "Never"
            }
        }
    }
    static var proxyMode: ProxyMode { UserDefaults.standard.string(forKey: proxiesKey).flatMap(ProxyMode.init) ?? .all }
    static var buildsProxiesAhead: Bool { proxyMode == .all }
    /// Never: the engine is given no folder for them, so it neither makes nor reads one.
    static var usesProxies: Bool { proxyMode != .never }
    static let limits = [2, 5, 10, 20, 50, 100]

    static var defaultDirectory: URL { AppDataLocations.cachesDirectory.appendingPathComponent("Renders", isDirectory: true) }
    /// The chosen folder, or nil for the default.
    static var chosenFolder: URL? { UserDefaults.standard.string(forKey: folderKey).map { URL(fileURLWithPath: $0, isDirectory: true) } }
    static var directory: URL { chosenFolder.map { $0.appendingPathComponent("Qlick Lab Previews", isDirectory: true) } ?? defaultDirectory }
    static var limitGB: Int { (UserDefaults.standard.object(forKey: limitKey) as? Int).flatMap { limits.contains($0) ? $0 : nil } ?? 10 }
    static var limitBytes: Int { limitGB * 1024 * 1024 * 1024 }
    /// The developed previews' share of the limit: a quarter, at least 2 GB, never more than half. One takes about
    /// 1.5 MB (`PreviewBuilder.typicalSize`): some 1,700 photographs at 10 GB.
    static var rendersLimit: Int { rendersLimit(of: limitBytes) }
    static func rendersLimit(of limit: Int) -> Int { max(limit / 4, min(2 << 30, limit / 2)) }
    /// The proxies are made up to the rest.
    static var proxiesLimit: Int { max(limitBytes - rendersLimit, 0) }
    /// Those already there only go for the room the previews really take, not for what they may take one day.
    static func proxiesKept(of limit: Int, renders: Int) -> Int { max(limit - min(renders, rendersLimit(of: limit)), 0) }

    static func store() -> EditedThumbnailStore { EditedThumbnailStore(directory: directory, limit: rendersLimit) }

    /// The grid's edited thumbnails: beside the previews when another folder is chosen, else in the caches.
    static var thumbnailsDirectory: URL {
        chosenFolder != nil ? directory.appendingPathComponent("Thumbnails", isDirectory: true)
                            : AppDataLocations.cachesDirectory.appendingPathComponent("Thumbnails", isDirectory: true)
    }

    /// The proxies' folder, inside the previews'.
    static var proxyDirectory: URL { directory.appendingPathComponent("Proxies", isDirectory: true) }

    /// As the helper's (`proxy.rs`): 2 is the compact proxy, 3 says its exposure as shot.
    private static let proxyExtension = "qnproxy2", proxyVersion = 4
    /// The proxies of before, three times the size: never read again, so they go.
    private static let formerProxyExtensions: Set<String> = ["qnproxy"]

    static func removeFormerProxies(in folder: URL = proxyDirectory) {
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        where formerProxyExtensions.contains(file.pathExtension) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// `photo`'s proxy file, named as the engine names it (`proxy_file` in the helper): its path, size, modification
    /// time in whole seconds and lens correction.
    static func proxyFile(for photo: URL, lensCorrection: Bool) -> URL? {
        proxyFile(for: photo, as: photo, lensCorrection: lensCorrection)
    }

    /// `proxyFile` for `photo` reached at another path, `place` (through a link): the name is the path's, the
    /// size and date the file's.
    static func proxyFile(for photo: URL, as place: URL, lensCorrection: Bool) -> URL? {
        guard let values = try? photo.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey]),
              let size = values.fileSize, let modified = values.contentModificationDate else { return nil }
        let name = "\(place.path)|\(size)|\(Int(modified.timeIntervalSince1970.rounded(.down)))|\(lensCorrection ? 1 : 0)|v\(proxyVersion)"
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in name.utf8 { hash ^= UInt64(byte); hash = hash &* 0x0000_0100_0000_01b3 }
        return proxyDirectory.appendingPathComponent(String(format: "%016llx", hash) + "." + proxyExtension)
    }

    private static func proxies(in folder: URL = proxyDirectory) -> [(url: URL, size: Int, used: Date)] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys, options: [.skipsHiddenFiles])) ?? []
        return files.compactMap { file in
            guard file.pathExtension == proxyExtension, let values = try? file.resourceValues(forKeys: Set(keys)) else { return nil }
            return (file, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }
    }

    static func proxiesSize() -> Int { proxies().reduce(0) { $0 + $1.size } }

    /// How many proxies the cache holds, and their bytes: what a proxy takes, on average, for the room left.
    static func proxiesStats() -> (count: Int, bytes: Int) {
        let entries = proxies()
        return (entries.count, entries.reduce(0) { $0 + $1.size })
    }

    /// The least recently used proxies go until they're under what the previews leave them (three quarters of it, so it
    /// isn't done at every one).
    static func pruneProxies() {
        let limit = proxiesKept(of: limitBytes, renders: store().size())
        var entries = proxies(), total = entries.reduce(0) { $0 + $1.size }
        guard total > limit else { return }
        entries.sort { $0.used < $1.used }
        for entry in entries where total > limit * 3 / 4 {
            try? FileManager.default.removeItem(at: entry.url)
            total -= entry.size
        }
    }

    static func removeProxies(in folder: URL = proxyDirectory) {
        for entry in proxies(in: folder) { try? FileManager.default.removeItem(at: entry.url) }
        removeFormerProxies(in: folder)
        // Halves the helper left behind.
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension.hasPrefix("part") {
            try? FileManager.default.removeItem(at: file)
        }
    }
}

extension EditorModel {
    func previewCacheSize() async -> Int {
        let archive = renderArchive
        return await Task.detached(priority: .utility) { archive.size() + PreviewStorage.proxiesSize() }.value
    }

    /// Removes every preview built ahead; they're built again as photographs are opened (or ahead, in the background).
    func emptyPreviewCache() async {
        lab.previewBuilder.cancel(); lab.proxyMaker.cancel()
        let archive = renderArchive
        await Task.detached(priority: .userInitiated) { archive.removeAll(); PreviewStorage.removeProxies() }.value
    }

    /// Keeps the previews in `folder` (nil: the start-up disk's caches). Those already built are removed from the
    /// old place, not moved: they're quick to build again, and a copy across disks would take long.
    func movePreviews(to folder: URL?) async {
        lab.previewBuilder.cancel(); lab.proxyMaker.cancel()
        let old = renderArchive, oldProxies = PreviewStorage.proxyDirectory, oldThumbnails = editedThumbnails
        if let folder { UserDefaults.standard.set(folder.path, forKey: PreviewStorage.folderKey) }
        else { UserDefaults.standard.removeObject(forKey: PreviewStorage.folderKey) }
        guard PreviewStorage.directory.labStandardized != old.directory.labStandardized else { return }
        renderArchive = PreviewStorage.store()
        // The grid's thumbnails go along: made again as the grid shows them.
        if PreviewStorage.thumbnailsDirectory.labStandardized != oldThumbnails.directory.labStandardized {
            editedThumbnails = EditedThumbnailStore(directory: PreviewStorage.thumbnailsDirectory)
        }
        let newThumbnails = editedThumbnails
        await Task.detached(priority: .utility) {
            if oldThumbnails !== newThumbnails {
                oldThumbnails.removeAll()
                if (try? FileManager.default.contentsOfDirectory(atPath: oldThumbnails.directory.path))?.isEmpty == true {
                    try? FileManager.default.removeItem(at: oldThumbnails.directory)
                }
            }
            old.removeAll()
            PreviewStorage.removeProxies(in: oldProxies)
            try? FileManager.default.removeItem(at: oldProxies)
            // The folder the lab made, if it's empty now.
            if (try? FileManager.default.contentsOfDirectory(atPath: old.directory.path))?.isEmpty == true {
                try? FileManager.default.removeItem(at: old.directory)
            }
        }.value
        lab.previewBuilder.folderChanged()
    }

    /// Removes every proxy: none are made any more.
    func removeProxies() async {
        lab.previewBuilder.cancel(); lab.proxyMaker.cancel()
        await Task.detached(priority: .userInitiated) { PreviewStorage.removeProxies() }.value
    }

    func setPreviewLimit(_ gigabytes: Int) {
        UserDefaults.standard.set(gigabytes, forKey: PreviewStorage.limitKey)
        renderArchive = PreviewStorage.store()
        let archive = renderArchive
        Task.detached(priority: .utility) { archive.prune(); PreviewStorage.pruneProxies() }
        // The proxies' room changed: those left out for want of it may fit now.
        lab.proxyMaker.roomChanged()
    }
}

/// Settings › Upkeep › Previews: where they are, the room they take, and emptying them.
struct PreviewStorageSection: View {
    let model: EditorModel
    @State private var bytes: Int?
    @State private var busy = false
    @State private var limit = PreviewStorage.limitGB
    @State private var folder = PreviewStorage.directory
    @State private var proxies = PreviewStorage.proxyMode

    var body: some View {
        InkSection(title: "Previews") {
            ButtonRow {
                FigureText(figure: bytes.map { LabNumbers.size($0) } ?? "…",
                           trail: "of \(limit) GB")
            } button: {
                Button("Empty Preview Cache") {
                    Task { busy = true; await model.emptyPreviewCache(); await refresh(); busy = false }
                }
                .buttonStyle(OutlinedButtonStyle())
                .inkDisabled(busy || bytes == 0)
            }
            ChoiceRow(title: "Keep at most", items: PreviewStorage.limits.map { .option("\($0) GB", tag: String($0)) },
                      selection: String(limit), help: "The oldest go first when it’s full.") { tag in
                guard let value = Int(tag) else { return }
                limit = value; model.setPreviewLimit(value)
                Task { try? await Task.sleep(for: .seconds(1)); await refresh() }
            }
            ChoiceRow(title: "Make proxies", items: PreviewStorage.ProxyMode.allCases.map { .option($0.title, tag: $0.rawValue) },
                      selection: proxies.rawValue, help: proxyHint) { tag in
                guard let mode = PreviewStorage.ProxyMode(rawValue: tag) else { return }
                proxies = mode
                UserDefaults.standard.set(tag, forKey: PreviewStorage.proxiesKey)
                // The helpers read it when they start: those running start again with it.
                EngineClient.settingsChanged()
                switch mode {
                case .all: model.lab.previewBuilder.folderChanged()
                // Never: those already made would never be read again, so they go.
                case .never: Task { busy = true; await model.removeProxies(); await refresh(); busy = false }
                case .opened: model.lab.proxyMaker.cancel()
                }
            }
            ButtonRow {
                Text(folder.path)
                    .font(.system(size: 11)).foregroundStyle(Theme.dim)
                    .lineLimit(2).truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(folder.path)
            } button: {
                HStack(spacing: 6) {
                    Button("Show") {
                        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        NSWorkspace.shared.activateFileViewerSelecting([folder])
                    }
                    .buttonStyle(OutlinedButtonStyle())
                    .help("Show the previews' folder in the Finder")
                    Button("Change…") { choose() }.buttonStyle(OutlinedButtonStyle()).inkDisabled(busy)
                }
            }
            if PreviewStorage.chosenFolder != nil {
                ButtonRow { EmptyView() } button: {
                    Button("Use the Start-up Disk") {
                        Task { busy = true; await model.movePreviews(to: nil); folder = PreviewStorage.directory; await refresh(); busy = false }
                    }
                    .buttonStyle(OutlinedButtonStyle()).inkDisabled(busy)
                }
            }
        }
        .task { await refresh() }
    }

    private func refresh() async { bytes = await model.previewCacheSize() }

    private var proxyHint: String {
        proxies == .never ? "Photographs open from their RAW: slower." : "Light copies of RAW files, for faster editing."
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.title = "Where to Keep the Previews"
        panel.message = "Qlick Lab keeps its previews in a folder “Qlick Lab Previews” inside the folder you choose."
        panel.prompt = "Choose"
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        LabPanel.begin(panel) { response in
            guard response == .OK, let url = panel.url else { return }
            Task { busy = true; await model.movePreviews(to: url); folder = PreviewStorage.directory; await refresh(); busy = false }
        }
    }
}
