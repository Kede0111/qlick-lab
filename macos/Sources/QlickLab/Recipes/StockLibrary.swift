// Qlick Lab — GPL-3.0-only.
import Observation
import SwiftUI

/// What a profile's own file says of a stock: read from `data/profiles/<id>.json`, never invented. The curves are
/// the measured (or modelled) data the engine simulates with, so a stock's card shows its real character.
struct StockProfile: Sendable {
    var type = ""
    var use = ""
    var support = ""
    var antihalation = ""
    var referenceIlluminant = ""
    var targetPrint = ""
    var copyright = ""
    var license = ""
    var version = ""
    /// log₁₀ exposure, and the density of each layer at it.
    var logExposure: [Double] = []
    var density: [[Double]] = []
    var wavelengths: [Double] = []
    /// log₁₀ sensitivity of each layer by wavelength.
    var sensitivity: [[Double?]] = []

    nonisolated static func read(_ url: URL) -> StockProfile? {
        guard let data = try? Data(contentsOf: url), let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        var profile = StockProfile()
        let info = json["info"] as? [String: Any] ?? [:], metadata = json["metadata"] as? [String: Any] ?? [:], curves = json["data"] as? [String: Any] ?? [:]
        func text(_ value: Any?) -> String { value as? String ?? "" }
        profile.type = text(info["type"]); profile.use = text(info["use"]); profile.support = text(info["support"])
        profile.antihalation = text(info["antihalation"]); profile.referenceIlluminant = text(info["reference_illuminant"])
        profile.targetPrint = text(info["target_print"])
        profile.copyright = text(metadata["copyright"]); profile.license = text(metadata["license"]); profile.version = text(metadata["version"])
        profile.logExposure = (curves["log_exposure"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
        profile.density = (curves["density_curves"] as? [[Any]] ?? []).map { $0.compactMap { ($0 as? NSNumber)?.doubleValue } }
        profile.wavelengths = (curves["wavelengths"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.doubleValue }
        profile.sensitivity = (curves["log_sensitivity"] as? [[Any]] ?? []).map { $0.map { ($0 as? NSNumber)?.doubleValue } }
        return profile
    }
}

@MainActor @Observable final class StockProfiles {
    private(set) var profiles: [String: StockProfile] = [:]
    @ObservationIgnored private var reading: Set<String> = []

    func get(_ id: String, data: URL?) -> StockProfile? {
        if let known = profiles[id] { return known }
        guard let data, reading.insert(id).inserted else { return nil }
        let url = data.appendingPathComponent("profiles/\(id).json")
        Task { [weak self] in
            let profile = await Task.detached(priority: .utility) { StockProfile.read(url) }.value
            self?.profiles[id] = profile ?? StockProfile()
        }
        return nil
    }
}

/// What a stock's name and catalog entry say of it.
enum StockFacts {
    static let makers = ["Kodak", "Fujifilm", "Fujicolor", "Fuji", "Ilford", "Agfa", "CineStill", "Lomography", "LomoChrome", "Harman", "Leica"]

    static func maker(_ stock: Stock) -> String {
        let name = stock.name
        if let maker = makers.first(where: { name.hasPrefix($0) }) { return maker == "Fujicolor" || maker == "Fuji" ? "Fujifilm" : maker == "LomoChrome" ? "Lomography" : maker }
        let prefix = stock.id.split(separator: "_").first.map(String.init) ?? ""
        return makers.first { $0.lowercased() == prefix } ?? prefix.capitalized
    }

    /// The speed in the stock's name, if it has one ("Portra 400", "Vision3 500T", "Velvia 50").
    static func speed(_ stock: Stock) -> Int? {
        guard !stock.paper else { return nil }
        let speeds: Set<Int> = [25, 50, 64, 100, 125, 160, 200, 250, 400, 500, 800, 1600, 3200]
        let words = stock.name.split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
        return words.compactMap { word -> Int? in
            // "500T", "250D", "100F", "400H": a speed with the stock's letter.
            let digits = word.drop { !$0.isNumber }.prefix { $0.isNumber }
            guard !digits.isEmpty, word.count - digits.count <= 2, let speed = Int(digits), speeds.contains(speed) else { return nil }
            return speed
        }.last
    }

    /// The stock's name without its maker, nor what's said of it between brackets: "Portra 400", "HP5 Plus".
    static func short(_ stock: Stock) -> String { String(title(stock).prefix { $0 != "(" }).trimmingCharacters(in: .whitespaces) }

    /// The stock's name without its maker, where the maker is said beside it.
    static func title(_ stock: Stock) -> String {
        let title = [maker(stock), "Professional"].reduce(stock.name) { $0.replacingOccurrences(of: $1 + " ", with: "") }
        // "CineStill 800T": a speed alone is no name.
        return title.first?.isNumber == true ? stock.name : title
    }

    enum Family: String, CaseIterable, Identifiable {
        case colourNegative, slide, cinema, infrared, blackAndWhite, colourPaper, cinemaPrint, blackAndWhitePaper
        var id: String { rawValue }
        var title: String {
            switch self {
            case .colourNegative: "Colour negative"
            case .slide: "Slides"
            case .cinema: "Cinema films"
            case .infrared: "Infrared"
            case .blackAndWhite: "Black & white"
            case .colourPaper: "Colour papers"
            case .cinemaPrint: "Cinema print films"
            case .blackAndWhitePaper: "Black & white papers"
            }
        }
    }

    static func family(_ stock: Stock, cinemaPrints: Set<String>) -> Family {
        if stock.paper { return stock.bw ? .blackAndWhitePaper : stock.isMotionPicturePrint ? .cinemaPrint : .colourPaper }
        if stock.id.contains("aerochrome") || stock.id.contains("infrared") { return .infrared }
        if stock.bw { return .blackAndWhite }
        if stock.positive { return .slide }
        return cinemaPrints.contains(stock.target) ? .cinema : .colourNegative
    }

    static func kind(_ stock: Stock, family: Family) -> String {
        switch family {
        case .colourNegative: "Colour negative"
        case .slide: "Colour slide"
        case .cinema: "Cinema negative"
        case .infrared: "Colour infrared"
        case .blackAndWhite: stock.positive ? "Black & white slide" : "Black & white negative"
        case .colourPaper: "Colour paper"
        case .cinemaPrint: "Cinema print film"
        case .blackAndWhitePaper: "Black & white paper"
        }
    }

    /// Where the profile comes from and how far it can be trusted, as NEgs documents it.
    static func provenance(_ stock: Stock, profile: StockProfile?) -> String {
        if stock.fotufilm {
            return stock.manufacturerData
                ? "Profile adapted from Fotufilm (MUAStudio Inc., CC BY-SA 4.0), built on the maker's data."
                : "Profile adapted from Fotufilm (MUAStudio Inc., CC BY-SA 4.0), modelled from photographs: an approximation, not a measurement of the film."
        }
        if ["kodak_trix400_d76_8min", "ilford_mgrc_deluxe_grade2"].contains(stock.id) {
            return "Profile made from Kodak's and Ilford's datasheets, in spektrafilm's format. Experimental."
        }
        if stock.id == "leica_monopan_50" {
            return "Profile made from Leica's spectral sensitivity and ADOX HR-50's characteristic curve (the film it is taken to be), in spektrafilm's format. Experimental."
        }
        return "spektrafilm profile by Andrea Volpato (CC BY-SA 4.0), built on the maker's published datasheets."
    }
}

// MARK: The room

/// Films, or papers: the shelf of stocks the engine simulates, each shown by its own data, with a preview developed
/// on the open photograph. Nothing here is a fictional profile or a stand-in picture.
struct StockLibrary: View {
    let model: EditorModel
    let papers: Bool
    @State private var query = ""
    @State private var family: StockFacts.Family?
    @State private var filter = ShelfFilter.all
    @AppStorage(StockSort.key) private var sort = StockSort.catalogue
    @State private var selected: String?

    private var lab: LabState { model.lab }
    /// Narrower than this, the categories fold into a menu over the stocks.
    private static let roomy: CGFloat = 940

    var body: some View {
        GeometryReader { proxy in room(narrow: proxy.size.width < Self.roomy) }
    }

    private func room(narrow: Bool) -> some View {
        // Every stock, hidden ones too: the shelf is where they're shown again.
        let all = papers ? model.papers : model.films
        let stocks = all.filter { !lab.isHidden(stock: $0.id) }
        let hiddenCount = all.count - stocks.count
        let cinemaPrints = Set(model.papers.filter(\.isMotionPicturePrint).map(\.id))
        let families = Dictionary(grouping: stocks) { StockFacts.family($0, cinemaPrints: cinemaPrints) }
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        let shown = ShelfRules.stocks(all, sort: sort, speed: StockFacts.speed).filter { stock in
            let stockFamily = StockFacts.family(stock, cinemaPrints: cinemaPrints)
            if let family, stockFamily != family { return false }
            if !filter.keeps(favourite: lab.isFavourite(stock: stock.id), hidden: lab.isHidden(stock: stock.id)) { return false }
            let text = "\(stock.name) \(StockFacts.maker(stock)) \(stockFamily.title) \(StockFacts.speed(stock).map { "ISO \($0)" } ?? "")"
            return words.allSatisfy { text.localizedStandardContains($0) }
        }
        let current = selected.flatMap { id in all.first { $0.id == id } } ?? stocks.first { $0.id == (papers ? model.paper : model.film) } ?? shown.first
        return HStack(spacing: 0) {
            // Families.
            if !narrow { VStack(alignment: .leading, spacing: 2) {
                kinds.padding(.bottom, 10)
                RoomButton(symbol: papers ? "doc.plaintext" : "film.stack", title: papers ? "All papers" : "All films", on: family == nil && filter == .all,
                           trailing: "\(stocks.count)") { family = nil; filter = .all }
                RoomButton(symbol: "star", title: "Favourites", on: filter == .favourites, trailing: "\(stocks.filter { lab.isFavourite(stock: $0.id) }.count)") {
                    filter = filter == .favourites ? .all : .favourites; family = nil
                }
                RoomButton(symbol: "eye.slash", title: "Hidden", on: filter == .hidden, trailing: "\(hiddenCount)") {
                    filter = filter == .hidden ? .all : .hidden; family = nil
                }
                .help("Hidden from the trays and menus")
                CapsLabel("Categories").padding(.leading, 10).padding(.top, 16).padding(.bottom, 4)
                ForEach(StockFacts.Family.allCases.filter { families[$0] != nil }) { item in
                    RoomButton(symbol: "circle", title: item.title, on: family == item, trailing: "\(families[item]?.count ?? 0)") {
                        family = family == item ? nil : item; if filter == .favourites { filter = .all }
                    }
                }
                Spacer()
            }
            .padding(10)
            .frame(width: 214)
            .background(Color(white: 0.045)) }

            VStack(spacing: 0) {
                HStack(spacing: narrow ? 6 : 10) {
                    if narrow {
                        kinds
                        categories(stocks: stocks, families: families, hidden: hiddenCount)
                    }
                    ShelfSearch(prompt: narrow ? "Search…" : papers ? "Search papers…" : "Search films…", query: $query, width: narrow ? 110 : 280)
                    Menu {
                        Picker("Sort", selection: $sort) { ForEach(StockSort.allCases, id: \.self) { Text($0.title).tag($0) } }
                            .pickerStyle(.inline).labelsHidden()
                    } label: {
                        if narrow { Image(systemName: "arrow.up.arrow.down").font(.system(size: 12, weight: .medium)) } else { Text("Sort  \(sort.title)").font(Theme.caps(11)) }
                    }
                    .menuStyle(.borderlessButton).fixedSize().help("The order of the \(papers ? "papers" : "films")")
                    Spacer(minLength: 0)
                    if narrow { EmptyView() } else if model.source == nil {
                        Text("Open a photograph to see each \(papers ? "paper" : "film") on it.").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                    } else if let item = model.sourceItem {
                        Text("Previews developed on \(model.library.name(of: item))").font(.system(size: 11.5)).foregroundStyle(Theme.dim)
                    }
                }
                .padding(.horizontal, narrow ? 10 : 16).frame(height: 44)
                .background(Color(white: 0.04))
                .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.06)).frame(height: 1) }
                ScrollView(.vertical) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 172, maximum: 230), spacing: 14, alignment: .top)], alignment: .leading, spacing: 18) {
                        ForEach(shown) { stock in
                            StockCard(model: model, stock: stock, family: StockFacts.family(stock, cinemaPrints: cinemaPrints),
                                      selected: current?.id == stock.id, inUse: stock.id == (papers ? model.paper : model.film)) { selected = stock.id }
                        }
                    }
                    .padding(20)
                    if shown.isEmpty {
                        Text(filter == .hidden && query.isEmpty ? "No \(papers ? "paper" : "film") is hidden." : "No \(papers ? "paper" : "film") matches.").font(.system(size: 12.5)).foregroundStyle(Theme.dim).padding(.top, 60)
                    }
                }
            }
            .background(Theme.bg)

            if let current {
                StockDetail(model: model, stock: current, family: StockFacts.family(current, cinemaPrints: cinemaPrints))
                    .frame(width: 330)
                    .background(Color(white: 0.06))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.06)).frame(width: 1) }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    /// Stocks: films and papers in one room.
    private var kinds: some View {
        QSegmented(options: [(false, "Films", "The films, the negative or slide in the camera (⌥⌘6)"),
                             (true, "Papers", "The papers the films are printed on")],
                   selection: Binding(get: { papers }, set: { lab.show($0 ? .papers : .films) }))
    }

    /// The left column's choices as one menu.
    private func categories(stocks: [Stock], families: [StockFacts.Family: [Stock]], hidden: Int) -> some View {
        let whole = papers ? "All papers" : "All films"
        let title = family?.title ?? (filter == .favourites ? "Favourites" : filter == .hidden ? "Hidden" : whole)
        func item(_ text: String, on: Bool, _ action: @escaping () -> Void) -> some View {
            Button(action: action) { if on { Label(text, systemImage: "checkmark") } else { Text(text) } }
        }
        return Menu {
            item("\(whole) · \(stocks.count)", on: family == nil && filter == .all) { family = nil; filter = .all }
            item("Favourites · \(stocks.filter { lab.isFavourite(stock: $0.id) }.count)", on: filter == .favourites) { filter = .favourites; family = nil }
            item("Hidden · \(hidden)", on: filter == .hidden) { filter = .hidden; family = nil }
            Divider()
            ForEach(StockFacts.Family.allCases.filter { families[$0] != nil }) { entry in
                item("\(entry.title) · \(families[entry]?.count ?? 0)", on: family == entry) { family = entry; filter = .all }
            }
        } label: {
            HStack(spacing: 4) {
                Text(title).font(Theme.caps(11.5)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 8, weight: .semibold)).foregroundStyle(Theme.dim)
            }
            .foregroundStyle(Theme.paper).frame(maxWidth: 110, minHeight: 26).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .help("Categories")
    }
}

