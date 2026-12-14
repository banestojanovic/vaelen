import XCTest
@testable import VaelenCore

final class PopoverPresentationTests: XCTestCase {
    func testConnectingAlwaysShowsStartingState() {
        XCTAssertEqual(PopoverCard.resolve(core: .connecting), .starting)
        XCTAssertEqual(PopoverCard.resolve(core: .connecting, projectCount: 0), .starting)
        XCTAssertEqual(PopoverCard.resolve(core: .connecting, projectCount: 2), .starting)
    }

    func testUnavailableAndIncompatibleRouteToTheirNotices() {
        XCTAssertEqual(PopoverCard.resolve(core: .unavailable), .coreUnavailable)
        XCTAssertEqual(PopoverCard.resolve(core: .incompatible), .coreIncompatible)
    }

    func testRunningRoutesEmptySitesAndSelectedTabs() {
        XCTAssertEqual(PopoverCard.resolve(core: .running, projectCount: 0, tab: .services), .firstRun)
        XCTAssertEqual(PopoverCard.resolve(core: .running, projectCount: 1, tab: .sites), .sites)
        XCTAssertEqual(PopoverCard.resolve(core: .running, projectCount: 1, tab: .services), .services)
        XCTAssertEqual(PopoverCard.resolve(core: .running, projectCount: 1, tab: .runtimes), .runtimes)
    }

    func testFooterTextMapsCoreAndReadinessStates() {
        XCTAssertEqual(PopoverFooterStatus.title(core: .connecting, readiness: .checking), "Starting services")
        XCTAssertEqual(PopoverFooterStatus.title(core: .unavailable, readiness: .unavailable), "Vaelen Core is not running")
        XCTAssertEqual(PopoverFooterStatus.title(core: .incompatible, readiness: .attention), "Vaelen Core needs attention")
        XCTAssertEqual(PopoverFooterStatus.title(core: .running, readiness: .checking), "Starting services")
        XCTAssertEqual(PopoverFooterStatus.title(core: .running, readiness: .ready), "Services running")
        XCTAssertEqual(PopoverFooterStatus.title(core: .running, readiness: .attention), "Service needs attention")
        XCTAssertEqual(PopoverFooterStatus.title(core: .running, readiness: .unavailable), "Service status unavailable")
    }
}
