import XCTest
@testable import VaelenCore

final class PHPRouteSocketReresolverTests: XCTestCase {
    private func socket(_ version: String) -> String { "/Vaelen/runtime/sockets/php/php-\(version).sock" }

    private func intent(hostname: String, version: String, projectID: UUID? = nil) -> RouteIntent {
        RouteIntent(route: Route(hostname: hostname, target: .fastCGI(socketPath: socket(version), documentRoot: "/tmp/\(hostname)/public"), tls: .local), projectID: projectID, projectPath: "/tmp/\(hostname)")
    }

    func testStaleVersionSocketReresolvesToEffectiveVersion() {
        let pinnedID = UUID()
        let staleInherited = intent(hostname: "callthewaiter.test", version: "8.4.27")
        let stalePinned = intent(hostname: "pinned.test", version: "8.4.27", projectID: pinnedID)
        let staleOverrideMissing = intent(hostname: "fallback.test", version: "8.4.27", projectID: UUID())
        let result = PHPRouteSocketReresolver.reresolve(
            intents: [staleInherited, stalePinned, staleOverrideMissing],
            installedVersions: ["8.4.24", "8.5.9"],
            defaultVersion: "8.4.24",
            overrideVersion: { intent in
                if intent.route.id == stalePinned.route.id { return "8.5.9" }
                if intent.route.id == staleOverrideMissing.route.id { return "8.3.30" }
                return nil
            },
            socketPath: { version in "/Vaelen/runtime/sockets/php/php-\(version).sock" }
        )
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertEqual(result.intents.map(\.route.target), [
            .fastCGI(socketPath: socket("8.4.24"), documentRoot: "/tmp/callthewaiter.test/public"),
            .fastCGI(socketPath: socket("8.5.9"), documentRoot: "/tmp/pinned.test/public"),
            .fastCGI(socketPath: socket("8.4.24"), documentRoot: "/tmp/fallback.test/public"),
        ])
        XCTAssertEqual(result.intents[1].projectID, pinnedID)
    }

    func testNoInstalledPHPReportsIssueAndKeepsSocketUnchanged() {
        let stale = intent(hostname: "orphan.test", version: "8.4.27")
        let result = PHPRouteSocketReresolver.reresolve(
            intents: [stale],
            installedVersions: [],
            defaultVersion: nil,
            overrideVersion: { _ in nil },
            socketPath: { version in "/Vaelen/runtime/sockets/php/php-\(version).sock" }
        )
        XCTAssertEqual(result.intents, [stale])
        XCTAssertEqual(result.issues.count, 1)
        XCTAssertEqual(result.issues.first?.hostname, "orphan.test")
        XCTAssertTrue(result.issues.first?.message.contains("8.4.27") == true)
    }

    func testNonRetargetableRoutesAreLeftUnchanged() {
        let current = intent(hostname: "current.test", version: "8.4.24")
        let external = RouteIntent(route: Route(hostname: "external.test", target: .fastCGI(socketPath: "/fixture/php.sock", documentRoot: "/tmp/external/public"), tls: .disabled))
        let http = RouteIntent(route: Route(hostname: "compiled.test", target: .http(host: "127.0.0.1", port: 55312), tls: .local))
        let result = PHPRouteSocketReresolver.reresolve(
            intents: [current, external, http],
            installedVersions: ["8.4.24"],
            defaultVersion: "8.4.24",
            overrideVersion: { _ in nil },
            socketPath: { version in "/Vaelen/runtime/sockets/php/php-\(version).sock" }
        )
        XCTAssertEqual(result.intents, [current, external, http])
        XCTAssertTrue(result.issues.isEmpty)
        XCTAssertNil(PHPRouteSocketReresolver.phpVersion(inSocketPath: "/fixture/php.sock"))
        XCTAssertEqual(PHPRouteSocketReresolver.phpVersion(inSocketPath: socket("8.4.27")), "8.4.27")
    }
}
