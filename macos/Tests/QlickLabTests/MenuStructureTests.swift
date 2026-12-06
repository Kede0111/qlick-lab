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

    func testCommandsSitWhereTheyreLookedFor() {
        let bar = menuBar()
        func titles(_ name: String) -> [String] { bar.items.first { $0.title == name }?.submenu?.items.map(\.title) ?? [] }
        XCTAssertTrue(titles("View").contains("Show Originals"))
        XCTAssertTrue(titles("View").contains("Hide JPEGs with a RAW"))
        XCTAssertFalse(titles("Lab").contains("Show Originals"))
        for title in ["Rotate Left", "Rotate Right", "Crop and Straighten", "Reset All Adjustments", "New Version (Virtual Copy)"] {
            XCTAssertTrue(titles("Photo").contains(title), title)
            XCTAssertFalse(titles("View").contains(title), title)
        }
    }

    /// A command moved to another menu keeps the shortcut the photographer gave it.
    func testMovedCommandsKeepTheirName() {
        for (old, new) in MenuShortcuts.moved {
            XCTAssertNotEqual(old, new)
            XCTAssertEqual(old.split(separator: "|").last, new.split(separator: "|").last)
        }
    }
}
