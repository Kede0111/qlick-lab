import Foundation
import XCTest
@testable import QlickLab

final class ParallelLooksTests: XCTestCase {
    private final class Gauge: @unchecked Sendable {
        let lock = NSLock()
        var now = 0, most = 0, onMain = false
        func enter() { lock.withLock { now += 1; most = max(most, now); if Thread.isMainThread { onMain = true } } }
        func leave() { lock.withLock { now -= 1 } }
    }

    /// The answers keep the items' order; never more than `width` looks at once, none on the main thread.
    @MainActor func testLooksAFewAtATimeInOrderOffTheMainThread() async {
        let gauge = Gauge()
        let items = Array(0..<40)
        let doubled = await ParallelLooks.map(items, width: 4) { item -> Int in
            gauge.enter(); defer { gauge.leave() }
            Thread.sleep(forTimeInterval: 0.005)
            return item * 2
        }
        XCTAssertEqual(doubled, items.map { $0 * 2 })
        XCTAssertLessThanOrEqual(gauge.most, 4)
        XCTAssertGreaterThan(gauge.most, 1)
        XCTAssertFalse(gauge.onMain)
        let even = await ParallelLooks.filter(items) { $0 % 2 == 0 }
        XCTAssertEqual(even, items.filter { $0 % 2 == 0 })
    }

    func testMapNowKeepsTheOrder() {
        let gauge = Gauge()
        let items = Array(0..<25)
        let out = ParallelLooks.mapNow(items, width: 3) { item -> String in
            gauge.enter(); defer { gauge.leave() }
            Thread.sleep(forTimeInterval: 0.002)
            return "\(item)"
        }
        XCTAssertEqual(out, items.map(String.init))
        XCTAssertLessThanOrEqual(gauge.most, 3)
    }
}
