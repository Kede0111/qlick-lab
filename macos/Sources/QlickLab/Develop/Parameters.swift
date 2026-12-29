import Foundation

/// Keep the full Rust schema, including fields the inspector doesn't expose.
/// Defaults come from the engine, so adding a Rust parameter cannot reset it here.
enum JSONValue: Codable, Equatable, Sendable {
    case object([String: JSONValue]), array([JSONValue]), string(String), number(Double), bool(Bool), null

    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let v = try? c.decode(Bool.self) { self = .bool(v) }
        else if let v = try? c.decode(Double.self) { self = .number(v) }
        else if let v = try? c.decode(String.self) { self = .string(v) }
        else if let v = try? c.decode([String: JSONValue].self) { self = .object(v) }
        else { self = .array(try c.decode([JSONValue].self)) }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .string(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    subscript(_ path: String) -> JSONValue {
        get { value(at: path.split(separator: ".").map(String.init)[...]) }
        set { set(newValue, at: path.split(separator: ".").map(String.init)[...]) }
    }

    private func value(at path: ArraySlice<String>) -> JSONValue {
        guard let key = path.first else { return self }
        switch self {
        case .object(let values): return values[key]?.value(at: path.dropFirst()) ?? .null
        case .array(let values):
            guard let i = Int(key), values.indices.contains(i) else { return .null }
            return values[i].value(at: path.dropFirst())
        default: return .null
        }
    }

    private mutating func set(_ value: JSONValue, at path: ArraySlice<String>) {
        guard let key = path.first else { self = value; return }
        switch self {
        case .object(var values):
            var child = values[key] ?? .object([:])
            child.set(value, at: path.dropFirst()); values[key] = child; self = .object(values)
        case .array(var values):
            guard let i = Int(key), values.indices.contains(i) else { return }
            values[i].set(value, at: path.dropFirst()); self = .array(values)
        default: break
        }
    }

    var double: Double { if case .number(let v) = self { return v }; return 0 }
    var bool: Bool { if case .bool(let v) = self { return v }; return false }
    var string: String { if case .string(let v) = self { return v }; return "" }
    var array: [JSONValue] { if case .array(let v) = self { return v }; return [] }

    /// The parameters that are lists of any length: marks, empty by default, and the curves' points.
    static let freeLists: Set<String> = Set(["spotting.spots", "spotting.heals", "dodge_burn.masks"] + CurvePlace.allCases.flatMap(\.paths))

    /// Keep new engine defaults, restore known fields, and discard removed fields.
    /// A saved `null` stays where `nullable` (the catalog's `nullable_paths`,
    /// `[*]` for every element) says it is a value, such as an infinite
    /// Langmuir knee, rather than falling back to the default.
    func restoring(_ saved: JSONValue, nullable: Set<String> = [], at path: String = "") -> JSONValue {
        switch (self, saved) {
        case (_, .null) where nullable.contains(path): return saved
        case (.object(let defaults), .object(let values)):
            var result = defaults
            for (key, value) in values {
                guard let fallback = defaults[key] else { continue }
                result[key] = fallback.restoring(value, nullable: nullable, at: path.isEmpty ? key : "\(path).\(key)")
            }
            return .object(result)
        // Lists the edit grows (spots, dodges and burns): taken as saved; the engine reads each entry's defaults.
        case (.array, .array) where Self.freeLists.contains(path): return saved
        case (.array(let defaults), .array(let values)) where defaults.count == values.count:
            return .array(zip(defaults, values).map { $0.restoring($1, nullable: nullable, at: "\(path)[*]") })
        case (.number, .number), (.bool, .bool), (.string, .string), (.null, _): return saved
        default: return self
        }
    }
}

struct Stock: Identifiable, Sendable {
    let id: String
    let name: String
    let paper: Bool
    let positive: Bool
    let bw: Bool
    let target: String
    let times: [Double]
    /// The resolved grain preset, per field of `Stock.grainFields`.
    let grain: JSONValue
    /// The film's anti-halation layer, "strong", "weak" or "no" ("" when unknown).
    let antihalation: String
    /// The light the film is balanced for, in kelvin: 5500 for daylight (D55), 3200 for tungsten.
    let lightKelvin: Double
    /// Ported from Fotufilm; and, for those, whether from the manufacturer's
    /// data rather than modelled from sample photographs (Settings › Fotufilm films).
    let fotufilm: Bool
    let manufacturerData: Bool
    /// Not a paper but the lab's scanner, chosen in its place: the film is scanned on a Frontier.
    let scanner: Bool
    static let grainFields = ["rms_granularity", "density_min", "uniformity", "particle_scale_sublayers"]
    /// The DIR gammas and halation baseline the film's presets fill while the
    /// edit leaves them unset (`null`).
    static let dirHalationPaths = [
        "film_render.dir_couplers.gamma_samelayer_rgb", "film_render.dir_couplers.gamma_interlayer_r_to_gb",
        "film_render.dir_couplers.gamma_interlayer_g_to_rb", "film_render.dir_couplers.gamma_interlayer_b_to_rg",
        "film_render.halation.halation_strength", "film_render.halation.halation_first_sigma_um"
    ]
    /// Every value a film's presets fill. Choosing a film resets them, as
    /// upstream re-applies its presets on a stock change.
    static let presetPaths = grainFields.map { "film_render.grain.\($0)" } + dirHalationPaths

