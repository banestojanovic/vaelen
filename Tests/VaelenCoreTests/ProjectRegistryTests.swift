import Foundation
import XCTest
@testable import VaelenCore

final class ProjectRegistryTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testCanonicalPathExpandsAndResolvesExistingSymlinkWithoutLowercasing() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("MixedName")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let link = root.appendingPathComponent("alias")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: project)

        let service = CanonicalPathService()
        XCTAssertEqual(service.canonicalize(link).string, service.canonicalize(project).string)
        XCTAssertTrue(service.canonicalize(project).string.contains("MixedName"))
        XCTAssertEqual(service.availability(of: service.canonicalize(project)), .available)
    }

    func testRegistryPersistsLinksAndParkedPathsAndIsIdempotent() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("app")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("state"))
        let first = ProjectRegistry(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let linked = try await first.linkWithCreation(path: project)
        XCTAssertTrue(linked.created)
        let repeatedLink = try await first.linkWithCreation(path: project)
        XCTAssertFalse(repeatedLink.created)
        let parked = try await first.parkWithCreation(path: root)
        XCTAssertTrue(parked.created)
        let repeatedPark = try await first.parkWithCreation(path: root)
        XCTAssertFalse(repeatedPark.created)
        let linkedProjects = try await first.linkedProjects()
        let parkedPaths = try await first.parkedPaths()
        XCTAssertEqual(linkedProjects.count, 1)
        XCTAssertEqual(parkedPaths.count, 1)

        let second = ProjectRegistry(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let restoredProjects = try await second.linkedProjects()
        let restoredPaths = try await second.parkedPaths()
        XCTAssertEqual(restoredProjects.first?.id, linked.project.id)
        XCTAssertEqual(restoredPaths.count, 1)
    }

    func testProjectsListPreservesCompiledSiteKind() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("rustapp")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
        try Data("[package]\nname = \"rustapp\"\nversion = \"0.1.0\"\n".utf8).write(to: project.appendingPathComponent("Cargo.toml"))
        try Data("fn main() {}\n".utf8).write(to: project.appendingPathComponent("src/main.rs"))
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("state"))
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        _ = try await registry.linkWithCreation(path: project)
        let listed = try await registry.projectsList()
        XCTAssertEqual(listed.first(where: { $0.name == "rustapp" })?.siteKind, .rust)
    }

    func testProjectPHPOverridePersistsAndUnlinkRemovesIntent() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("php-project")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let database = root.appendingPathComponent("db.sqlite")
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: database))
        let linked = try await registry.link(path: project)
        guard let id = linked.id else { return XCTFail("linked project must have an id") }
        try await registry.setPHPOverride("8.3.26", for: id)
        let stored = try await registry.phpOverride(for: id)
        XCTAssertEqual(stored, "8.3.26")
        let reopened = ProjectRegistry(store: try SQLiteStateStore(databaseURL: database))
        let restored = try await reopened.phpOverride(for: id)
        XCTAssertEqual(restored, "8.3.26")
        try await reopened.unlink(path: project)
        let cleared = try await reopened.phpOverride(for: id)
        XCTAssertNil(cleared)
    }

    func testUnlinkReleasesProjectServiceClaimsAndPreservesManualClaimAndInstance() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let projectPath = root.appendingPathComponent("claimed-project")
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("db.sqlite"))
        let registry = ProjectRegistry(store: store)
        guard let projectID = try await registry.link(path: projectPath).id else { return XCTFail("linked project must have an id") }
        let repository = ServiceInstanceRepository(store: store)
        let instanceID = ServiceInstanceID(kind: .mysql, name: try ProjectInstanceName("shared"))
        let record = try ServiceInstanceRecord(id: instanceID, packageIdentifier: "vendor/mysql@x", endpoint: .mysql(port: 3307), dataDirectory: "/data/shared")
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("database"), kind: .mysql, instance: instanceID.name)
        try repository.saveInstance(record)
        try repository.replaceProjectClaims([binding], for: projectID)
        try repository.setManualClaim(for: instanceID, claimed: true)

        try await registry.unlink(path: projectPath)

        XCTAssertTrue(try repository.projectClaims(for: projectID).isEmpty)
        XCTAssertTrue(try repository.isManuallyClaimed(instanceID))
        XCTAssertEqual(try repository.instance(instanceID), record)
    }

    func testRecognizedDiscoveryAndExplicitLinkWins() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        for path in ["alpha/bootstrap", "alpha/config", "alpha/public", "nested/child/wp-admin", "nested/child/wp-includes", ".hidden/bootstrap", ".hidden/config", ".hidden/public"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        for path in ["alpha/artisan", "alpha/public/index.php", "nested/child/wp-config.php", ".hidden/artisan", ".hidden/public/index.php"] {
            try Data("marker".utf8).write(to: root.appendingPathComponent(path))
        }
        try Data("not a project".utf8).write(to: root.appendingPathComponent("file.txt"))
        let symlink = root.appendingPathComponent("linked-child")
        try FileManager.default.createSymbolicLink(at: symlink, withDestinationURL: root.appendingPathComponent("alpha"))

        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("db.sqlite")))
        _ = try await registry.park(path: root)
        let discovered = try await registry.projectsList()
        XCTAssertEqual(Set(discovered.map(\.name)), Set(["alpha", "child"]))
        XCTAssertTrue(discovered.allSatisfy { $0.id == nil })

        let explicit = try await registry.link(path: root.appendingPathComponent("alpha"), name: "custom")
        let merged = try await registry.projectsList()
        XCTAssertEqual(merged.filter { $0.rootPath == explicit.rootPath }.count, 1)
        XCTAssertEqual(merged.first { $0.rootPath == explicit.rootPath }?.name, "custom")
        XCTAssertEqual(merged.first { $0.rootPath == explicit.rootPath }?.registrationKind, .linked)
    }

    func testLinkedLaravelProjectHasFrameworkWithoutParkedParent() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("laravel-app", isDirectory: true)
        for directory in ["bootstrap", "config", "public"] {
            try FileManager.default.createDirectory(at: project.appendingPathComponent(directory), withIntermediateDirectories: true)
        }
        try Data("#!/usr/bin/env php\n".utf8).write(to: project.appendingPathComponent("artisan"))
        try Data("<?php\n".utf8).write(to: project.appendingPathComponent("public/index.php"))
        try Data(#"{"require":{"laravel/framework":"^12.0"}}"#.utf8).write(to: project.appendingPathComponent("composer.json"))

        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("db.sqlite")))
        _ = try await registry.link(path: project)

        let listed = try await registry.projectsList()
        XCTAssertEqual(listed.first?.detectedFramework, "Laravel")
        XCTAssertEqual(listed.first?.visibilitySources, [.explicitLink])
    }

    func testUnlinkAndUnparkPreserveSourceAndMissingLink() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let project = root.appendingPathComponent("keep")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("sentinel".utf8).write(to: project.appendingPathComponent("DO_NOT_DELETE.txt"))
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("db.sqlite")))
        _ = try await registry.link(path: project)
        try await registry.unlink(path: project)
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.appendingPathComponent("DO_NOT_DELETE.txt").path))

        _ = try await registry.link(path: project)
        try FileManager.default.removeItem(at: project)
        let missing = try await registry.linkedProjects().first
        XCTAssertEqual(missing?.availability, .missing)
        try await registry.unlink(path: project)
        XCTAssertFalse(FileManager.default.fileExists(atPath: project.path))
    }
}
