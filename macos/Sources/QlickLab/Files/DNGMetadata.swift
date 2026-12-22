import Darwin
import Foundation

// A DNG keeps its own rating, mark and edits in its XMP, as other
// photo apps keep theirs, so it needs no `.qlick` file beside it. The XMP holds
// the standard fields other apps read (`xmp:Rating`, `xmpDM:pick`), a few
// readable ones of the lab's (film, paper, white balance, exposure) and the
// whole sidecar, as JSON, in `qlick:Sidecar`: what `SidecarStore` reads back.
// The format is in docs/sidecar-format.md.

/// Where ratings, marks and edits of DNG photographs are saved. Other
/// photographs always have a `.qlick` file; reading looks in both places.
enum SidecarStorage: String, CaseIterable, Sendable {
    case insideDNG = "dng", qlickFiles = "qlick"

    static let defaultsKey = "sidecarStorage"
    static var current: SidecarStorage {
        UserDefaults.standard.string(forKey: defaultsKey).flatMap(SidecarStorage.init(rawValue:)) ?? .insideDNG
    }

    var title: String {
        switch self {
        case .insideDNG: "Inside DNG files"
        case .qlickFiles: ".qsidecar files"
        }
    }
}

enum DNGMetadata {
    static let namespace = "http://ns.jackfrom.be/qlicklab/1.0/"
    static let prefix = "qlick"
    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"
    static let xmpNS = "http://ns.adobe.com/xap/1.0/"
    static let dynamicMediaNS = "http://ns.adobe.com/xmp/1.0/DynamicMedia/"
    static let dublinCore = "http://purl.org/dc/elements/1.1/"
    static let xmlNS = "http://www.w3.org/XML/1998/namespace"

    /// The words of `raw`'s first variant, for the standard fields (`xmp:Label`, `dc:subject`, `dc:title`,
    /// `dc:description`); nil when it has none of them.
    static func words(of raw: JSONValue?) -> PhotoWords? {
        guard let fields = raw?["variants"].array.first?.object,
              fields.keys.contains(where: { ["label", "keywords", "title", "caption"].contains($0) }) else { return nil }
        return PhotoWords(fields: fields)
    }
    /// A variant made up for a DNG rated or marked by another app.
    static let derivedVariant = "dng00000"
    /// Room left in a packet the lab writes, so later changes fit in place.
    static let padding = 16 * 1024

    struct Unsupported: Error, LocalizedError {
        let reason: String
        var errorDescription: String? { reason }
    }

    static func isDNG(_ url: URL) -> Bool { url.pathExtension.lowercased() == "dng" }

    // MARK: TIFF

    /// What a write needs of a DNG's structure: its first directory and where its XMP is.
    struct Layout: Equatable {
        struct Entry: Equatable {
            var tag: UInt16
            var type: UInt16
            var count: UInt32
            var value: UInt32
            /// The entry's 12 bytes, as in the file.
            var raw: [UInt8]
            /// Where they are.
            var at: Int
        }
        var little: Bool
        var size: Int
        var ifd0: Int
        var entries: [Entry]
        var next: [UInt8]

        var isDNG: Bool { entries.contains { $0.tag == 0xC612 } }
        /// The XMP entry, when its packet is stored apart from it.
        var xmp: Entry? { entries.first { $0.tag == 700 && ($0.type == 1 || $0.type == 7) && $0.count > 4 } }

        func u16(_ bytes: ArraySlice<UInt8>) -> UInt16 {
            let a = UInt16(bytes[bytes.startIndex]), b = UInt16(bytes[bytes.startIndex + 1])
            return little ? a | b << 8 : a << 8 | b
        }
        func u32(_ bytes: ArraySlice<UInt8>) -> UInt32 {
            let s = bytes.startIndex
            let v = (0..<4).map { UInt32(bytes[s + $0]) }
            return little ? v[0] | v[1] << 8 | v[2] << 16 | v[3] << 24 : v[0] << 24 | v[1] << 16 | v[2] << 8 | v[3]
        }
        func bytes16(_ v: UInt16) -> [UInt8] { little ? [UInt8(v & 0xff), UInt8(v >> 8)] : [UInt8(v >> 8), UInt8(v & 0xff)] }
        func bytes32(_ v: UInt32) -> [UInt8] {
            let b = [UInt8(v & 0xff), UInt8(v >> 8 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 24)]
            return little ? b : b.reversed()
        }
    }

    /// How much of a DNG's start one read takes: its header and first directory (a few hundred bytes), and the XMP
    /// packet when it lies that near. Kept small: many cameras put the packet near the end, and on a share every byte
    /// read for nothing is sent over the network, for each photograph of a folder.
    static let headLength = 8 * 1024

