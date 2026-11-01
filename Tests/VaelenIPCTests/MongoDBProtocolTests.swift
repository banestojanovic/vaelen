import XCTest
import VaelenCore
import VaelenIPC

final class MongoDBProtocolTests: XCTestCase {
    func testMongoDBMethodsAndStatusRoundTripThroughJSON() throws {
        for method in [CoreMethod.mongoDBInstall, .mongoDBRemove, .mongoDBStart, .mongoDBStop, .mongoDBStatus] {
            let request = IPCRequest(method: method, params: method == .mongoDBInstall || method == .mongoDBRemove ? .phpVersion(.init(version: MongoDBModule.defaultVersion)) : nil)
            XCTAssertEqual(try IPCCodec.decode(IPCRequest.self, from: IPCCodec.encode(request)), request)
        }
        let status = MongoDBStatus(state: .running, health: "healthy", installedVersion: MongoDBModule.defaultVersion, pid: 42, port: MongoDBModule.port, endpoint: "mongodb://127.0.0.1:\(MongoDBModule.port)", dataDirectory: "/tmp/mongodb/data", executablePath: "/tmp/mongodb/bin/mongod")
        let response = IPCResponse(id: UUID(), result: .mongoDBStatus(.init(mongodb: status)))
        XCTAssertEqual(try IPCCodec.decode(IPCResponse.self, from: IPCCodec.encode(response)), response)
    }
}
