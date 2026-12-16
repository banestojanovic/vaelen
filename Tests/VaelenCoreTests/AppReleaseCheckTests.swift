import Foundation
import XCTest
@testable import VaelenCore

final class AppReleaseCheckTests: XCTestCase {
    func testOnlyRuntimeTagsYieldNoPublicRelease() throws {
        let releases = try decode("""
        [
          {"tag_name":"php-8.5.13","draft":false,"prerelease":false,"html_url":"https://example.test/php-8.5.13"},
          {"tag_name":"php-8.4.28","draft":false,"prerelease":false,"html_url":"https://example.test/php-8.4.28"}
        ]
        """)
        XCTAssertEqual(AppReleaseCheck.evaluate(releases: releases, currentVersion: "0.0.14-dev"), .noPublicRelease)
    }

    func testDraftsAndPrereleasesAreIgnored() throws {
        let releases = try decode("""
        [
          {"tag_name":"v9.0.0","draft":true,"prerelease":false,"html_url":"https://example.test/v9"},
          {"tag_name":"v8.0.0","draft":false,"prerelease":true,"html_url":"https://example.test/v8"},
          {"tag_name":"v0.1.0","draft":false,"prerelease":false,"html_url":"https://example.test/v0.1.0"}
        ]
        """)
        XCTAssertEqual(
            AppReleaseCheck.evaluate(releases: releases, currentVersion: "0.0.14-dev"),
            .available(version: "0.1.0", url: URL(string: "https://example.test/v0.1.0"))
        )
    }

    func testHighestNumericVersionWins() throws {
        let releases = try decode("""
        [
          {"tag_name":"v0.2.0","draft":false,"prerelease":false},
          {"tag_name":"v0.10.0","draft":false,"prerelease":false},
          {"tag_name":"v0.9.9","draft":false,"prerelease":false}
        ]
        """)
        XCTAssertEqual(
            AppReleaseCheck.evaluate(releases: releases, currentVersion: "0.0.14-dev"),
            .available(version: "0.10.0", url: nil)
        )
    }

    func testDevBuildPredatesSameCoreRelease() throws {
        let releases = try decode("""
        [{"tag_name":"v0.0.14","draft":false,"prerelease":false,"html_url":"https://example.test/v0.0.14"}]
        """)
        XCTAssertEqual(
            AppReleaseCheck.evaluate(releases: releases, currentVersion: "0.0.14-dev"),
            .available(version: "0.0.14", url: URL(string: "https://example.test/v0.0.14"))
        )
        XCTAssertEqual(AppReleaseCheck.evaluate(releases: releases, currentVersion: "0.0.14"), .upToDate)
    }

    func testOlderReleaseIsUpToDate() throws {
        let releases = try decode("""
        [{"tag_name":"v0.0.13","draft":false,"prerelease":false}]
        """)
        XCTAssertEqual(AppReleaseCheck.evaluate(releases: releases, currentVersion: "0.0.14-dev"), .upToDate)
    }

    func testMalformedTagsAreIgnored() throws {
        let releases = try decode("""
        [
          {"tag_name":"v1.0","draft":false,"prerelease":false},
          {"tag_name":"1.0.0","draft":false,"prerelease":false},
          {"tag_name":"v1.0.0-beta","draft":false,"prerelease":false},
          {"tag_name":"release-1.0.0","draft":false,"prerelease":false}
        ]
        """)
        XCTAssertEqual(AppReleaseCheck.evaluate(releases: releases, currentVersion: "0.0.14-dev"), .noPublicRelease)
        XCTAssertEqual(AppReleaseCheck.evaluate(releases: [], currentVersion: "0.0.14-dev"), .noPublicRelease)
    }

    private func decode(_ json: String) throws -> [AppReleaseCheck.Release] {
        try JSONDecoder().decode([AppReleaseCheck.Release].self, from: Data(json.utf8))
    }
}
