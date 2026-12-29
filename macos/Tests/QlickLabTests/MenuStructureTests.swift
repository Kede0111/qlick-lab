import AppKit
import XCTest
@testable import QlickLab

/// The menu bar: one command per shortcut, one title per menu, and the commands where they're looked for.
@MainActor final class MenuStructureTests: XCTestCase {
    private func menuBar() -> NSMenu {
        _ = NSApplication.shared
        return MainMenu(model: EditorModel(), updates: UpdateController()).menu
    }

    private func items(_ menu: NSMenu, path: String = "") -> [(path: String, item: NSMenuItem)] {
        menu.items.flatMap { item -> [(path: String, item: NSMenuItem)] in
            if let sub = item.submenu, sub !== NSApp.servicesMenu { return items(sub, path: path + item.title + " › ") }
            return [(path + item.title, item)]
        }
    }

    func testNoTwoCommandsShareAShortcut() {
        var seen: [String: String] = [:]
        for (path, item) in items(menuBar()) where !item.keyEquivalent.isEmpty && !item.isHidden {
            let modifiers = item.keyEquivalentModifierMask.intersection([.command, .option, .control, .shift])
            let key = "\(modifiers.rawValue)|\(item.keyEquivalent)"
            XCTAssertNil(seen[key], "\(path) has the shortcut of \(seen[key] ?? "")")
            seen[key] = path
        }
    }

    func testNoMenuListsATitleTwice() {
        func check(_ menu: NSMenu) {
            let titles = menu.items.filter { !$0.isSeparatorItem && !$0.isHidden && !$0.title.isEmpty }.map(\.title)
            XCTAssertEqual(titles.count, Set(titles).count, "\(menu.title): \(titles)")
            for item in menu.items { if let sub = item.submenu, sub !== NSApp.servicesMenu { check(sub) } }
        }
        check(menuBar())
    }

    private func titles(_ menu: NSMenu?) -> [String] { menu?.items.filter { !$0.isHidden && !$0.isSeparatorItem }.map(\.title) ?? [] }
    private func menu(_ path: String...) -> NSMenu? { path.reduce(menuBar() as NSMenu?) { menu, title in menu?.items.first { $0.title == title }?.submenu } }

    func testTheMenusFollowTheLabsParts() {
        XCTAssertEqual(titles(menuBar()), ["Qlick Lab", "File", "Edit", "Library", "Develop", "View", "Window", "Help"])
        XCTAssertEqual(titles(menu("File", "New")), ["Archive…", "Box…", "Roll…", "Catalog…"])
        XCTAssertEqual(titles(menu("Develop")).prefix(4), ["Film", "Paper", "Recipe", "Auto"])
        XCTAssertEqual(titles(menu("View")).prefix(3), ["Library", "Lab", "Print"])
        for title in ["Rotate Left", "Rotate Right", "Crop and Straighten", "Spotting", "Dodge & Burn", "Compare", "New Version", "Treat As", "Reset Edits"] {
            XCTAssertTrue(titles(menu("Develop")).contains(title), title)
        }
        XCTAssertTrue(titles(menu("Library", "Filter")).contains("Hide JPEGs with a RAW"))
        XCTAssertEqual(items(menuBar()).filter { $0.item.title.hasPrefix("Support") }.map(\.path), ["Help › Support Qlick Lab…"])
    }

    /// ⌘S exports, as ⇧⌘E still does; ⇧⌘S makes a recipe; Save Preview has no key.
    func testSavingKeys() {
        func paths(_ key: String, _ modifiers: NSEvent.ModifierFlags) -> [String] {
            items(menuBar()).filter { $0.item.keyEquivalent == key && $0.item.keyEquivalentModifierMask == modifiers }.map { NSStringFromSelector($0.item.action!) }
        }
        XCTAssertEqual(paths("s", .command), ["exportPhotograph"])
        XCTAssertEqual(paths("e", [.command, .shift]), ["exportPhotograph"])
        XCTAssertEqual(paths("s", [.command, .shift]), ["newPreset"])
        XCTAssertEqual(items(menuBar()).first { $0.item.title == "Save Preview…" }?.item.keyEquivalent, "")
    }

    /// A command moved to another menu keeps the shortcut the photographer gave it.
    func testMovedCommandsKeepTheirName() {
        let listed = Set(MenuShortcuts.shared.commands(in: menuBar()).map(\.id))
        for (old, new) in MenuShortcuts.moved {
            XCTAssertNotEqual(old, new)
            XCTAssertEqual(old.split(separator: "|").last, new.split(separator: "|").last)
            XCTAssertTrue(listed.contains(new), new)
            XCTAssertFalse(listed.contains(old), old)
        }
    }
}
