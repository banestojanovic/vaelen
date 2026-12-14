import Darwin
import Foundation
import XCTest
@testable import VaelenCore
@testable import VaelenIPC
@testable import VaelenDaemonSupport

final class ProjectDatabaseIntegrationTests: XCTestCase {
    func testProjectDatabaseInspectsCreatesListsCopiesAndSwitchesAgainstExactPrivateMySQL() async throws {
        let installedLayout = VaelenFilesystemLayout()
        let packageURL = installedLayout.mysqlPackagesDirectoryURL.appendingPathComponent("8.4.11/.vaelen-package.json")
        guard FileManager.default.fileExists(atPath: packageURL.path) else { throw XCTSkip("verified MySQL package is unavailable") }
        let package = try JSONDecoder().decode(MySQLPackage.self, from: Data(contentsOf: packageURL))
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-database-ipc-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = root.appendingPathComponent("shop", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support.appendingPathComponent("state", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let port = try availablePort()
        let layout = VaelenFilesystemLayout(rootURL: support)
        let mysql = MySQLModule(layout: layout, port: port, instanceName: "default", tcpEnabled: true, packageOverride: package)
        defer { if mysql.status().pid != nil { _ = try? mysql.stop() } }
        try mysql.initialize()
        try mysql.start()
        try mysql.createProjectDatabase(named: "shop")
        try mysql.createProjectDatabase(named: "shop_next")

        try Data("{\"name\":\"shop\",\"require\":{\"laravel/framework\":\"^12.0\"}}".utf8).write(to: projectRoot.appendingPathComponent("composer.json"))
        try Data().write(to: projectRoot.appendingPathComponent("artisan"))
        try Data("DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=\(port)\nDB_DATABASE=shop\nDB_USERNAME=root\nDB_PASSWORD=fixture-password\n".utf8).write(to: projectRoot.appendingPathComponent(".env"))

        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let registry = ProjectRegistry(store: store)
        let project = try await registry.link(path: projectRoot, name: "shop")
        let projectID = try XCTUnwrap(project.id?.rawValue.uuidString)
        let dispatcher = try CoreRequestDispatcher(
            runtime: CoreRuntime(version: "test", pid: Int32(getpid())),
            registry: registry,
            mysql: mysql,
            serviceInstances: ServiceInstanceRepository(store: store)
        )

        let inspected = try await Self.request(dispatcher, projectID: projectID, root: projectRoot, action: .inspect)
        XCTAssertEqual(inspected.snapshot.environment.database, "shop")
        XCTAssertEqual(inspected.snapshot.serviceHealth, "healthy")
        XCTAssertEqual(inspected.snapshot.serviceInstanceName, "default")
        XCTAssertTrue(inspected.snapshot.availableDatabases?.contains("shop") == true)
        XCTAssertNil(inspected.snapshot.unavailableReason)
        XCTAssertNil(inspected.connectionURL)

        let refused = await Self.rawRequest(dispatcher, projectID: projectID, root: projectRoot, action: .create, databaseName: "shop_new", confirmed: false)
        XCTAssertEqual(refused.error?.code, .invalidRequest)
        XCTAssertFalse(try mysql.databaseNamesForProject().contains("shop_new"))

        let created = try await Self.request(dispatcher, projectID: projectID, root: projectRoot, action: .create, databaseName: "shop_new", confirmed: true)
        XCTAssertTrue(created.snapshot.availableDatabases?.contains("shop_new") == true)

        let copied = try await Self.request(dispatcher, projectID: projectID, root: projectRoot, action: .copyConnection)
        XCTAssertTrue(copied.connectionURL?.contains("fixture-password") == true)
        XCTAssertNil(copied.snapshot.environment.unavailableReason)

        let revision = try XCTUnwrap(inspected.snapshot.environment.revision)
        let switched = try await Self.request(dispatcher, projectID: projectID, root: projectRoot, action: .switchDatabase, databaseName: "shop_next", confirmed: true, expectedRevision: revision)
        XCTAssertEqual(switched.snapshot.environment.database, "shop_next")
        XCTAssertEqual(try String(contentsOf: projectRoot.appendingPathComponent(".env"), encoding: .utf8).components(separatedBy: "DB_DATABASE=").last?.components(separatedBy: "\n").first, "shop_next")

        let stale = await Self.rawRequest(dispatcher, projectID: projectID, root: projectRoot, action: .switchDatabase, databaseName: "shop", confirmed: true, expectedRevision: revision)
        XCTAssertEqual(stale.error?.message, ProjectDatabaseEnvironmentError.changedSinceInspection.localizedDescription)
    }

    private static func request(_ dispatcher: CoreRequestDispatcher, projectID: String, root: URL, action: ProjectDatabaseAction, databaseName: String? = nil, confirmed: Bool = false, expectedRevision: String? = nil) async throws -> ProjectDatabaseResult {
        let response = await rawRequest(dispatcher, projectID: projectID, root: root, action: action, databaseName: databaseName, confirmed: confirmed, expectedRevision: expectedRevision)
        guard case .projectDatabase(let result)? = response.result else {
            throw NSError(domain: "ProjectDatabaseIntegrationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: response.error?.message ?? "Core returned no project database result."])
        }
        return result
    }

    private static func rawRequest(_ dispatcher: CoreRequestDispatcher, projectID: String, root: URL, action: ProjectDatabaseAction, databaseName: String? = nil, confirmed: Bool = false, expectedRevision: String? = nil) async -> IPCResponse {
        let request = IPCRequest(method: .projectDatabase, params: .projectDatabase(.init(selector: projectID, workingDirectory: root.path, action: action, databaseName: databaseName, confirmed: confirmed, expectedRevision: expectedRevision)))
        return await dispatcher.dispatch(request, handshaken: true).response
    }

    private func availablePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "ProjectDatabaseIntegrationTests", code: 2) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw NSError(domain: "ProjectDatabaseIntegrationTests", code: 3) }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        guard result == 0 else { throw NSError(domain: "ProjectDatabaseIntegrationTests", code: 4) }
        return Int(UInt16(bigEndian: actual.sin_port))
    }
}