    init(_ value: JSONValue) {
        id = value["id"].string; name = value["name"].string
        paper = value["paper"].bool; positive = value["positive"].bool; bw = value["bw"].bool
        target = value["target_print"].string
        antihalation = value["antihalation"].string
        lightKelvin = value["light_kelvin"] == .null ? 5500 : value["light_kelvin"].double
        times = value["development_times"].array.map(\.double)
        grain = value["grain"]
        // A catalog from before these fields lists every film.
        fotufilm = value["fotufilm"].bool
        manufacturerData = value["manufacturer_data"] != .bool(false)
        scanner = value["scanner"].bool
    }
}

/// Enlarger › Shifts move: how the magenta and yellow shift sliders move
/// each other. Together is the red↔cyan axis. Linked, they also reset together. A preference of the app, not of the
/// edit: the edit still holds just the two shifts, so presets are unchanged.
enum FilterLink: String, CaseIterable {
    case separate, together, opposite
    static let key = "filterShiftLink"
    static let magenta = "enlarger.m_filter_shift"
    static let yellow = "enlarger.y_filter_shift"
    static let range: ClosedRange<Double> = -50...50

    var title: String {
        switch self {
        case .separate: "Separately"
        case .together: "Together"
        case .opposite: "Opposite ways"
        }
    }

    /// The two shifts after moving `path` to `value` (already snapped). The
    /// other moves by the same change, so their gap (Together) or sum
    /// (Opposite) holds, with no jump on switching; at either end of the
    /// range both stop.
    func shifts(moving path: String, to value: Double, magenta: Double, yellow: Double) -> (magenta: Double, yellow: Double) {
        let movingMagenta = path == Self.magenta
        let (current, other) = movingMagenta ? (magenta, yellow) : (yellow, magenta)
        guard self != .separate else { return movingMagenta ? (value, yellow) : (magenta, value) }
        let sign: Double = self == .together ? 1 : -1
        // The other's room to move, in the moving slider's direction.
        let (low, high) = sign > 0 ? (Self.range.lowerBound - other, Self.range.upperBound - other)
                                   : (other - Self.range.upperBound, other - Self.range.lowerBound)
        let delta = min(max(value - current, min(low, 0)), max(high, 0))
        let (moved, followed) = (current + delta, other + sign * delta)
        return movingMagenta ? (moved, followed) : (followed, moved)
    }
}

/// Settings › Fotufilm films: which of the films ported from Fotufilm the
/// film menus and the tray list. Only the lists: an edit, a preset or a
/// thumbnail with a hidden film keeps it.
enum FotufilmFilms: String, CaseIterable {
    case all, datasheets, off
    static let key = "fotufilmFilms"

    var title: String {
        switch self {
        case .all: "All"
        case .datasheets: "From datasheets"
        case .off: "None"
        }
    }

    func lists(_ stock: Stock) -> Bool {
        switch self {
        case .all: true
        case .datasheets: !stock.fotufilm || stock.manufacturerData
        case .off: !stock.fotufilm
        }
    }
}

/// Stocks of one kind, in catalog order, for sectioned stock menus.
struct StockGroup: Identifiable {
    let title: String
    let stocks: [Stock]
    var id: String { title }

    static func films(_ films: [Stock], papers: [Stock]) -> [StockGroup] {
        let cinemaPrints = Set(papers.filter(\.isMotionPicturePrint).map(\.id))
        return group(films, order: ["Colour Negative", "Colour Slide", "Motion Picture", "Black & White"]) {
            $0.bw ? "Black & White" : $0.positive ? "Colour Slide" : cinemaPrints.contains($0.target) ? "Motion Picture" : "Colour Negative"
        }
    }

    static func papers(_ papers: [Stock]) -> [StockGroup] {
        group(papers, order: ["Colour Paper", "Motion Picture Print", "Black & White", "Scanner"]) {
            $0.scanner ? "Scanner" : $0.bw ? "Black & White" : $0.isMotionPicturePrint ? "Motion Picture Print" : "Colour Paper"
        }
    }

