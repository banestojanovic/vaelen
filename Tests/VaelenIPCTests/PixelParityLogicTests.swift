import XCTest
@testable import VaelenIPC

final class PixelParityLogicTests: XCTestCase {
    private func project(_ path: String) -> ProjectWire {
        ProjectWire(id: nil, name: path, path: path, registration: "linked", availability: "available")
    }

    func testRecencySortPlacesMostRecentlyOpenedFirst() {
        let projects = [project("/a"), project("/b"), project("/c")]
        let sorted = ProjectWire.sortedByRecency(projects, lastOpened: ["/b": 300, "/a": 100])
        XCTAssertEqual(sorted.map(\.path), ["/b", "/a", "/c"])
    }

    func testRecencySortKeepsOriginalOrderWithoutTimestamps() {
        let projects = [project("/a"), project("/b"), project("/c")]
        let sorted = ProjectWire.sortedByRecency(projects, lastOpened: [:])
        XCTAssertEqual(sorted.map(\.path), ["/a", "/b", "/c"])
    }

    func testRecencySortIgnoresUnknownPathsAndEqualTimesStayStable() {
        let projects = [project("/a"), project("/b"), project("/c")]
        let sorted = ProjectWire.sortedByRecency(projects, lastOpened: ["/missing": 999, "/c": 50, "/a": 50])
        XCTAssertEqual(sorted.map(\.path), ["/a", "/c", "/b"])
    }

    func testRestartCoreAndStartingRowsSurfaceWiring() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let modelSource = try String(contentsOf: root.appendingPathComponent("App/Vaelen/Vaelen/AppModel.swift"), encoding: .utf8)
            + (try String(contentsOf: root.appendingPathComponent("App/Vaelen/Vaelen/AppModel+ProjectActions.swift"), encoding: .utf8))
        let popoverSource = try String(contentsOf: root.appendingPathComponent("App/Vaelen/Vaelen/PopoverViews.swift"), encoding: .utf8)
        let servicesSource = try String(contentsOf: root.appendingPathComponent("App/Vaelen/Vaelen/ServicesViews.swift"), encoding: .utf8)
        XCTAssertTrue(modelSource.contains("try await CoreProcessManager.shared.restart()"))
        XCTAssertTrue(modelSource.contains("guard !isSettingsFixture else { return }"))
        XCTAssertTrue(modelSource.contains("opened[path] = Date().timeIntervalSinceReferenceDate"))
        XCTAssertTrue(popoverSource.contains("Button(\"Restart Core\")"))
        XCTAssertTrue(popoverSource.contains("Button(\"View Core Log\") { openWindow(id: \"service-logs\") }"))
        XCTAssertTrue(servicesSource.contains("title: \"Web server\", version: nil, state: \"Starting\""))
        XCTAssertTrue(servicesSource.contains("title: \"DNS\", version: nil, state: \"Starting\""))
        XCTAssertTrue(servicesSource.contains("title: \"MySQL\", version: nil, state: \"Waiting\""))
        XCTAssertTrue(servicesSource.contains("model.popoverServiceInstanceInventory?.entries.first(where: { $0.instance.kind == .postgresql })"))
    }
}
