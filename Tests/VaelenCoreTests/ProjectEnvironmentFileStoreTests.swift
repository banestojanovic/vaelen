import XCTest
@testable import VaelenCore

final class ProjectEnvironmentFileStoreTests: XCTestCase {
    func testInspectPreservesRawContentAndReadsExampleWithoutReformatting() throws {
        let fixture = try makeProject()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = ProjectEnvironmentFileStore()

        let snapshot = try store.inspect(projectRoot: fixture.root, projectName: "shop")

        XCTAssertEqual(snapshot.contents, fixture.contents)
        XCTAssertEqual(snapshot.exampleContents, fixture.example)
        XCTAssertFalse(snapshot.revision.isEmpty)
    }

    func testSaveRequiresConfirmationAndCurrentRevisionAndPreservesEditedLineOrder() throws {
        let fixture = try makeProject()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let store = ProjectEnvironmentFileStore()
        let snapshot = try store.inspect(projectRoot: fixture.root, projectName: "shop")
        let edited = "# keep this note\nAPP_NAME=Shop\nDB_CONNECTION=pgsql\n"

        XCTAssertThrowsError(try store.save(projectRoot: fixture.root, projectName: "shop", contents: edited, expectedRevision: snapshot.revision, confirmed: false))
        XCTAssertThrowsError(try store.save(projectRoot: fixture.root, projectName: "shop", contents: edited, expectedRevision: "stale", confirmed: true))

        let saved = try store.save(projectRoot: fixture.root, projectName: "shop", contents: edited, expectedRevision: snapshot.revision, confirmed: true)

        XCTAssertEqual(saved.contents, edited)
        XCTAssertEqual(try String(contentsOf: fixture.root.appendingPathComponent(".env"), encoding: .utf8), edited)
    }

    func testSavePreservesRestrictivePermissionsAndRemovesTemporaryFile() throws {
        let fixture = try makeProject()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let file = fixture.root.appendingPathComponent(".env")
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        let store = ProjectEnvironmentFileStore()
        let snapshot = try store.inspect(projectRoot: fixture.root, projectName: "shop")
        let edited = "APP_NAME=Secret\n"

        _ = try store.save(projectRoot: fixture.root, projectName: "shop", contents: edited, expectedRevision: snapshot.revision, confirmed: true)

        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), edited)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).filter { $0.hasPrefix(".env.vaelen-") }
        XCTAssertTrue(leftovers.isEmpty)
    }

    func testInspectRejectsAnEnvSymlink() throws {
        let fixture = try makeProject()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let file = fixture.root.appendingPathComponent(".env")
        try FileManager.default.removeItem(at: file)
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: fixture.root.appendingPathComponent("outside.env"))
        try fixture.contents.write(to: fixture.root.appendingPathComponent("outside.env"), atomically: true, encoding: .utf8)

        XCTAssertThrowsError(try ProjectEnvironmentFileStore().inspect(projectRoot: fixture.root, projectName: "shop"))
    }

    private func makeProject() throws -> (root: URL, contents: String, example: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-env-editor-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let contents = "# keep this note\nAPP_NAME=Shop\nDB_CONNECTION=mysql\n"
        let example = "# example comment\nAPP_NAME=Example\nDB_CONNECTION=pgsql\n"
        try contents.write(to: root.appendingPathComponent(".env"), atomically: true, encoding: .utf8)
        try example.write(to: root.appendingPathComponent(".env.example"), atomically: true, encoding: .utf8)
        return (root, contents, example)
    }
}