/// The request for a stock's preview on the open photograph: the engine develops it, as a click on the stock would.
@MainActor private func stockRequest(_ model: EditorModel, _ stock: Stock, longSide: Int) -> LabDeveloper.Request? {
    guard let item = model.sourceItem else { return nil }
    // A paper is tried under the photograph's own film; not on a slide, which is scanned and has no print.
    if stock.paper {
        guard !model.state.params["io.scan_film"].bool else { return nil }
        return LabDeveloper.Request(item: item, paper: stock.id, longSide: longSide)
    }
    return LabDeveloper.Request(item: item, film: stock.id, longSide: longSide)
}

private struct StockCard: View {
    let model: EditorModel
    let stock: Stock
    let family: StockFacts.Family
    let selected: Bool
    let inUse: Bool
    let select: () -> Void
    @State private var image: CGImage?
    @State private var hovered = false

    var body: some View {
        let lab = model.lab
        let favourite = lab.isFavourite(stock: stock.id)
        VStack(alignment: .leading, spacing: 7) {
            ZStack {
                Color(white: 0.09)
                if let image {
                    Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fill)
                } else {
                    // Without a photograph: the stock's own characteristic curves.
                    StockCurves(profile: lab.stockProfiles.get(stock.id, data: model.labEnginePaths?.data), kind: .density, bw: stock.bw, compact: true)
                        .padding(12)
                }
            }
            .aspectRatio(1.5, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(selected ? Theme.paper : Color.white.opacity(hovered ? 0.3 : 0.08), lineWidth: selected ? 1.5 : 1))
            .overlay(alignment: .topTrailing) {
                Button { lab.toggleFavourite(stock.id) } label: {
                    Image(systemName: favourite ? "star.fill" : "star").font(.system(size: 11.5)).foregroundStyle(favourite ? Theme.paper : Color.white.opacity(0.7))
                        .frame(width: 26, height: 26).contentShape(Rectangle())
                        .shadow(color: .black.opacity(0.7), radius: 2)
                }
                .buttonStyle(.plain).opacity(favourite || hovered ? 1 : 0)
                .help(favourite ? "Remove from Favourites" : "Add to Favourites")
            }
            StockTitle(art: { StockArt(stock: stock, family: family, height: StockArt.onCard) }) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if inUse { Circle().fill(Theme.accent).frame(width: 5, height: 5).help("Used by the open photograph") }
                    Text(stock.scanner ? stock.name : StockFacts.title(stock)).font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Theme.paper).lineLimit(1)
                }
                Text(([lab.isHidden(stock: stock.id) ? "Hidden" : nil, stock.scanner ? nil : StockFacts.maker(stock), family == .blackAndWhite ? family.title : StockFacts.kind(stock, family: family)] as [String?]).compactMap { $0 }.joined(separator: " · "))
                    .font(.system(size: 11)).foregroundStyle(Theme.dim).lineLimit(1)
            }
            .help(stock.name)
        }
        .opacity(lab.isHidden(stock: stock.id) ? 0.55 : 1)
        .contentShape(Rectangle())
        .onTapGesture(perform: select)
        .contextMenu {
            Button(favourite ? "Remove from Favourites" : "Add to Favourites") { lab.toggleFavourite(stock.id) }
            Button(lab.isHidden(stock: stock.id) ? "Show in the Lists" : "Hide from the Lists") { lab.setHidden(stock: stock.id, !lab.isHidden(stock: stock.id)) }
        }
        .onHover { hovered = $0 }
        .task(id: model.sourceItem) {
            image = nil
            guard let request = stockRequest(model, stock, longSide: 420) else { return }
            // The film in use first shows at once; the others as the helper gets to them.
            image = await model.lab.compareModel.developer.image(request)
        }
    }
}

