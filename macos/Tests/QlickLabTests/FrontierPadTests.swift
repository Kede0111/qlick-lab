// Qlick Lab — GPL-3.0-only.
import AppKit
import XCTest
@testable import QlickLab

/// The numeric keypad as the Frontier's board.
@MainActor final class FrontierPadTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUp() { suite = TestDefaults.name("frontier-pad"); defaults = UserDefaults(suiteName: suite) }
    override func tearDown() { TestDefaults.remove(suite) }

    private func event(_ code: UInt16, held: Bool = false, at time: TimeInterval = 1) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .numericPad, timestamp: time, windowNumber: 0, context: nil,
                         characters: "", charactersIgnoringModifiers: "", isARepeat: held, keyCode: code)!
    }

    func testTheKeysLieAsOnTheFrontiersBoard() {
        let pad = FrontierPad(defaults: defaults)
        let caps: [(FrontierKey, String)] = [(.lessCyan, "7"), (.lessMagenta, "8"), (.lessYellow, "9"), (.moreCyan, "4"), (.moreMagenta, "5"), (.moreYellow, "6"),
                                             (.lessDensity, "1"), (.neutral, "2"), (.moreDensity, "3"), (.lessDensity3, "0"), (.moreDensity3, "↩"), (.straighten, "*"), (.filmEdges, "/")]
        for (key, cap) in caps { XCTAssertEqual(FrontierPad.layout.first { pad.keys[$0.id] == key }?.cap, cap, key.title) }
        XCTAssertEqual(FrontierPad.layout.count, 17)
        XCTAssertEqual(Set(FrontierPad.layout.map(\.id)).count, 17)
    }

    func testAKeyMovesItsOwnChannelAlone() {
        XCTAssertEqual(FrontierKey.moreMagenta.pressed([1, 2, 3, 4]), [1, 3, 3, 4])
        XCTAssertEqual(FrontierKey.lessCyan.pressed([1, 2, 3, 4], times: 3), [-2, 2, 3, 4])
        XCTAssertEqual(FrontierKey.lessDensity3.pressed([1, 2, 3, 4]), [1, 2, 3, 1])
        XCTAssertEqual(FrontierKey.neutral.pressed([1, 2, 3, 4]), [1, 2, 3, 0])
        XCTAssertEqual(FrontierKey.noColor.pressed([1, 2, 3, 4]), [0, 0, 0, 4])
        XCTAssertNil(FrontierKey.neutral.pressed([1, 2, 3, 0]))
        XCTAssertNil(FrontierKey.moreDensity.pressed([0, 0, 0, ScannerSettings.keyReach]))
        for key in [FrontierKey.straighten, .filmEdges, .previous, .next] { XCTAssertNil(key.pressed([1, 2, 3, 4])) }
        // Black and white has density alone.
        XCTAssertNil(FrontierKey.moreCyan.pressed([0, 0, 0, 0], colored: false))
        XCTAssertNil(FrontierKey.noColor.pressed([1, 0, 0, 0], colored: false))
        XCTAssertEqual(FrontierKey.moreDensity.pressed([0, 0, 0, 0], colored: false), [0, 0, 0, 1])
    }

    func testOffTheKeypadIsLeftAlone() {
        let pad = FrontierPad(defaults: defaults)
        XCTAssertFalse(pad.active)
        XCTAssertFalse(pad.keyDown(event(89)) { _ in XCTFail("pressed") })
        pad.active = true
        // The digits over the letters and a keypad key with nothing on it too.
        XCTAssertFalse(pad.keyDown(event(26)) { _ in XCTFail("pressed") })
        XCTAssertFalse(pad.keyDown(event(78)) { _ in XCTFail("pressed") })
        var pressed: [FrontierKey] = []
        XCTAssertTrue(pad.keyDown(event(89)) { pressed.append($0) })
        XCTAssertEqual(pressed, [.lessCyan])
        XCTAssertEqual(pad.down, .lessCyan)
        XCTAssertFalse(pad.keyUp(91))
        XCTAssertTrue(pad.keyUp(89))
        XCTAssertNil(pad.down)
    }

    func testAKeyHeldGoesOnAtItsPace() {
        let pad = FrontierPad(defaults: defaults)
        pad.active = true
        var count = 0
        for step in 0..<10 { XCTAssertTrue(pad.keyDown(event(85, held: step > 0, at: 1 + Double(step) * 0.05)) { _ in count += 1 }) }
        XCTAssertEqual(count, 4)
    }

    func testAKeyChangedIsKeptAndNoneIsLost() {
        let pad = FrontierPad(defaults: defaults)
        pad.active = true
        pad.set(.straighten, for: 89)
        XCTAssertEqual(pad.keys[89], .straighten)
        XCTAssertEqual(pad.keys[67], .lessCyan)
        pad.set(nil, for: 84)
        XCTAssertFalse(pad.classic)
        pad.classic = true
        XCTAssertEqual(pad.changes, 3)
        let again = FrontierPad(defaults: defaults)
        XCTAssertTrue(again.active)
        XCTAssertTrue(again.classic)
        XCTAssertEqual(again.keys, pad.keys)
        again.reset()
        XCTAssertEqual(FrontierPad(defaults: defaults).keys, FrontierPad.standard)
    }

    /// The film's edges on / for a keypad changed before they were on it, unless another key is there or it was emptied since.
    func testAKeyAddedSinceGoesToItsPlace() {
        defaults.set(["67": "straighten", "89": "moreCyan"], forKey: FrontierPad.keysKey)
        let pad = FrontierPad(defaults: defaults)
        XCTAssertEqual(pad.keys[75], .filmEdges)
        XCTAssertEqual(pad.keys[89], .moreCyan)
        pad.set(nil, for: 75)
        XCTAssertNil(FrontierPad(defaults: defaults).keys[75])
        pad.reset()
        XCTAssertEqual(FrontierPad(defaults: defaults).keys[75], .filmEdges)
        defaults.set(["75": "next"], forKey: FrontierPad.keysKey)
        XCTAssertEqual(FrontierPad(defaults: defaults).keys[75], .next)
        // Nor on the key that turns the keypad on and off.
        defaults.set(["67": "straighten"], forKey: FrontierPad.keysKey)
        defaults.set("75|Keypad /", forKey: FrontierPad.switchKey)
        XCTAssertNil(FrontierPad(defaults: defaults).keys[75])
    }

    func testTheFilmsEdgesArePressedOnceHeldOrNot() {
        let pad = FrontierPad(defaults: defaults)
        pad.active = true
        var count = 0
        for step in 0..<10 { XCTAssertTrue(pad.keyDown(event(75, held: step > 0, at: 1 + Double(step) * 0.2)) { _ in count += 1 }) }
        XCTAssertEqual(count, 1)
    }

    // MARK: The switch

    private func key(_ code: UInt16, _ typed: String, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 1, windowNumber: 0, context: nil,
                         characters: typed, charactersIgnoringModifiers: typed, isARepeat: false, keyCode: code)!
    }

    func testNumLockTurnsItOnAndOffUnlessAnotherKeyIsChosen() {
        let pad = FrontierPad(defaults: defaults)
        XCTAssertEqual(pad.toggle, .standard)
        XCTAssertTrue(pad.isToggle(key(71, "\u{F739}"), typing: true))
        XCTAssertFalse(pad.isToggle(key(71, "\u{F739}", .command), typing: false))
        pad.setToggle(.init(code: 40, cap: "K"))
        XCTAssertFalse(pad.isToggle(key(71, "\u{F739}"), typing: false))
        XCTAssertTrue(pad.isToggle(key(40, "k"), typing: false))
        // A letter waits while words are typed.
        XCTAssertFalse(pad.isToggle(key(40, "k"), typing: true))
        XCTAssertEqual(FrontierPad(defaults: defaults).toggle, .init(code: 40, cap: "K"))
        pad.setToggle(nil)
        XCTAssertNil(FrontierPad(defaults: defaults).toggle)
        pad.reset()
        XCTAssertEqual(FrontierPad(defaults: defaults).toggle, .standard)
    }

    func testTheSwitchPressesNothingElse() {
        let pad = FrontierPad(defaults: defaults)
        pad.setToggle(.init(code: 67, cap: "Keypad *"))
        XCTAssertNil(pad.keys[67])
        XCTAssertNil(FrontierPad(defaults: defaults).keys[67])
        // Num Lock given a key of the Frontier's before there was a switch: it keeps it.
        defaults.removeObject(forKey: FrontierPad.switchKey)
        let other = FrontierPad(defaults: defaults)
        other.set(.neutral, for: 71)
        XCTAssertNil(FrontierPad(defaults: defaults).toggle)
    }

    func testAKeyWithAUseInTheLabIsRefused() {
        let keys = ShortcutStore(defaults: defaults)
        func made(_ event: NSEvent) -> FrontierPad.Switch? { try? FrontierPad.toggle(from: event, keys: keys, menus: []).get() }
        XCTAssertEqual(made(key(71, "\u{F739}")), .standard)
        XCTAssertEqual(made(key(40, "k")), .init(code: 40, cap: "K"))
        XCTAssertEqual(made(key(97, "\u{F709}")), .init(code: 97, cap: "F6"))
        XCTAssertEqual(made(key(89, "7", .numericPad)), .init(code: 89, cap: "Keypad 7"))
        for (code, typed) in [(35, "p"), (5, "g"), (18, "1"), (13, "w"), (36, "\r"), (49, " "), (123, "\u{F702}"), (51, "\u{7f}")] as [(UInt16, String)] {
            XCTAssertNil(made(key(code, typed)), typed)
        }
        XCTAssertNil(made(key(40, "k", .command)))
    }
}
