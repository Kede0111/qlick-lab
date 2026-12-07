import XCTest
@testable import QlickLab

/// On a share, proxies are made ahead only near the open photograph, and an import's photographs still waiting for
/// their Auto white balance are kept on the Mac until each has it.
final class ProxyWindowTests: XCTestCase {
    private func photos(_ count: Int) -> [URL] {
        (1...count).map { URL(fileURLWithPath: String(format: "/Volumes/NAS/Card/L%04d.DNG", $0), isDirectory: false) }
    }

    func testOnlyThePhotographsNearTheOpenOneAreNear() {
        let all = photos(3500)
        let near = ProxyMaker.near(all, centre: all[1000], onScreen: [], window: 10)
        XCTAssertEqual(near.count, 21, "ten on each side and the open one")
        XCTAssertTrue(near.contains(all[990]) && near.contains(all[1010]))
        XCTAssertFalse(near.contains(all[989]) || near.contains(all[1011]))

        let atStart = ProxyMaker.near(all, centre: all[0], onScreen: [], window: 10)
        XCTAssertEqual(atStart.count, 11, "none before the first")

        let shown = ProxyMaker.near(all, centre: all[1000], onScreen: [all[2000], all[2001]], window: 10)
        XCTAssertTrue(shown.contains(all[2000]) && shown.contains(all[2001]), "those on screen too")

        let nothingOpen = ProxyMaker.near(all, centre: nil, onScreen: [], window: 10)
        XCTAssertEqual(nothingOpen, Set(all.prefix(11)), "nothing open nor shown: the first ones")
    }

    func testThoseFarFromTheOpenPhotographWait() {
        let all = photos(100)
        let near = Set(all[40...60])
        let (now, later) = ProxyMaker.split(all, near: near, room: .max)
        XCTAssertEqual(now, Array(all[40...60]))
        XCTAssertEqual(later.count, 79)

        let (roomy, _) = ProxyMaker.split(all, near: near, room: 5)
        XCTAssertEqual(roomy.count, 5, "no more than the cache keeps")

        let (local, none) = ProxyMaker.split(all, near: nil, room: .max)
        XCTAssertEqual(local, all, "on the Mac's own disks, the whole folder as before")
        XCTAssertTrue(none.isEmpty)

        let mixed = ProxyMaker.split(all, near: near, room: .max, shared: Set(all.prefix(10)))
        XCTAssertEqual(mixed.later, Array(all.prefix(10)), "only the photographs on a share wait")
        XCTAssertEqual(mixed.now.count, 90)
    }

    func testPhotographsWaitingForTheirBalanceAreKeptAcrossALaunch() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("qlick-balance-\(UUID().uuidString)", isDirectory: true)
        let saved = PendingBalance.file
        PendingBalance.file = folder.appendingPathComponent("Pending Balance.json", isDirectory: false)
        defer {
            PendingBalance.settle()
            PendingBalance.file = saved
            PendingBalance.reset()
            try? FileManager.default.removeItem(at: folder)
        }
        PendingBalance.reset()
        let all = photos(4)
        XCTAssertTrue(PendingBalance.isEmpty)
        PendingBalance.add(Array(all.prefix(3)))
        PendingBalance.settle()

        // A new launch reads them back.
        PendingBalance.reset()
        XCTAssertTrue(PendingBalance.contains(all[0]))
        XCTAssertFalse(PendingBalance.contains(all[3]))
        XCTAssertEqual(PendingBalance.among(all.reversed()), [all[2], all[1], all[0]], "in the order asked")

        // Each balanced once: gone from the list, and the file with the last one.
        PendingBalance.remove([all[1]])
        PendingBalance.settle(); PendingBalance.reset()
        XCTAssertEqual(PendingBalance.among(all), [all[0], all[2]])
        PendingBalance.remove([all[0], all[2]])
        PendingBalance.settle()
        XCTAssertFalse(FileManager.default.fileExists(atPath: PendingBalance.file.path))
        PendingBalance.reset()
        XCTAssertTrue(PendingBalance.isEmpty)
    }
}