private struct StockDetail: View {
    let model: EditorModel
    let stock: Stock
    let family: StockFacts.Family
    @State private var image: CGImage?

    var body: some View {
        let lab = model.lab
        let profile = lab.stockProfiles.get(stock.id, data: model.labEnginePaths?.data)
        let favourite = lab.isFavourite(stock: stock.id)
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 16) {
                if let image {
                    Image(decorative: image, scale: 2).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
                }
                StockArt(stock: stock, family: family, height: 128, leader: 294 - CartridgeArt.width(128))
                VStack(alignment: .leading, spacing: 4) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(stock.name).font(Theme.title(18)).foregroundStyle(Theme.paper).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button { lab.toggleFavourite(stock.id) } label: { Image(systemName: favourite ? "star.fill" : "star").foregroundStyle(favourite ? Theme.paper : Theme.dim) }
                            .buttonStyle(.plain)
                    }
                    Text(StockFacts.kind(stock, family: family)).font(.system(size: 12)).foregroundStyle(Theme.dim)
                }
                VStack(alignment: .leading, spacing: 7) {
                    fact("Maker", StockFacts.maker(stock))
                    if let speed = StockFacts.speed(stock) { fact("Speed", "ISO \(speed)") }
                    if let profile {
                        if !profile.use.isEmpty { fact("Usage", profile.use == "still" ? "Still photography" : profile.use == "cine" ? "Cinema" : profile.use) }
                        if !profile.referenceIlluminant.isEmpty, !stock.paper { fact("Balanced for", profile.referenceIlluminant == "TH-KG3" ? "Tungsten" : "Daylight (\(profile.referenceIlluminant))") }
                        if !profile.antihalation.isEmpty, !stock.paper { fact("Anti-halation", ["strong": "Strong", "weak": "Weak", "no": "None", "none": "None"][profile.antihalation] ?? profile.antihalation) }
                    }
                    if !stock.paper, let paper = model.papers.first(where: { $0.id == stock.target }) { fact("Printed on", paper.name) }
                    if stock.positive, !stock.paper { fact("Print", "Scanned directly (slide)") }
                    if !stock.times.isEmpty { fact("Developments", stock.times.map { "\(Int($0)) min" }.joined(separator: ", ")) }
                }
                if let profile, !profile.density.isEmpty {
                    chart("Characteristic curves", "Each layer's density by exposure (log H)") {
                        StockCurves(profile: profile, kind: .density, bw: stock.bw, compact: false)
                    }
                }
                if let profile, !profile.sensitivity.isEmpty, !stock.paper {
                    chart("Spectral sensitivity", "Each layer's sensitivity from 380 to 780 nm") {
                        StockCurves(profile: profile, kind: .sensitivity, bw: stock.bw, compact: false)
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    CapsLabel("Provenance")
                    Text(StockFacts.provenance(stock, profile: profile)).font(.system(size: 11.5)).foregroundStyle(Color(white: 0.7)).fixedSize(horizontal: false, vertical: true)
                    if let profile, !profile.copyright.isEmpty {
                        Text(profile.copyright).font(.system(size: 10.5)).foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true)
                    }
                    Text("A simulation from published data: it approaches the film, it doesn't replace it. \(StockFacts.maker(stock)) is a trademark of its owner, unconnected with Qlick Lab.")
                        .font(.system(size: 10.5)).foregroundStyle(Theme.faint).fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 8) {
                    Button(stock.paper ? "Print on This Paper" : "Develop on This Film") {
                        if stock.paper { model.choosePaper(stock.id) } else { model.chooseFilm(stock.id) }
                        lab.show(.develop)
                    }
                    .buttonStyle(QPrimaryButtonStyle()).disabled(model.source == nil || !model.canChangeEdits)
                    if !stock.paper {
                        Button("Compare with Other Films") {
                            var films = [model.film, stock.id]
                            films = films.reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
                            for other in lab.shelf.favouriteIDs(.film) where films.count < 3 && !films.contains(other) && model.films.contains(where: { $0.id == other }) { films.append(other) }
                            if films.count < 2, let other = model.films.first(where: { !films.contains($0.id) }) { films.append(other.id) }
                            lab.compare.films = films
                            lab.show(.compare); lab.compareModel.setKind(.films)
                        }
                        .buttonStyle(QPillButtonStyle()).disabled(model.source == nil)
                    }
                    let isDefault = stock.paper ? model.newPhotoPaper == stock.id : model.newPhotoFilm == stock.id
                    Button(isDefault ? "Default for new photographs ✓" : "Use by Default for New Photographs") {
                        if stock.paper { model.setNewPhotoPaper(stock.id) } else { model.setNewPhotoFilm(stock.id) }
                    }
                    .buttonStyle(QPillButtonStyle()).disabled(isDefault)
                    .help("Undeveloped frames show on this \(stock.paper ? "paper" : "film")")
                    let hidden = lab.isHidden(stock: stock.id)
                    Button(hidden ? "Show in the Lists" : "Hide from the Lists") { lab.setHidden(stock: stock.id, !hidden) }
                        .buttonStyle(QPillButtonStyle())
                        .help("Hidden from the trays and menus. Photographs developed with it keep it.")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(18)
        }
        .task(id: "\(stock.id)|\(model.sourceItem?.absoluteString ?? "")") {
            image = nil
            guard let request = stockRequest(model, stock, longSide: 900) else { return }
            image = await model.lab.compareModel.developer.image(request)
        }
    }

    private func fact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            CapsLabel(label, size: 9.5).frame(width: 104, alignment: .leading)
            Text(value).font(Theme.value(12)).foregroundStyle(Color(white: 0.86)).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func chart<Content: View>(_ title: String, _ help: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            CapsLabel(title)
            content().frame(height: 132)
                .padding(10)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color.white.opacity(0.04)))
                .help(help)
        }
    }
}

