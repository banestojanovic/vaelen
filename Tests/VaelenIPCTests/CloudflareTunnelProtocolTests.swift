import Foundation
import XCTest
import VaelenCore
@testable import VaelenIPC

final class CloudflareTunnelProtocolTests: XCTestCase {
    func testCloudflareTunnelStartRequestAndStatusRoundTrip() throws {
        let routeID = RouteID()
        let request = IPCRequest(method: .cloudflareTunnelStart, params: .cloudflareTunnelStart(.init(projectPath: "/project", routeID: routeID, allowedEmails: ["dev@example.com"])))
        let decodedRequest = try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request))
        XCTAssertEqual(decodedRequest.knownMethod?.rawValue, CoreMethod.cloudflareTunnelStart.rawValue)
        XCTAssertEqual(try decodedRequest.params?.decode(CloudflareTunnelStartRequest.self), .init(projectPath: "/project", routeID: routeID, allowedEmails: ["dev@example.com"]))

        let status = CloudflareTunnelStatus(state: .running, projectPath: "/project", originURL: "http://project.test", publicURL: "https://random.trycloudflare.com", allowedEmails: ["dev@example.com"], pid: 42, logPath: "/logs/cloudflare.log")
        let response = IPCResponse(id: request.id, result: .cloudflareTunnelStatus(.init(tunnel: status)))
        let decodedResponse = try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response))
        guard case .cloudflareTunnelStatus(let result) = decodedResponse.result else { return XCTFail("Expected Cloudflare tunnel status result") }
        XCTAssertEqual(result.tunnel, status)
    }
}
