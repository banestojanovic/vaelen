import XCTest
import VaelenDaemonSupport

final class CompiledAdvisoriesTests: XCTestCase {
    func testParseCargoAuditFindings() {
        let json = """
        {"vulnerabilities":{"found":true,"count":1,"list":[{"advisory":{"id":"RUSTSEC-2024-0421","package":"idna","title":"`idna` accepts Punycode labels"},"package":{"name":"idna","version":"0.5.0"},"versions":{"patched":[">=1.0.0"],"unaffected":[]}}]}}
        """
        let findings = CompiledAdvisories.parseCargoAuditJSON(Data(json.utf8))
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings.first?.packageName, "idna")
        XCTAssertEqual(findings.first?.affectedVersion, "0.5.0")
        XCTAssertEqual(findings.first?.fixedVersions, ["1.0.0"])
        XCTAssertEqual(findings.first?.advisoryID, "RUSTSEC-2024-0421")
        XCTAssertTrue(findings.first?.title.contains("Punycode") ?? false)
    }

    func testParseCargoAuditEmptyAndGarbage() {
        XCTAssertTrue(CompiledAdvisories.parseCargoAuditJSON(Data("{}".utf8)).isEmpty)
        XCTAssertTrue(CompiledAdvisories.parseCargoAuditJSON(Data("not json".utf8)).isEmpty)
    }

    func testParseGovulncheckFindings() {
        let stream = """
        {"config":{"protocol_version":"v1.0.0"}}
        {"osv":{"id":"GO-2022-1059","summary":"Denial of service via crafted Accept-Language header in golang.org/x/text","affected":[{"package":{"name":"golang.org/x/text","ecosystem":"Go"},"ranges":[{"type":"SEMVER","events":[{"introduced":"0"},{"fixed":"0.3.8"}]}]}]}}
        {"osv":{"id":"GO-2021-0113","summary":"Out-of-bounds read in golang.org/x/text/language","affected":[{"package":{"name":"golang.org/x/text","ecosystem":"Go"},"ranges":[{"type":"SEMVER","events":[{"introduced":"0"},{"fixed":"0.3.7"}]}]}]}}
        {"finding":{"osv":"GO-2022-1059","fixed_version":"v0.3.8","trace":[{"module":"golang.org/x/text","version":"v0.3.7"}]}}
        {"finding":{"osv":"GO-2022-1059","fixed_version":"v0.3.8","trace":[{"module":"golang.org/x/text","version":"v0.3.7"}]}}
        """
        let findings = CompiledAdvisories.parseGovulncheckJSON(Data(stream.utf8))
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings.first?.packageName, "golang.org/x/text")
        XCTAssertEqual(findings.first?.affectedVersion, "v0.3.7")
        XCTAssertEqual(findings.first?.fixedVersions, ["v0.3.8"])
        XCTAssertEqual(findings.first?.advisoryID, "GO-2022-1059")
        XCTAssertTrue(findings.first?.title.contains("Accept-Language") ?? false)
    }

    func testParseGovulncheckPrettyPrintedStream() {
        let stream = """
        {
          "osv": {
            "id": "GO-2026-5970",
            "summary": "Infinite loop on invalid input in golang.org/x/text"
          }
        }
        {
          "finding": {
            "osv": "GO-2026-5970",
            "fixed_version": "v0.39.0",
            "trace": [{"module": "golang.org/x/text", "version": "v0.3.7"}]
          }
        }
        """
        let findings = CompiledAdvisories.parseGovulncheckJSON(Data(stream.utf8))
        XCTAssertEqual(findings.count, 1)
        XCTAssertEqual(findings.first?.fixedVersions, ["v0.39.0"])
    }

    func testParseGovulncheckNoFindings() {
        XCTAssertTrue(CompiledAdvisories.parseGovulncheckJSON(Data("{\"config\":{}}".utf8)).isEmpty)
        XCTAssertTrue(CompiledAdvisories.parseGovulncheckJSON(Data()).isEmpty)
    }
}