/// A profile's curves: the density of each layer against exposure, or its sensitivity against wavelength. The three
/// layers are drawn in the colours of the light they record (the only colour in the lab that isn't the pencil's:
/// it is data).
struct StockCurves: View {
    enum Kind { case density, sensitivity }
    let profile: StockProfile?
    let kind: Kind
    let bw: Bool
    let compact: Bool

    var body: some View {
        Canvas { context, size in
            guard let profile else { return }
            let xs = kind == .density ? profile.logExposure : profile.wavelengths
            let rows: [[Double?]] = kind == .density ? profile.density.map { $0.map(Optional.some) } : profile.sensitivity
            guard xs.count > 1, rows.count == xs.count else { return }
            let layers = bw ? 1 : min(rows.first?.count ?? 0, 3)
            var low = Double.infinity, high = -Double.infinity
            for row in rows { for value in row.prefix(layers) { if let value, value.isFinite { low = min(low, value); high = max(high, value) } } }
            guard high > low else { return }
            // Sensitivities fall off over decades: the top three are what shapes the picture.
            if kind == .sensitivity { low = max(low, high - 3) }
            let x0 = xs.first!, x1 = xs.last!
            func point(_ x: Double, _ y: Double) -> CGPoint {
                CGPoint(x: (x - x0) / (x1 - x0) * size.width, y: size.height - (min(max(y, low), high) - low) / (high - low) * size.height)
            }
            if !compact {
                var grid = Path()
                for step in 1..<4 { let y = size.height * CGFloat(step) / 4; grid.move(to: CGPoint(x: 0, y: y)); grid.addLine(to: CGPoint(x: size.width, y: y)) }
                context.stroke(grid, with: .color(.white.opacity(0.06)), lineWidth: 1)
            }
            let colours: [Color] = bw ? [Color(white: 0.85)] : [Color(red: 0.92, green: 0.3, blue: 0.28), Color(red: 0.35, green: 0.78, blue: 0.4), Color(red: 0.35, green: 0.55, blue: 0.98)]
            for layer in 0..<layers {
                var path = Path(), drawing = false
                for (index, x) in xs.enumerated() {
                    guard rows[index].indices.contains(layer), let value = rows[index][layer], value.isFinite, kind == .density || value >= low else { drawing = false; continue }
                    let p = point(x, value)
                    if drawing { path.addLine(to: p) } else { path.move(to: p); drawing = true }
                }
                context.stroke(path, with: .color(colours[layer].opacity(compact ? 0.75 : 0.95)), style: StrokeStyle(lineWidth: compact ? 1.2 : 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityLabel(kind == .density ? "Characteristic curves" : "Spectral sensitivity")
    }
}
