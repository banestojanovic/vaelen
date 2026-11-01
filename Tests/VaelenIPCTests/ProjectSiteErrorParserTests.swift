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

    func testIgnoresErrorsWithoutRequestHostOrMessage() {
        let log = #"{"level":"error","logger":"http.log.error","msg":"unscoped"}"# + "\n"
            + #"{"level":"error","logger":"http.log.error","msg":"no host","request":{}}"# + "\n"
            + #"{"level":"error","logger":"http.log.error","request":{"host":"app.test"}}"#

        XCTAssertTrue(ProjectSiteErrorParser.parse(log, matchingHosts: ["app.test"]).isEmpty)
    }
}
