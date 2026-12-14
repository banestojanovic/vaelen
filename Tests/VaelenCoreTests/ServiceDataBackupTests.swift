import XCTest
import Darwin
@testable import VaelenCore

final class ServiceDataBackupTests: XCTestCase {
    func testCopyKeepsStagingAndBytesPrivateUntilCopyCompletes() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-private-backup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try Data(repeating: 0x5a, count: 1024 * 1024).write(to: source.appendingPathComponent("secret"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.appendingPathComponent("secret").path)
        let bundle = root.appendingPathComponent("bundle", isDirectory: true)
        var observed: [(file: UInt16, data: UInt16, bundle: UInt16)] = []

        _ = try ServiceDataBackupStore.create(from: source, at: bundle, engine: "valkey", instance: "private", packageIdentifier: "valkey-9", onFileCreated: { file in
            let number = { (url: URL) -> UInt16 in
                ((try? FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions]) as? NSNumber)?.uint16Value ?? 0
            }
            let dataRoot = file.deletingLastPathComponent().deletingLastPathComponent()
            let stagingRoot = dataRoot.deletingLastPathComponent()
            observed.append((number(file), number(dataRoot), number(stagingRoot)))
        })

        XCTAssertEqual(observed.count, 1)
        XCTAssertEqual(observed[0].file & 0o077, 0)
        XCTAssertEqual(observed[0].data & 0o077, 0)
        XCTAssertEqual(observed[0].bundle & 0o077, 0)
        let finalBundleMode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: bundle.path)[.posixPermissions] as? NSNumber).uint16Value
        XCTAssertEqual(finalBundleMode, 0o700)
    }

    func testUnreadableDescendantCannotProduceOrVerifyIncompleteBackup() throws {
        guard geteuid() != 0 else { throw XCTSkip("Permissions require an unprivileged process.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-inaccessible-backup-\(UUID().uuidString)")
        let nested = root.appendingPathComponent("source/nested")
        let bundle = root.appendingPathComponent("bundle")
        defer {
            for directory in [nested, bundle.appendingPathComponent("data/nested")] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            }
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("database".utf8).write(to: nested.appendingPathComponent("db"))
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: nested.path)
        XCTAssertThrowsError(try ServiceDataBackupStore.create(from: root.appendingPathComponent("source"), at: bundle, engine: "valkey", instance: "main", packageIdentifier: "valkey-9"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.path))
        XCTAssertThrowsError(try ServiceDataBackupStore.digestTree(root.appendingPathComponent("source")))
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: nested.path)
        if FileManager.default.fileExists(atPath: bundle.path) {
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bundle.appendingPathComponent("data/nested").path)
            try FileManager.default.removeItem(at: bundle)
        }
        _ = try ServiceDataBackupStore.create(from: root.appendingPathComponent("source"), at: bundle, engine: "valkey", instance: "main", packageIdentifier: "valkey-9")
        try FileManager.default.setAttributes([.posixPermissions: 0o300], ofItemAtPath: bundle.appendingPathComponent("data/nested").path)
        let manifestURL = bundle.appendingPathComponent("manifest.json")
        var manifest = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        manifest["files"] = []
        manifest["directories"] = [["path": "nested", "permissions": 0o300]]
        try JSONSerialization.data(withJSONObject: manifest).write(to: manifestURL)
        XCTAssertThrowsError(try ServiceDataBackupStore.verify(bundle))
    }

    func testBundleVerifiesFilesEmptyDirectoriesAndDirectoryPermissions() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-data-backup-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source.appendingPathComponent("empty", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o750], ofItemAtPath: source.appendingPathComponent("empty").path)
        try Data("native bytes".utf8).write(to: source.appendingPathComponent("db.bin"))
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: source.appendingPathComponent("db.bin").path)
        try FileManager.default.setAttributes([.posixPermissions: 0o710], ofItemAtPath: source.path)
        let bundle = root.appendingPathComponent("backup", isDirectory: true)
        let made = try ServiceDataBackupStore.create(from: source, at: bundle, engine: "valkey", instance: "cache", packageIdentifier: "valkey-9")
        let checked = try ServiceDataBackupStore.verify(bundle)
        XCTAssertEqual(made, checked)
        XCTAssertEqual(checked.manifest.directories.map(\.path), ["empty"])
        XCTAssertEqual(checked.manifest.directories[0].permissions, 0o750)
        XCTAssertEqual(checked.manifest.files[0].permissions, 0o600)
        XCTAssertEqual(checked.manifest.dataDirectoryPermissions, 0o710)
        XCTAssertThrowsError(try ServiceDataBackupStore.create(from: source, at: bundle, engine: "valkey", instance: "cache", packageIdentifier: "valkey-9"))
    }

    func testRestrictiveNestedDirectoriesAreAppliedAfterContentsAreMaterialized() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-data-backup-modes-\(UUID().uuidString)", isDirectory: true)
        defer {
            for path in ["source", "source/nested", "bundle/data", "bundle/data/nested", "restored", "restored/nested"] {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.appendingPathComponent(path).path)
            }
            try? FileManager.default.removeItem(at: root)
        }
        let source = root.appendingPathComponent("source", isDirectory: true)
        let nested = source.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data("private".utf8).write(to: nested.appendingPathComponent("db"))
        try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: nested.appendingPathComponent("db").path)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: nested.path)
        let bundle = root.appendingPathComponent("bundle", isDirectory: true)
        _ = try ServiceDataBackupStore.create(from: source, at: bundle, engine: "postgresql", instance: "main", packageIdentifier: "postgresql-18")
        let restored = root.appendingPathComponent("restored", isDirectory: true)
        _ = try ServiceDataBackupStore.restoreData(from: bundle, to: restored, expectedEngine: "postgresql", expectedInstance: "main", expectedPackage: "postgresql-18")
        let fileMode = try FileManager.default.attributesOfItem(atPath: restored.appendingPathComponent("nested/db").path)[.posixPermissions] as? NSNumber
        let directoryMode = try FileManager.default.attributesOfItem(atPath: restored.appendingPathComponent("nested").path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(fileMode?.uint16Value, 0o400)
        XCTAssertEqual(directoryMode?.uint16Value, 0o500)
        XCTAssertEqual(try ServiceDataBackupStore.verify(bundle).manifest.dataDirectoryPermissions, 0o755)
    }

    func testLargePayloadRoundTripsInBoundedChunksAndDetectsTampering() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-data-backup-large-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let bytes = Data(repeating: 0x5a, count: 5 * 1024 * 1024 + 37)
        try bytes.write(to: source.appendingPathComponent("payload"))
        let bundle = root.appendingPathComponent("bundle", isDirectory: true)
        let inspection = try ServiceDataBackupStore.create(from: source, at: bundle, engine: "mysql", instance: "default", packageIdentifier: "mysql-8.4.11")
        XCTAssertEqual(inspection.manifest.files[0].bytes, UInt64(bytes.count))
        XCTAssertThrowsError(try ServiceDataBackupStore.restoreData(from: bundle, to: root.appendingPathComponent("wrong-engine"), expectedEngine: "valkey", expectedInstance: "default", expectedPackage: "mysql-8.4.11")) { XCTAssertEqual($0 as? ServiceDataBackupError, .identityMismatch) }
        XCTAssertThrowsError(try ServiceDataBackupStore.restoreData(from: bundle, to: root.appendingPathComponent("wrong-instance"), expectedEngine: "mysql", expectedInstance: "other", expectedPackage: "mysql-8.4.11")) { XCTAssertEqual($0 as? ServiceDataBackupError, .identityMismatch) }
        XCTAssertThrowsError(try ServiceDataBackupStore.restoreData(from: bundle, to: root.appendingPathComponent("wrong-package"), expectedEngine: "mysql", expectedInstance: "default", expectedPackage: "mysql-other")) { XCTAssertEqual($0 as? ServiceDataBackupError, .identityMismatch) }
        let restored = root.appendingPathComponent("restored", isDirectory: true)
        _ = try ServiceDataBackupStore.restoreData(from: bundle, to: restored, expectedEngine: "mysql", expectedInstance: "default", expectedPackage: "mysql-8.4.11")
        XCTAssertEqual(try Data(contentsOf: restored.appendingPathComponent("payload")), bytes)
        let restoredPermissions = try FileManager.default.attributesOfItem(atPath: restored.appendingPathComponent("payload").path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(restoredPermissions?.uint16Value, 0o644)
        try Data("changed".utf8).write(to: bundle.appendingPathComponent("data/payload"), options: .atomic)
        XCTAssertThrowsError(try ServiceDataBackupStore.verify(bundle))
    }

    func testRejectsSymlinkAndUnsafeManifestPath() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-data-backup-unsafe-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("outside".utf8).write(to: root.appendingPathComponent("outside"))
        try FileManager.default.createSymbolicLink(at: source.appendingPathComponent("escape"), withDestinationURL: root.appendingPathComponent("outside"))
        XCTAssertThrowsError(try ServiceDataBackupStore.create(from: source, at: root.appendingPathComponent("bad"), engine: "postgresql", instance: "main", packageIdentifier: "postgresql-18"))
    }

    func testSpecialFileFailureRemovesStageAndPreservesSourceAndDestination() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-data-backup-special-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let fifo = source.appendingPathComponent("pipe")
        XCTAssertEqual(mkfifo(fifo.path, 0o600), 0)
        let destination = root.appendingPathComponent("backup", isDirectory: true)
        XCTAssertThrowsError(try ServiceDataBackupStore.create(from: source, at: destination, engine: "valkey", instance: "cache", packageIdentifier: "valkey-9"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
        var fifoInfo = stat()
        XCTAssertEqual(lstat(fifo.path, &fifoInfo), 0)
        let siblings = try FileManager.default.contentsOfDirectory(atPath: root.path)
        XCTAssertFalse(siblings.contains(where: { $0.contains("staging-") }))
    }

    func testRejectsDestinationNestedThroughSymlinkInSource() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-data-backup-overlap-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let alias = root.appendingPathComponent("source-alias", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: source)
        let destination = alias.appendingPathComponent("backup", isDirectory: true)
        XCTAssertThrowsError(try ServiceDataBackupStore.create(from: source, at: destination, engine: "valkey", instance: "main", packageIdentifier: "valkey-9"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("backup").path))
    }

    func testRejectsUnsupportedVersionAndMissingOrExtraContent() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-data-backup-manifest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("one".utf8).write(to: source.appendingPathComponent("one"))
        let bundle = root.appendingPathComponent("bundle", isDirectory: true)
        _ = try ServiceDataBackupStore.create(from: source, at: bundle, engine: "postgresql", instance: "main", packageIdentifier: "postgresql-18")
        let manifestURL = bundle.appendingPathComponent("manifest.json")
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        object["formatVersion"] = 99
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        XCTAssertThrowsError(try ServiceDataBackupStore.verify(bundle)) { XCTAssertEqual($0 as? ServiceDataBackupError, .unsupportedFormat(99)) }
        object["formatVersion"] = 1
        object["files"] = [["path": "../escape", "bytes": 3, "sha256": String(repeating: "a", count: 64), "permissions": 0o644]]
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        XCTAssertThrowsError(try ServiceDataBackupStore.verify(bundle))
        object["files"] = [["path": "one", "bytes": 3, "sha256": String(repeating: "a", count: 64), "permissions": 0o644]]
        object["directories"] = [["path": "one", "permissions": 0o755]]
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        XCTAssertThrowsError(try ServiceDataBackupStore.verify(bundle))
        object["directories"] = []
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        try Data("extra".utf8).write(to: bundle.appendingPathComponent("data/extra"))
        XCTAssertThrowsError(try ServiceDataBackupStore.verify(bundle))
        try FileManager.default.removeItem(at: bundle.appendingPathComponent("data/extra"))
        try FileManager.default.removeItem(at: bundle.appendingPathComponent("data/one"))
        XCTAssertThrowsError(try ServiceDataBackupStore.verify(bundle))
    }
}
