import XCTest
import VaelenCore
import VaelenIPC

final class TypesenseProtocolTests: XCTestCase {
    func testTypesenseMethodsAndAPIKeyStatusRoundTripThroughJSON() throws {
        for method in [CoreMethod.typesenseInstall, .typesenseRemove, .typesenseStart, .typesenseStop, .typesenseStatus] {
            let request = IPCRequest(method: method, params: method == .typesenseInstall || method == .typesenseRemove ? .phpVersion(.init(version: TypesenseModule.defaultVersion)) : nil)
            XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)), request)
        }
        let status = TypesenseStatus(state: .running, health: "healthy", installedVersion: TypesenseModule.defaultVersion, pid: 42, port: 8108, endpoint: "http://127.0.0.1:8108", dataDirectory: "/tmp/typesense/data", executablePath: "/tmp/typesense/typesense-server", apiKey: "fixture-secret")
        let response = IPCResponse(id: UUID(), result: .typesenseStatus(.init(typesense: status)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }
}
