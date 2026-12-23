// Qlick Lab — GPL-3.0-only.
import XCTest
@testable import QlickLab

/// What a stock's cartridge or box says of it.
final class StockArtTests: XCTestCase {
    private func stock(_ id: String, _ name: String, paper: Bool = false, bw: Bool = false, positive: Bool = false, target: String = "") -> Stock {
        Stock(.object(["id": .string(id), "name": .string(name), "paper": .bool(paper), "positive": .bool(positive), "bw": .bool(bw), "target_print": .string(target)]))
    }

    func testACardLeavesTheMakerOutOfTheName() {
        XCTAssertEqual(StockFacts.title(stock("kodak_portra_400", "Kodak Portra 400")), "Portra 400")
        XCTAssertEqual(StockFacts.title(stock("kodak_portra_endura", "Kodak Professional Portra Endura", paper: true)), "Portra Endura")
        XCTAssertEqual(StockFacts.title(stock("lomography_lomochrome_turquoise", "LomoChrome Turquoise")), "LomoChrome Turquoise")
        // A speed alone is no name.
        XCTAssertEqual(StockFacts.title(stock("cinestill_800t", "CineStill 800T")), "CineStill 800T")
    }

    func testThePushStaysOnTheCardAndLeavesTheCartridge() {
        let pushed = stock("kodak_portra_800_push1", "Kodak Portra 800 (Push 1)")
        XCTAssertEqual(StockFacts.title(pushed), "Portra 800 (Push 1)")
        XCTAssertEqual(StockFacts.short(pushed), "Portra 800")
    }

    func testTheProcessIsTheFilms() {
        func process(_ stock: Stock) -> FilmProcess { .of(stock, family: StockFacts.family(stock, cinemaPrints: ["kodak_2383"])) }
        XCTAssertEqual(process(stock("kodak_gold_200", "Kodak Gold 200")), .colour)
        XCTAssertEqual(process(stock("fujifilm_velvia_50", "Fujifilm Velvia 50", positive: true)), .slide)
        XCTAssertEqual(process(stock("ilford_hp5_plus", "Ilford HP5 Plus", bw: true)), .blackAndWhite)
    }
}
