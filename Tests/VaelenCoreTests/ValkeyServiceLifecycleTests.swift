import Foundation
import Darwin
import CryptoKit
import XCTest
@testable import VaelenCore

final class ValkeyServiceLifecycleTests: XCTestCase {







    func testMissingPinnedPackageRefusesCreationWithoutClaimOrData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-lifecycle-\\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let module = ValkeyServiceModule(layout: layout, repository: repository)
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("cache"))

        XCTAssertThrowsError(try module.create(id: id, port: 16379)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .unsupportedPackage)
        }
        XCTAssertNil(try repository.instance(id))
        XCTAssertFalse(try repository.isManuallyClaimed(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.valkeyInstancesDirectoryURL.appendingPathComponent("cache").path))
    }







    func testInstallBuildsPackageFromDownloadedSourceAndCreateSucceeds() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-install-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let fixtureRoot = root.appendingPathComponent("fixture", isDirectory: true)
        let sourceRoot = fixtureRoot.appendingPathComponent("valkey-9.1.2", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceRoot, withIntermediateDirectories: true)
        let makefile = [
            "all:",
            "\t@mkdir -p src",
            "\t@printf '#!/bin/sh\\n' > src/valkey-server",
            "\t@printf 'echo Valkey server v=9.1.2 sha=1:0 malloc=libc bits=64\\n' >> src/valkey-server",
            "\t@printf '#!/bin/sh\\necho valkey-cli\\n' > src/valkey-cli",
            "\t@printf '#!/bin/sh\\necho check-aof\\n' > src/valkey-check-aof",
            "\t@printf '#!/bin/sh\\necho check-rdb\\n' > src/valkey-check-rdb",
            "\t@chmod +x src/valkey-server src/valkey-cli src/valkey-check-aof src/valkey-check-rdb",
            ""
        ].joined(separator: "\n")
        try makefile.write(to: sourceRoot.appendingPathComponent("Makefile"), atomically: true, encoding: .utf8)
        let archive = fixtureRoot.appendingPathComponent("valkey-9.1.2.tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", fixtureRoot.path, "valkey-9.1.2"]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw NSError(domain: "ValkeyInstallFixture", code: Int(tar.terminationStatus)) }
        let sha = SHA256.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()

        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let module = ValkeyServiceModule(layout: layout, repository: repository, downloader: CopyValkeyDownloader(archive: archive), sourceSHA256: sha)
        let identifier = try module.install()
        XCTAssertEqual(identifier, ValkeyServiceModule.packageIdentifier)
        XCTAssertTrue(module.packageInstalled())
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("cache"))
        let record = try module.create(id: id, port: 16379)
        XCTAssertEqual(record.packageIdentifier, ValkeyServiceModule.packageIdentifier)
    }

    func testMissingDataDirectoryIsBlockedAndStartDoesNotCreateRuntimeFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-missing-data-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("missing"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: 16379), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)

        XCTAssertEqual(try module.status(id: id).health, "data-directory-invalid")
        XCTAssertThrowsError(try module.start(id: id)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .invalidDataDirectory)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dataDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("runtime/valkey/missing").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.logsDirectoryURL.appendingPathComponent("valkey/missing.log").path))
    }

    func testEmptyDataDirectoryPassesReadinessBeforePackageLookup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-empty-data-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("empty"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: 16379), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)

        XCTAssertEqual(try module.status(id: id).health, "stopped")
        XCTAssertThrowsError(try module.start(id: id)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .unsupportedPackage)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataDirectory.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dataDirectory.path).isEmpty)
    }

    func testRDBSnapshotWithoutAppendOnlyManifestRequiresExplicitRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-rdb-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("snapshot"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let snapshot = Data("preserve this recovery candidate".utf8)
        try snapshot.write(to: dataDirectory.appendingPathComponent("dump.rdb"))
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: try ValkeyServiceModule.availableLoopbackPort()), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)

        XCTAssertEqual(try module.status(id: id).health, "recovery-required")
        XCTAssertEqual(try module.backupReadiness(id: id).health, "recovery-required")
        if geteuid() != 0 {
            let runtimeDirectory = layout.rootURL.appendingPathComponent("runtime/valkey/\(id.name.value)", isDirectory: true)
            try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtimeDirectory.path)
                try? FileManager.default.removeItem(at: runtimeDirectory)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: runtimeDirectory.path)
            XCTAssertEqual(try module.backupReadiness(id: id).health, "identity-unverified", "an inaccessible evidence path must block maintenance")
        }
        let listener = try LoopbackListener(port: record.endpoint.portNumbers.first)
        XCTAssertEqual(try module.backupReadiness(id: id).health, "identity-unverified", "recovery-required data must not bypass a busy endpoint")
        listener.close()
        let evidenceURL = layout.rootURL.appendingPathComponent("runtime/valkey/\(id.name.value)/process.json")
        try FileManager.default.createDirectory(at: evidenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"pid\":2147483646,\"startedAt\":\"unknown\",\"executable\":\"unknown\",\"command\":\"unknown\",\"dataDirectory\":\"unknown\",\"port\":1,\"cliPath\":\"unknown\"}".utf8).write(to: evidenceURL)
        XCTAssertEqual(try module.backupReadiness(id: id).health, "identity-unverified", "unreconciled process evidence must block maintenance")
        try FileManager.default.removeItem(at: evidenceURL)
        try FileManager.default.removeItem(at: evidenceURL.deletingLastPathComponent())
        XCTAssertThrowsError(try module.start(id: id)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .recoveryRequired)
        }
        XCTAssertThrowsError(try module.remove(id: id))
        XCTAssertTrue(try repository.isManuallyClaimed(id))
        XCTAssertEqual(try Data(contentsOf: dataDirectory.appendingPathComponent("dump.rdb")), snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.rootURL.appendingPathComponent("runtime/valkey/snapshot").path))

        let appendOnlyDirectory = dataDirectory.appendingPathComponent("appendonlydir", isDirectory: true)
        try FileManager.default.createDirectory(at: appendOnlyDirectory, withIntermediateDirectories: true)
        XCTAssertEqual(try module.status(id: id).health, "recovery-required")
        XCTAssertEqual(try module.backupReadiness(id: id).health, "recovery-required")
        XCTAssertThrowsError(try module.start(id: id)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .recoveryRequired)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: appendOnlyDirectory.appendingPathComponent("appendonly.aof.manifest").path))
        XCTAssertEqual(try Data(contentsOf: dataDirectory.appendingPathComponent("dump.rdb")), snapshot)
    }

    func testRemoveMissingDataDirectoryReleasesManualClaim() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-remove-missing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("remove-missing"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: try ValkeyServiceModule.availableLoopbackPort()), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)

        XCTAssertEqual(try module.status(id: id).health, "data-directory-invalid")
        try module.remove(id: id)

        XCTAssertNil(try repository.instance(id))
        XCTAssertFalse(try repository.isManuallyClaimed(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dataDirectory.path))
    }

    func testRemoveInvalidDataDirectoryPreservesSymlinkTargetAndRefusesBusyPortAndProjectClaim() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-remove-invalid-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("remove-invalid"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        let outsideDirectory = root.appendingPathComponent("preserved", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        let marker = outsideDirectory.appendingPathComponent("keep")
        try Data("preserve".utf8).write(to: marker)
        try FileManager.default.createDirectory(at: dataDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dataDirectory, withDestinationURL: outsideDirectory)
        let port = try ValkeyServiceModule.availableLoopbackPort()
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: port), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)
        let listener = try LoopbackListener(port: port)
        defer { listener.close() }

        XCTAssertEqual(try module.status(id: id).health, "data-directory-invalid")
        XCTAssertThrowsError(try module.remove(id: id))
        XCTAssertEqual(try Data(contentsOf: marker), Data("preserve".utf8))
        XCTAssertEqual(try repository.instance(id), record)
        XCTAssertTrue(try repository.isManuallyClaimed(id))

        listener.close()
        let projectDirectory = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        guard let projectID = try await registry.link(path: projectDirectory).id else { return XCTFail("linked project lacks an id") }
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("cache"), kind: .valkey, instance: id.name)
        try repository.replaceProjectClaims([binding], for: projectID)
        XCTAssertThrowsError(try module.remove(id: id))
        XCTAssertEqual(try repository.instance(id), record)
        XCTAssertTrue(try repository.isManuallyClaimed(id))

        try repository.replaceProjectClaims([], for: projectID)
        try module.remove(id: id)
        XCTAssertNil(try repository.instance(id))
        XCTAssertFalse(try repository.isManuallyClaimed(id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataDirectory.path))
        XCTAssertEqual(try Data(contentsOf: marker), Data("preserve".utf8))
    }

    private func createPackageStandIn(at root: URL, version: String) throws {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let server = bin.appendingPathComponent("valkey-server")
        let cli = bin.appendingPathComponent("valkey-cli")
        try Data("#!/bin/sh\necho 'Valkey server v=\(version)'\n".utf8).write(to: server)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    }

    private func runPackageExecutable(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process(); process.executableURL = URL(fileURLWithPath: path); process.arguments = arguments
        let output = Pipe(); process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private final class LoopbackListener {
        private var descriptor: Int32
        init(port: Int) throws {
            descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw NSError(domain: "listener", code: 1) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
            address.sin_port = in_port_t(port).bigEndian
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, listen(descriptor, 4) == 0 else {
                Darwin.close(descriptor)
                throw NSError(domain: "listener", code: 2)
            }
        }
        func close() {
            guard descriptor >= 0 else { return }
            Darwin.close(descriptor)
            descriptor = -1
        }
    }
}

private struct CopyValkeyDownloader: ValkeyArtifactDownloader {
    let archive: URL
    func download(_ source: URL, to destination: URL) throws { try FileManager.default.copyItem(at: archive, to: destination) }
}
