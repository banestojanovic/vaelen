import Foundation
import XCTest
@testable import VaelenCore
@testable import VaelenIPC
@testable import VaelenDaemonSupport

final class ProjectEnvironmentFileIntegrationTests: XCTestCase {
    func testProjectEnvironmentFileInspectAndConfirmedRevisionCheckedSave() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-env-ipc-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = root.appendingPathComponent("shop", isDirectory: true)
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = "# keep comment\nAPP_NAME=Shop\nDB_CONNECTION=mysql\n"
        let example = "# example comment\nAPP_NAME=Example\nDB_CONNECTION=pgsql\n"
        try initial.write(to: projectRoot.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try example.write(to: projectRoot.appendingPathComponent(".env.example"), atomically: true, encoding: .utf8)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("support/state/vaelen.sqlite"))
        let registry = ProjectRegistry(store: store)
        let project = try await registry.link(path: projectRoot, name: "shop")
        let projectID = try XCTUnwrap(project.id?.rawValue.uuidString)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry)

        let inspected = try await request(dispatcher, projectID: projectID, root: projectRoot)
        XCTAssertEqual(inspected.fileSnapshot.contents, initial)
        XCTAssertEqual(inspected.fileSnapshot.exampleContents, example)

        let edited = "# keep comment\nAPP_NAME=Shop\nDB_CONNECTION=pgsql\n"
        let unconfirmed = await rawRequest(dispatcher, projectID: projectID, root: projectRoot, contents: edited, confirmed: false, revision: inspected.fileSnapshot.revision)
        XCTAssertEqual(unconfirmed.error?.message, ProjectEnvironmentFileError.confirmationRequired.localizedDescription)
        let stale = await rawRequest(dispatcher, projectID: projectID, root: projectRoot, contents: edited, confirmed: true, revision: "stale")
        XCTAssertEqual(stale.error?.message, ProjectEnvironmentFileError.changed.localizedDescription)
        XCTAssertEqual(try String(contentsOf: projectRoot.appendingPathComponent(".env"), encoding: .utf8), initial)

        let saved = try await request(dispatcher, projectID: projectID, root: projectRoot, contents: edited, confirmed: true, revision: inspected.fileSnapshot.revision)
        XCTAssertEqual(saved.fileSnapshot.contents, edited)
        XCTAssertEqual(saved.fileSnapshot.exampleContents, example)
        XCTAssertEqual(try String(contentsOf: projectRoot.appendingPathComponent(".env"), encoding: .utf8), edited)
    }

    private func request(_ dispatcher: CoreRequestDispatcher, projectID: String, root: URL, contents: String? = nil, confirmed: Bool = false, revision: String? = nil) async throws -> ProjectEnvironmentFileResult {
        let response = await rawRequest(dispatcher, projectID: projectID, root: root, contents: contents, confirmed: confirmed, revision: revision)
        guard case .projectEnvironmentFile(let result)? = response.result else {
            throw NSError(domain: "ProjectEnvironmentFileIntegrationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: response.error?.message ?? "Core returned no project environment file."])
        }
        return result
    }

    private func rawRequest(_ dispatcher: CoreRequestDispatcher, projectID: String, root: URL, contents: String? = nil, confirmed: Bool = false, revision: String? = nil) async -> IPCResponse {
        let fileAction: ProjectEnvironmentFileAction = contents == nil ? .inspect : .save
        let params = ProjectEnvironmentFileRequest(selector: projectID, workingDirectory: root.path, fileAction: fileAction, contents: contents, confirmed: confirmed, expectedRevision: revision)
        let request = IPCRequest(method: .projectEnvironmentFile, params: .projectEnvironmentFile(params))
        return await dispatcher.dispatch(request, handshaken: true).response
    }
}
