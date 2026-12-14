import XCTest
@testable import VaelenIPC

final class ProjectSiteErrorParserTests: XCTestCase {
    func testReturnsOnlyExactHostMatchedErrorRecordsInLogOrder() {
        let log = #"{"ts":1,"level":"error","logger":"http.log.error","msg":"first","request":{"host":"app.test"}}"# + "\n"
            + #"{"ts":2,"level":"info","msg":"ignored","request":{"host":"app.test"}}"# + "\n"
            + #"{"ts":3,"level":"error","msg":"other project","request":{"host":"other.test"}}"# + "\n"
            + #"{"ts":4,"level":"error","logger":"http.log.error","msg":"latest","request":{"host":"APP.TEST"}}"#

        let errors = ProjectSiteErrorParser.parse(log, matchingHosts: ["app.test"])

        XCTAssertEqual(errors, [
            ProjectSiteError(host: "app.test", timestamp: "1970-01-01T00:00:01Z", message: "first"),
            ProjectSiteError(host: "APP.TEST", timestamp: "1970-01-01T00:00:04Z", message: "latest")
        ])
    }

    func testParseLaravelErrorsKeepsErrorEntriesAndStripsContext() {
        let log = "[2026-12-09 18:29:39] local.ERROR: SQLSTATE[HY000] [1049] Unknown database 'vaelen_missing_probe' {\"exception\":\"[object] (QueryException)\"}\n"
            + "[2026-12-09 18:30:00] local.INFO: routine note\n"
            + "[2026-12-09 18:31:00] local.WARNING: just a warning\n"
            + "[2026-12-09 18:32:00] local.CRITICAL: second failure"

        let errors = ProjectSiteErrorParser.parseLaravelErrors(log, host: "app.test")

        XCTAssertEqual(errors, [
            ProjectSiteError(host: "app.test", timestamp: "2026-12-09 18:29:39", message: "SQLSTATE[HY000] [1049] Unknown database 'vaelen_missing_probe'", source: "Laravel log"),
            ProjectSiteError(host: "app.test", timestamp: "2026-12-09 18:32:00", message: "second failure", source: "Laravel log")
        ])
    }

    func testMostRecentComparesLaravelAndCaddyTimestamps() {
        let laravel = ProjectSiteError(host: "app.test", timestamp: "2030-01-01 00:00:00", message: "laravel", source: "Laravel log")
        let caddy = ProjectSiteError(host: "app.test", timestamp: "2026-01-01T00:00:00Z", message: "caddy")
        XCTAssertEqual(ProjectSiteErrorParser.mostRecent([caddy, laravel]), laravel)
        let futureCaddy = ProjectSiteError(host: "app.test", timestamp: "2031-01-01T00:00:00Z", message: "future caddy")
        XCTAssertEqual(ProjectSiteErrorParser.mostRecent([laravel, futureCaddy]), futureCaddy)
        XCTAssertNil(ProjectSiteErrorParser.mostRecent([]))
    }

    func testIgnoresErrorsWithoutRequestHostOrMessage() {
        let log = #"{"level":"error","logger":"http.log.error","msg":"unscoped"}"# + "\n"
            + #"{"level":"error","logger":"http.log.error","msg":"no host","request":{}}"# + "\n"
            + #"{"level":"error","logger":"http.log.error","request":{"host":"app.test"}}"#

        XCTAssertTrue(ProjectSiteErrorParser.parse(log, matchingHosts: ["app.test"]).isEmpty)
    }
}