    /// The file's first `headLength` bytes (fewer when it's shorter), in one read.
    static func head(_ fd: Int32) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: headLength)
        let read = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, headLength, 0) }
        guard read >= 0 else { throw EngineError(message: String(cString: strerror(errno))) }
        return Array(buffer.prefix(read))
    }

    /// `count` bytes at `offset`, from `head` when they lie in it.
    static func read(_ fd: Int32, at offset: Int, count: Int, head: [UInt8]?) throws -> [UInt8] {
        if let head, offset >= 0, offset + count <= head.count { return Array(head[offset..<offset + count]) }
        return try read(fd, at: offset, count: count)
    }

    static func read(_ fd: Int32, at offset: Int, count: Int) throws -> [UInt8] {
        var buffer = [UInt8](repeating: 0, count: count)
        let read = buffer.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(offset)) }
        guard read == count else { throw Unsupported(reason: "it ends too soon") }
        return buffer
    }

    static func write(_ fd: Int32, _ bytes: [UInt8], at offset: Int) throws {
        let written = bytes.withUnsafeBytes { pwrite(fd, $0.baseAddress, bytes.count, off_t(offset)) }
        guard written == bytes.count else { throw EngineError(message: String(cString: strerror(errno))) }
    }

    static func layout(_ fd: Int32, head: [UInt8]? = nil) throws -> Layout {
        var info = stat()
        guard fstat(fd, &info) == 0 else { throw EngineError(message: String(cString: strerror(errno))) }
        let size = Int(info.st_size)
        guard size >= 16 else { throw Unsupported(reason: "it isn’t a DNG") }
        let header = try read(fd, at: 0, count: 8, head: head)
        let little: Bool
        switch (header[0], header[1], header[2], header[3]) {
        case (0x49, 0x49, 0x2A, 0x00): little = true
        case (0x4D, 0x4D, 0x00, 0x2A): little = false
        default: throw Unsupported(reason: "it isn’t a DNG")
        }
        var layout = Layout(little: little, size: size, ifd0: 0, entries: [], next: [])
        layout.ifd0 = Int(layout.u32(header[4..<8]))
        guard layout.ifd0 >= 8, layout.ifd0 + 2 <= size else { throw Unsupported(reason: "its first directory is out of place") }
        let count = Int(layout.u16(try read(fd, at: layout.ifd0, count: 2, head: head)[...]))
        guard count > 0, count < 1000, layout.ifd0 + 2 + count * 12 + 4 <= size else { throw Unsupported(reason: "its first directory is damaged") }
        let table = try read(fd, at: layout.ifd0 + 2, count: count * 12 + 4, head: head)
        for index in 0..<count {
            let raw = Array(table[index * 12..<index * 12 + 12])
            layout.entries.append(Layout.Entry(tag: layout.u16(raw[0..<2]), type: layout.u16(raw[2..<4]), count: layout.u32(raw[4..<8]),
                                               value: layout.u32(raw[8..<12]), raw: raw, at: layout.ifd0 + 2 + index * 12))
        }
        layout.next = Array(table[count * 12..<count * 12 + 4])
        if let xmp = layout.xmp, Int(xmp.value) + Int(xmp.count) > size || Int(xmp.value) < 8 {
            throw Unsupported(reason: "its XMP is out of place")
        }
        return layout
    }

    /// The DNG's XMP packet; nil when it has none.
    static func packet(_ fd: Int32, _ layout: Layout, head: [UInt8]? = nil) throws -> Data? {
        guard let xmp = layout.xmp else { return nil }
        guard xmp.count <= 16 * 1024 * 1024 else { throw Unsupported(reason: "its XMP is too large") }
        return Data(try read(fd, at: Int(xmp.value), count: Int(xmp.count), head: head))
    }

    // MARK: XMP

    /// What the lab manages in a packet: the stored sidecar and the standard
    /// rating and mark (nil when absent).
    struct Managed: Equatable {
        var sidecar: JSONValue?
        var rating: Int?
        var pick: Int?
        /// The sidecar couldn't be read.
        var damaged = false
    }

    /// The XML inside the packet's `<?xpacket?>` wrapper, and the wrapper's head.
    private static func unwrap(_ packet: Data) -> (head: String?, xml: String) {
        var text = String(decoding: packet, as: UTF8.self)
        while text.hasSuffix("\0") { text.removeLast() }
        var head: String?
        if text.hasPrefix("<?xpacket begin"), let end = text.range(of: "?>") {
            head = String(text[..<end.upperBound])
            text = String(text[end.upperBound...])
        }
        if let trailer = text.range(of: "<?xpacket end", options: .backwards) { text = String(text[..<trailer.lowerBound]) }
        return (head, text)
    }

    private static func document(_ xml: String) throws -> XMLDocument {
        try XMLDocument(xmlString: xml, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
    }

    private static func rdfRoot(_ document: XMLDocument) -> XMLElement? {
        guard let root = document.rootElement() else { return nil }
        if root.localName == "RDF", root.uri == rdf { return root }
        return root.elements(forLocalName: "RDF", uri: rdf).first
    }

    /// A property's value in any description, as an attribute or a simple element.
    private static func value(_ name: String, _ uri: String, in descriptions: [XMLElement]) -> String? {
        for description in descriptions {
            if let attribute = description.attribute(forLocalName: name, uri: uri) { return attribute.stringValue }
            if let element = description.elements(forLocalName: name, uri: uri).first { return element.stringValue }
        }
        return nil
    }

    static func managed(in packet: Data) -> Managed {
        // Most packets hold nothing of the lab's: skip parsing them.
        let markers = [namespace, "Rating", "pick"].map { Data($0.utf8) }
        guard markers.contains(where: { packet.range(of: $0) != nil }) else { return Managed() }
        guard let document = try? document(unwrap(packet).xml), let rdfRoot = rdfRoot(document) else { return Managed() }
        let descriptions = rdfRoot.elements(forLocalName: "Description", uri: rdf)
        var managed = Managed()
        managed.rating = value("Rating", xmpNS, in: descriptions).flatMap { Double($0.trimmingCharacters(in: .whitespaces)) }.map { Int($0.rounded()) }
        managed.pick = value("pick", dynamicMediaNS, in: descriptions).flatMap { Int($0.trimmingCharacters(in: .whitespaces)) }
        if let json = value("Sidecar", namespace, in: descriptions) {
            if let raw = try? JSONDecoder().decode(JSONValue.self, from: Data(json.utf8)) { managed.sidecar = raw } else { managed.damaged = true }
        }
        return managed
    }

    /// The standard rating and mark that stand for `raw`'s first variant.
    static func standard(for raw: JSONValue?) -> (rating: Int, pick: Int) {
        guard let first = raw?["variants"].array.first else { return (0, 0) }
        let rating = min(max(first["rating"].integer ?? 0, 0), 5)
        switch first["flag"] {
        case .string("reject"): return (-1, -1)
        case .string("pick"): return (rating, 1)
        default: return (rating, 0)
        }
    }

    /// The sidecar a packet stands for: the stored one, with the rating and
    /// mark another app set since laid over its first variant; or one made
    /// up from them when the lab never wrote the file.
    static func sidecar(from managed: Managed) throws -> JSONValue? {
        if managed.damaged { throw PhotoSidecar.Problem.unreadable("its XMP isn’t Qlick Lab’s") }
        let expected = standard(for: managed.sidecar)
        let rating = managed.rating ?? 0, pick = managed.pick ?? 0
        guard managed.sidecar == nil || (rating, pick) != expected else { return managed.sidecar }
        guard managed.sidecar != nil || rating != 0 || pick != 0 else { return nil }
        var top = managed.sidecar?.object ?? ["qlick": .number(Double(PhotoSidecar.schema)), "defaultsVersion": .number(Double(SidecarDefaults.latest))]
        var variants = top["variants"]?.array ?? []
        if variants.isEmpty { variants = [.object(["id": .string(derivedVariant)])] }
        var first = variants[0].object ?? [:]
        let flag: PhotoSidecar.Flag? = rating == -1 || pick == -1 ? .reject : pick == 1 ? .pick : nil
        let stars = (0...5).contains(rating) ? rating : rating == -1 ? first["rating"]?.integer ?? 0 : 0
        first["rating"] = stars > 0 ? .number(Double(stars)) : nil
        first["flag"] = flag.map { .string($0.rawValue) }
        variants[0] = .object(first)
        top["variants"] = .array(variants)
        return .object(top)
    }

    /// The packet with the lab's fields set for `raw` (removed for nil), every
    /// other property kept. The rating and mark are rewritten only when they
    /// change, so a photograph the lab never rated keeps another app's.
    static func updated(_ packet: Data?, raw: JSONValue?, now: Date = Date()) throws -> Data {
        let (head, xml) = packet.map(unwrap) ?? (nil, "")
        let document: XMLDocument
        if xml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            document = try self.document("<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"\(rdf)\"></rdf:RDF></x:xmpmeta>")
        } else {
            document = try self.document(xml)
        }
        guard let rdfRoot = rdfRoot(document) else { throw Unsupported(reason: "its XMP has no RDF") }
        let descriptions = rdfRoot.elements(forLocalName: "Description", uri: rdf)
        let about = descriptions.first?.attribute(forLocalName: "about", uri: rdf)?.stringValue ?? ""

        var managed: [(String, String)] = [("Rating", xmpNS), ("pick", dynamicMediaNS), ("MetadataDate", xmpNS)]
        // The label, keywords, title and caption are the lab's to write once it has written them (or has
        // them now); before that, another app's stay as they are.
        let wroteWords = packet.map { Self.words(of: Self.managed(in: $0).sidecar) != nil } ?? false
        let words = Self.words(of: raw)
        if words != nil || wroteWords {
            managed += [("Label", xmpNS), ("subject", dublinCore), ("title", dublinCore), ("description", dublinCore)]
        }
        for description in descriptions {
            // The lab's own description goes whole; it's written again below.
            let ours = description.namespaces?.contains { $0.stringValue == namespace } == true
                || (description.children ?? []).contains { ($0 as? XMLElement)?.uri == namespace }
            if ours { description.detach(); continue }
            for (name, uri) in managed {
                if let attribute = description.attribute(forLocalName: name, uri: uri), let qualified = attribute.name {
                    description.removeAttribute(forName: qualified)
                }
                for element in description.elements(forLocalName: name, uri: uri) { element.detach() }
            }
        }
        managed.removeAll()

        let description = XMLElement(name: "rdf:Description", uri: rdf)
        description.addAttribute(XMLNode.attribute(withName: "rdf:about", uri: rdf, stringValue: about) as! XMLNode)
        for (name, uri) in [("xmp", xmpNS), ("xmpDM", dynamicMediaNS), ("dc", dublinCore), (prefix, namespace)] {
            description.addNamespace(XMLNode.namespace(withName: name, stringValue: uri) as! XMLNode)
        }
        func add(_ name: String, _ uri: String, _ prefix: String, _ value: String) {
            let element = XMLElement(name: "\(prefix):\(name)", uri: uri)
            element.stringValue = value
            description.addChild(element)
        }
        let standard = standard(for: raw)
        add("Rating", xmpNS, "xmp", String(standard.rating))
        add("pick", dynamicMediaNS, "xmpDM", String(standard.pick))
        add("MetadataDate", xmpNS, "xmp", ISO8601DateFormatter.string(from: now, timeZone: .current,
                                                                       formatOptions: [.withInternetDateTime]))
        if let words {
            if let label = words.label { add("Label", xmpNS, "xmp", label.standardName) }
            func list(_ name: String, _ kind: String, _ values: [String], language: Bool) {
                guard !values.isEmpty else { return }
                let element = XMLElement(name: "dc:\(name)", uri: dublinCore)
                let container = XMLElement(name: "rdf:\(kind)", uri: rdf)
                for value in values {
                    let item = XMLElement(name: "rdf:li", uri: rdf)
                    if language { item.addAttribute(XMLNode.attribute(withName: "xml:lang", uri: xmlNS, stringValue: "x-default") as! XMLNode) }
                    item.stringValue = value
                    container.addChild(item)
                }
                element.addChild(container)
                description.addChild(element)
            }
            list("subject", "Bag", words.keywords, language: false)
            list("title", "Alt", words.title.isEmpty ? [] : [words.title], language: true)
            list("description", "Alt", words.caption.isEmpty ? [] : [words.caption], language: true)
        }
        if let raw {
            let edits = raw["variants"].array.first?["edits"]
            if case .string(let film)? = edits?["film"] { add("Film", namespace, prefix, film) }
            if case .string(let paper)? = edits?["paper"] { add("Paper", namespace, prefix, paper) }
            let balance = edits?["params.io.raw_white_balance"]
            if case .string(let mode)? = balance?["mode"] { add("WhiteBalance", namespace, prefix, mode) }
            if case .number(let kelvin)? = balance?["temperature"] { add("Temperature", namespace, prefix, number(kelvin)) }
            if case .number(let tint)? = balance?["tint"] { add("Tint", namespace, prefix, number(tint)) }
            if case .number(let ev)? = edits?["params.prep.exposure_ev"] { add("Exposure", namespace, prefix, number(ev)) }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            add("Sidecar", namespace, prefix, String(decoding: try encoder.encode(raw), as: UTF8.self))
        }
        rdfRoot.addChild(description)

        let body = (document.rootElement()?.xmlString(options: [.nodePreserveAll]) ?? "")
        let opening = head ?? "<?xpacket begin=\"\u{FEFF}\" id=\"W5M0MpCehiHzreSzNTczkc9d\"?>"
        return Data((opening + "\n" + body + "\n").utf8)
    }

    private static func number(_ value: Double) -> String {
        value.rounded() == value && abs(value) < 1e15 ? String(Int(value)) : String(value)
    }

    /// `body` padded with whitespace and closed to exactly `length` bytes; nil when it doesn't fit.
    static func padded(_ body: Data, to length: Int) -> Data? {
        let trailer = Data("<?xpacket end=\"w\"?>".utf8)
        let room = length - body.count - trailer.count
        guard room >= 0 else { return nil }
        var data = body
        var left = room
        while left > 0 {
            let line = min(left, 100)
            data.append(contentsOf: [UInt8](repeating: 0x20, count: line - 1) + [line == 1 ? 0x20 : 0x0A])
            left -= line
        }
        data.append(trailer)
        return data
    }

    // MARK: Reading

    private final class Cache: @unchecked Sendable {
        let lock = NSLock()
        var entries: [String: (signature: [Int], value: Result<JSONValue?, PhotoSidecar.Problem>)] = [:]
    }
    private static let cache = Cache()

    /// What tells a file's state apart. A share's file numbers fill all 64 bits (the high one set), past `Int`:
    /// each field is taken bit for bit, never converted with a check that would stop the app.
    static func signature(_ info: stat) -> [Int] {
        [Int(truncatingIfNeeded: info.st_dev), Int(truncatingIfNeeded: info.st_ino), Int(truncatingIfNeeded: info.st_size),
         Int(truncatingIfNeeded: info.st_mtimespec.tv_sec), Int(truncatingIfNeeded: info.st_mtimespec.tv_nsec),
         Int(truncatingIfNeeded: info.st_ctimespec.tv_sec), Int(truncatingIfNeeded: info.st_ctimespec.tv_nsec)]
    }

    /// The sidecar a DNG holds, as `SidecarStore` reads a `.qlick` file; nil
    /// when it holds nothing of the lab's or isn't a DNG the lab can read.
    static func sidecar(of photo: URL) throws -> JSONValue? {
        // A write cut short is put back before the file is read.
        if DNGJournal.anyPending {
            let file = photo.resolvingSymlinksInPath().path
            if DNGJournal.pending(file), !DNGJournal.recover(file) { return nil }
        }
        // Known already: one look at the file, no opening it (each is a trip over the network on a share).
        var info = stat()
        guard stat(photo.path, &info) == 0 else { return nil }
        let key = photo.labStandardized.path
        cache.lock.lock()
        if let cached = cache.entries[key], cached.signature == signature(info) { cache.lock.unlock(); return try cached.value.get() }
        cache.lock.unlock()
        let fd = open(photo.path, O_RDONLY)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard fstat(fd, &info) == 0 else { return nil }
        let signature = signature(info)
        let value: Result<JSONValue?, PhotoSidecar.Problem>
        do {
            let head = try head(fd)
            let layout = try layout(fd, head: head)
            let managed = try packet(fd, layout, head: head).map(managed(in:)) ?? Managed()
            value = .success(try sidecar(from: managed))
        } catch let problem as PhotoSidecar.Problem {
            value = .failure(problem)
        } catch {
            value = .success(nil)
        }
        cache.lock.lock()
        if cache.entries.count > 4000 { cache.entries.removeAll() }
        cache.entries[key] = (signature, value)
        cache.lock.unlock()
        return try value.get()
    }


    // MARK: Writing

    /// The hidden copy a write goes through, which folder scans and the watcher skip.
    static func temporaryURL(for photo: URL) -> URL {
        photo.deletingLastPathComponent().appendingPathComponent(".\(photo.lastPathComponent).qlick-tmp")
    }

    /// Whether a write into `file` goes in the file itself rather than through a copy: on a share on the network,
    /// where a copy is the whole photograph sent over the wire, and on a disk that can't clone a file (exFAT, HFS),
    /// where it is the whole photograph written again.
    static func writesInPlace(_ file: URL) -> Bool {
        #if DEBUG
        if let forced = forceInPlace { return forced }
        #endif
        var info = Darwin.statfs()
        if statfs(file.path, &info) == 0, info.f_flags & UInt32(MNT_LOCAL) == 0 { return true }
        return (try? file.resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning != true
    }

    #if DEBUG
    /// For the tests: every write in place (true) or through a copy (false), whatever the disk.
    nonisolated(unsafe) static var forceInPlace: Bool?
    /// For the tests: a write in place stops after this many pieces are written, as a share that drops; `restores`
    /// says whether the old bytes can be put back at once (false: the disk is gone, the journal stays).
    nonisolated(unsafe) static var failAfter: (pieces: Int, restores: Bool)?
    /// For the tests: called once a write in place is read back right, before its journal entry goes.
    nonisolated(unsafe) static var beforeJournalRemoved: (() -> Void)?
    #endif

    /// What a write changes: the bytes written and where, the ranges of the original file they change (what
    /// lies past its end isn't the original's), and the file's size after.
    struct Plan: Equatable {
        struct Piece: Equatable { var at: Int; var bytes: [UInt8] }
        var pieces: [Piece] = []
        var changed: [Range<Int>] = []
        var size: Int
    }

    /// The packet rewritten in its own place when it fits, so the file keeps its size; otherwise at the end of the
    /// file, with only its directory entry changed (or a new first directory, when the file had no XMP).
    static func plan(_ layout: Layout, body: Data) throws -> Plan {
        var plan = Plan(size: layout.size)
        func put(_ bytes: [UInt8], at offset: Int) {
            plan.pieces.append(Plan.Piece(at: offset, bytes: bytes))
            plan.size = max(plan.size, offset + bytes.count)
        }
        if let xmp = layout.xmp, let fitted = padded(body, to: Int(xmp.count)) {
            put(Array(fitted), at: Int(xmp.value))
            plan.changed.append(Int(xmp.value)..<Int(xmp.value) + Int(xmp.count))
            return plan
        }
        // At the end of the file, word aligned, with room to grow in place.
        var end = layout.size
        if end % 2 == 1 { put([0], at: end); end += 1 }
        guard let fitted = padded(body, to: body.count + 32 + padding), end + fitted.count < Int(UInt32.max) else {
            throw Unsupported(reason: "it is too large")
        }
        put(Array(fitted), at: end)
        var after = end + fitted.count
        if let xmp = layout.xmp {
            put(layout.bytes32(UInt32(fitted.count)) + layout.bytes32(UInt32(end)), at: xmp.at + 4)
            plan.changed.append(xmp.at + 4..<xmp.at + 12)
        } else {
            // A new first directory with the XMP entry, written after the packet.
            if after % 2 == 1 { put([0], at: after); after += 1 }
            let entry = layout.bytes16(700) + layout.bytes16(7) + layout.bytes32(UInt32(fitted.count)) + layout.bytes32(UInt32(end))
            var raws = layout.entries.map(\.raw)
            let index = layout.entries.firstIndex { $0.tag > 700 } ?? raws.count
            raws.insert(entry, at: index)
            put(layout.bytes16(UInt16(raws.count)) + raws.flatMap { $0 } + layout.next, at: after)
            put(layout.bytes32(UInt32(after)), at: 4)
            plan.changed.append(4..<8)
        }
        return plan
    }

    static func sync(_ fd: Int32) throws {
        guard fcntl(fd, F_FULLFSYNC) == 0 || fsync(fd) == 0 else { throw EngineError(message: String(cString: strerror(errno))) }
    }

    /// The modification date a write leaves: now, in whole seconds, which every disk keeps as they are (exFAT and a
    /// share round finer ones), and always later than `before`, so a backup that compares sizes and dates sees the
    /// photograph's edits changed.
    static func written(after before: timespec, now: Date) -> timespec {
        timespec(tv_sec: max(Int(now.timeIntervalSince1970.rounded(.down)), before.tv_sec + 1), tv_nsec: 0)
    }

    /// Sets the open file's creation and modification dates.
    static func setDates(_ fd: Int32, created: timespec, modified: timespec) throws {
        var times = [created, modified]
        try times.withUnsafeMutableBytes { buffer in
            var list = attrlist(bitmapcount: u_short(ATTR_BIT_MAP_COUNT), reserved: 0,
                                commonattr: attrgroup_t(ATTR_CMN_CRTIME | ATTR_CMN_MODTIME), volattr: 0, dirattr: 0, fileattr: 0, forkattr: 0)
            guard fsetattrlist(fd, &list, buffer.baseAddress, buffer.count, 0) == 0 else {
                throw EngineError(message: String(cString: strerror(errno)))
            }
        }
    }

    /// Writes `raw` into the DNG's XMP (removes the lab's fields for nil).
    /// Returns false when the file already says so and is left untouched.
    ///
    /// On a disk that clones files (APFS), the change is made on a copy (a clone, sharing the image's blocks), which
    /// is checked byte for byte against the original outside the XMP before it replaces it with a rename. Elsewhere
    /// it is made in the file itself, its old bytes kept on the Mac first (`DNGJournal`) and put back if anything
    /// goes wrong; only what changed is read back. Either way the file keeps its creation date, and its modification
    /// date moves to now (`written`).
    @discardableResult static func write(_ raw: JSONValue?, to photo: URL, now: Date = Date()) throws -> Bool {
        // Another app changing the file meanwhile gets one more try.
        do { return try attempt(raw, photo, now) } catch is Changed { return try attempt(raw, photo, now) }
    }

    private struct Changed: Error, LocalizedError {
        var errorDescription: String? { "It changed while it was being written." }
    }

    private static func attempt(_ raw: JSONValue?, _ photo: URL, _ now: Date) throws -> Bool {
        guard isDNG(photo) else { throw Unsupported(reason: "it isn’t a DNG") }
        let file = photo.resolvingSymlinksInPath()
        // A write cut short before is put back first; while it can't be, the file isn't touched.
        guard DNGJournal.recover(file.path) else { throw EngineError(message: "\(photo.lastPathComponent) can’t be reached to finish an earlier write.") }
        var before = stat()
        guard lstat(file.path, &before) == 0 else { throw EngineError(message: String(cString: strerror(errno))) }
        guard before.st_mode & S_IFMT == S_IFREG else { throw Unsupported(reason: "it isn’t a regular file") }
        guard before.st_nlink == 1 else { throw Unsupported(reason: "it has other hard links") }
        guard access(file.path, W_OK) == 0, before.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) == 0 else {
            throw Unsupported(reason: "it is locked or read-only")
        }

        // What the file holds now, and what it should.
        let source = open(file.path, O_RDONLY)
        guard source >= 0 else { throw EngineError(message: String(cString: strerror(errno))) }
        let layout: Layout, old: Data?
        do {
            defer { close(source) }
            let head = try self.head(source)
            layout = try self.layout(source, head: head)
            guard layout.isDNG else { throw Unsupported(reason: "it isn’t a DNG") }
            old = try packet(source, layout, head: head)
        }
        let current = old.map(managed(in:)) ?? Managed()
        if current.damaged { throw EngineError(message: "\(photo.lastPathComponent) holds edits this version can’t read; they are left as they are.") }
        let wanted = standard(for: raw)
        if current.sidecar == raw, (current.rating ?? 0, current.pick ?? 0) == wanted { return false }
        let plan = try self.plan(layout, body: try updated(old, raw: raw, now: now))
        let expected = Managed(sidecar: raw, rating: wanted.rating, pick: wanted.pick)
        let modified = written(after: before.st_mtimespec, now: now)
        // Another date, and a longer file when the packet goes at its end, but the same pixels: what's kept of it stays
        // named as it was. The date as Foundation reads it, which is how it names what's kept.
        let was = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
            ?? Date(timeIntervalSince1970: TimeInterval(before.st_mtimespec.tv_sec) + TimeInterval(before.st_mtimespec.tv_nsec) / 1e9)
        let new = WrittenSizes.State(size: plan.size, modified: Date(timeIntervalSince1970: TimeInterval(modified.tv_sec)))
        WrittenSizes.shared.note(path: photo.labStandardized.path, from: .init(size: Int(before.st_size), modified: was), to: new)
        if writesInPlace(file) {
            try inPlace(file, photo: photo, before: before, modified: modified, layout: layout, plan: plan, expected: expected)
        } else {
            try throughCopy(file, photo: photo, before: before, modified: modified, layout: layout, plan: plan, expected: expected)
        }
        // A disk that keeps dates more coarsely (FAT: two seconds) says what it made of it.
        if let kept = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date {
            WrittenSizes.shared.note(path: photo.labStandardized.path, from: new, to: .init(size: plan.size, modified: kept))
        }
        return true
    }

    private static func throughCopy(_ file: URL, photo: URL, before: stat, modified: timespec, layout: Layout, plan: Plan, expected: Managed) throws {
        let temporary = temporaryURL(for: file)
        unlink(temporary.path)
        guard copyfile(file.path, temporary.path, nil, copyfile_flags_t(COPYFILE_ALL | COPYFILE_CLONE)) == 0 else {
            let reason = String(cString: strerror(errno))
            // A copy refused half way leaves an empty file behind.
            unlink(temporary.path)
            throw EngineError(message: reason)
        }
        var renamed = false
        defer { if !renamed { unlink(temporary.path) } }
        let fd = open(temporary.path, O_RDWR)
        guard fd >= 0 else { throw EngineError(message: String(cString: strerror(errno))) }
        do {
            defer { close(fd) }
            guard try self.layout(fd) == layout else { throw Changed() }
            for piece in plan.pieces { try write(fd, piece.bytes, at: piece.at) }
            try sync(fd)
            try verify(original: file, copy: temporary, unchanged: layout.size, except: plan.changed)
            let written = try self.layout(fd)
            guard managed(in: try packet(fd, written) ?? Data()) == expected else {
                throw EngineError(message: "The XMP written into \(photo.lastPathComponent) didn’t read back the same, so the photograph was left as it was.")
            }
            // Its dates, then the swap, unless it changed meanwhile.
            try setDates(fd, created: before.st_birthtimespec, modified: modified)
        }
        var now = stat()
        guard lstat(file.path, &now) == 0, signature(now) == signature(before) else { throw Changed() }
        guard rename(temporary.path, file.path) == 0 else { throw EngineError(message: String(cString: strerror(errno))) }
        renamed = true
        let folder = open(file.deletingLastPathComponent().path, O_RDONLY)
        if folder >= 0 { fsync(folder); close(folder) }
    }

    /// The write made in the file itself: its old bytes kept on the Mac, the new ones written and synced, read back
    /// (only what changed, and the packet as the lab reads it). Anything wrong puts the old
    /// bytes back; a disk gone meanwhile has them put back when it returns (`DNGJournal.recover`).
    private static func inPlace(_ file: URL, photo: URL, before: stat, modified: timespec, layout: Layout, plan: Plan, expected: Managed) throws {
        try DNGJournal.writing(file.path) { try journaled(file, photo: photo, before: before, modified: modified, layout: layout, plan: plan, expected: expected) }
    }

    private static func journaled(_ file: URL, photo: URL, before: stat, modified: timespec, layout: Layout, plan: Plan, expected: Managed) throws {
        let fd = open(file.path, O_RDWR)
        guard fd >= 0 else { throw EngineError(message: String(cString: strerror(errno))) }
        defer { close(fd) }
        var opened = stat()
        guard fstat(fd, &opened) == 0, signature(opened) == signature(before) else { throw Changed() }
        // What goes over the original, as it is now.
        var pieces: [DNGJournal.Piece] = []
        for piece in plan.pieces where piece.at < layout.size {
            let count = min(piece.bytes.count, layout.size - piece.at)
            pieces.append(DNGJournal.Piece(at: piece.at, bytes: Data(try read(fd, at: piece.at, count: count))))
        }
        let entry = DNGJournal.Entry(path: file.path, size: layout.size, newSize: plan.size,
                                     created: [before.st_birthtimespec.tv_sec, before.st_birthtimespec.tv_nsec],
                                     modified: [before.st_mtimespec.tv_sec, before.st_mtimespec.tv_nsec], pieces: pieces)
        try DNGJournal.save(entry)
        do {
            // The last look before the first byte changes: another app's write wins, and this one tries again.
            var now = stat()
            guard fstat(fd, &now) == 0, signature(now) == signature(before) else { throw Changed() }
            for (index, piece) in plan.pieces.enumerated() {
                try stopForTests(at: index)
                try write(fd, piece.bytes, at: piece.at)
            }
            // The dates with the bytes, and one sync for both: on a share each is a wait for the server's disk.
            try setDates(fd, created: before.st_birthtimespec, modified: modified)
            try sync(fd)
            // Read back from the disk, not from what the Mac kept of it.
            _ = fcntl(fd, F_NOCACHE, 1)
            for piece in plan.pieces where try read(fd, at: piece.at, count: piece.bytes.count) != piece.bytes {
                throw EngineError(message: "Writing into \(photo.lastPathComponent) didn’t read back the same, so it was put back as it was.")
            }
            var after = stat()
            guard fstat(fd, &after) == 0, Int(after.st_size) == plan.size else {
                throw EngineError(message: "\(photo.lastPathComponent) didn’t keep the size it was written with, so it was put back as it was.")
            }
            let written = try self.layout(fd)
            guard managed(in: try packet(fd, written) ?? Data()) == expected else {
                throw EngineError(message: "The XMP written into \(photo.lastPathComponent) didn’t read back the same, so it was put back as it was.")
            }
        } catch is Changed {
            // Nothing was written yet.
            DNGJournal.remove(file.path)
            throw Changed()
        } catch is Vanished {
            throw EngineError(message: "The disk of \(photo.lastPathComponent) stopped answering; it will be put back as it was when it returns.")
        } catch {
            if (try? DNGJournal.restore(entry, into: fd)) != nil { DNGJournal.remove(file.path) }
            throw error
        }
        #if DEBUG
        beforeJournalRemoved?()
        #endif
        DNGJournal.remove(file.path)
    }

    /// For the tests: the disk went away mid-write, so nothing can be put back now.
    private struct Vanished: Error {}

    @inline(__always) private static func stopForTests(at index: Int) throws {
        #if DEBUG
        guard let fail = failAfter, index == fail.pieces else { return }
        if !fail.restores { throw Vanished() }
        throw EngineError(message: "The disk stopped answering.")
        #endif
    }

    /// Throws unless `copy`'s first `length` bytes are `original`'s, outside `ranges`.
    static func verify(original: URL, copy: URL, unchanged length: Int, except ranges: [Range<Int>]) throws {
        let a = try Data(contentsOf: original, options: .alwaysMapped)
        let b = try Data(contentsOf: copy, options: .alwaysMapped)
        guard a.count == length, b.count >= length else { throw Changed() }
        var start = 0
        let cuts = ranges.sorted { $0.lowerBound < $1.lowerBound }
        let same = a.withUnsafeBytes { x in
            b.withUnsafeBytes { y in
                func equal(_ from: Int, _ to: Int) -> Bool {
                    to <= from || memcmp(x.baseAddress! + from, y.baseAddress! + from, to - from) == 0
                }
                for cut in cuts {
                    if !equal(start, min(cut.lowerBound, length)) { return false }
                    start = max(start, cut.upperBound)
                }
                return equal(start, length)
            }
        }
        guard same else {
            throw EngineError(message: "Writing into \(original.lastPathComponent) would have changed more than its metadata, so it was left as it was.")
        }
    }
}