    /// The stocks matching every word of `query` in their name, id or group
    /// title, ignoring case and accents ("portra 160", "kodak slide");
    /// groups left empty drop out.
    static func matching(_ query: String, in groups: [StockGroup]) -> [StockGroup] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return groups }
        return groups.compactMap { group in
            let stocks = group.stocks.filter { stock in
                let text = "\(stock.name) \(stock.id.replacingOccurrences(of: "_", with: " ")) \(group.title)"
                return words.allSatisfy { text.localizedStandardContains($0) }
            }
            return stocks.isEmpty ? nil : StockGroup(title: group.title, stocks: stocks)
        }
    }

    private static func group(_ stocks: [Stock], order: [String], kind: (Stock) -> String) -> [StockGroup] {
        let grouped = Dictionary(grouping: stocks, by: kind)
        return order.compactMap { title in grouped[title].map { StockGroup(title: title, stocks: $0) } }
    }
}

extension Stock {
    var isMotionPicturePrint: Bool { paper && (name.contains("Vision") || name.contains("Print Film")) }
}

/// Human-readable names for engine option identifiers.
func optionTitle(_ option: String) -> String {
    let titles = [
        "scene": "Scene", "average": "Average", "median": "Median", "center_weighted": "Centre-Weighted", "partial": "Partial",
        "matrix": "Matrix", "multi_zone": "Multi-Zone", "highlight_weighted": "Highlight-Weighted",
        "as_shot": "As Shot", "daylight": "Daylight", "tungsten": "Tungsten", "custom": "Custom", "film_light": "Film Light",
        "black_pro_mist": "Black Pro-Mist", "glimmerglass": "Glimmerglass", "pro_mist": "Pro-Mist", "cinebloom": "CineBloom",
        "off": "Off", "oklch": "OKLCh", "oklrab": "OKLrab", "cam16ucs": "CAM16-UCS", "aces_rgc": "ACES RGC", "xy": "xy Chromaticity",
        "hanatos2025": "Hanatos 2025", "arctic2026beta04": "Arctic 2026 (Beta 04)", "mallett2019": "Mallett 2019",
        "none": "None", "hoya_x0": "Hoya X0 (yellow-green)", "hoya_x1": "Hoya X1 (green)", "hoya_y2": "Hoya Y2 (yellow)",
        "hoya_ya3": "Hoya YA3 (deep yellow)", "hoya_r1": "Hoya R1 (red)",
        "TH-KG3": "Halogen", "TH-KG3-L": "Halogen through a lens", "BB3200": "Tungsten 3200 K",
        "D50": "D50", "D55": "D55", "D65": "D65", "inscribed_hull": "Smooth hull", "locus": "Spectral locus", "reference": "Reference white"
    ]
    return titles[option] ?? option.replacingOccurrences(of: "_", with: " ").capitalized
}

/// The exposure that matches the camera's brightness, solved live for the
/// settings it depends on. `prep.exposure_ev` holds the total the engine
/// sees; the Exposure slider shows and edits the part above `ev`.
struct BrightnessMatch: Codable, Equatable, Sendable {
    /// The solved Prep exposure; nil until the first solve.
    var ev: Double?
    /// `EditorModel.matchInputs` the value was solved for.
    var inputs: JSONValue?
    /// The solve held exposure back to keep highlights off paper white.
    var highlightLimited = false
}

struct EditState: Codable, Equatable, Sendable {
    var params: JSONValue = .object([:])
    var film = "kodak_gold_200"
    var paper = "kodak_portra_endura"
    var limitPreview = false
    /// Drawn around the developed photograph; not part of the render.
    var border = BorderSettings()
    /// Trims the developed photograph; not part of the render.
    var crop = CropSettings()
    /// Prep › Match camera brightness: present while it's on. Sessions from
    /// before it decode as off and keep their exposure.
    var brightnessMatch: BrightnessMatch?

    /// The state without presentation-only settings, to decide whether an
    /// edit needs a new render. The preview is never rotated: the canvas
    /// turns it, and saving and exporting rotate the result. With an Image
    /// Size target the crop's extent sets the working size, so it stays; its
    /// position, angle and ratio never change the render.
    var rendered: EditState {
        var state = self; state.border = BorderSettings(); state.crop = CropSettings(); state.brightnessMatch = nil
        if ImageSize.mode(of: params) == .longestSide, crop.cropped {
            state.crop.rect = CGRect(origin: .zero, size: crop.rect.size)
        }
        state.params["io.rotate_cw"] = .null
        return state
    }
}

extension EditState {
    /// A white balance found for the photograph (Auto's, the eyedropper's), as its Custom one: to the nearest 10 K.
    static func customBalance(_ found: (temperature: Double, tint: Double)) -> [(String, JSONValue)] {
        [("io.raw_white_balance.mode", .string("custom")),
         ("io.raw_white_balance.temperature", .number((found.temperature / 10).rounded() * 10)),
         ("io.raw_white_balance.tint", .number(found.tint))]
    }
    mutating func setBalance(_ found: (temperature: Double, tint: Double)) {
        for (path, value) in Self.customBalance(found) { params[path] = value }
    }
}
