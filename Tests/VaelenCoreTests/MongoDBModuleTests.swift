import XCTest
import CryptoKit
import Darwin
import Foundation
@testable import VaelenCore

final class MongoDBModuleTests: XCTestCase {
    func testOfficialMongoDBLifecycleWhenEnabled() throws {
        guard ProcessInfo.processInfo.environment["VAELEN_TEST_MONGODB_LIVE_ARTIFACT"] == "1" else { throw XCTSkip("Set VAELEN_TEST_MONGODB_LIVE_ARTIFACT=1 to download and exercise the official MongoDB package.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-mongodb-live-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let module = MongoDBModule(layout: layout)
        defer { _ = try? module.stop() }
        _ = try module.install(requestedVersion: MongoDBModule.defaultVersion)
        let started = try module.start()
        XCTAssertEqual(started.state, .running)
        XCTAssertEqual(started.health, "healthy")
        XCTAssertEqual(started.endpoint, "mongodb://127.0.0.1:\(MongoDBModule.port)")
        let log = layout.mongoDBLogsDirectoryURL.appendingPathComponent("mongodb.log")
        XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).contains("Waiting for connections"))
        let marker = URL(fileURLWithPath: started.dataDirectory).appendingPathComponent("vaelen-retained-data.txt")
        try Data("retained".utf8).write(to: marker)
        XCTAssertEqual(try module.stop().state, .stopped)
        XCTAssertTrue(try String(contentsOf: log, encoding: .utf8).contains("Waiting for connections"))
        XCTAssertTrue(try module.remove(requestedVersion: MongoDBModule.defaultVersion).isEmpty)
        XCTAssertEqual(try Data(contentsOf: marker), Data("retained".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: log.path))
    }

    func testOfficialManifestPinsAppleSiliconPackageAndChecksum() {
        let manifest = MongoDBManifest.official8_0_34
        XCTAssertEqual(manifest.version, "8.0.34")
        XCTAssertEqual(manifest.architecture, "arm64")
        XCTAssertEqual(manifest.artifactFile, "mongodb-macos-arm64-8.0.34.tgz")
        XCTAssertEqual(manifest.license, "SSPL-1.0")
        XCTAssertEqual(manifest.artifactSHA256, "3255cbf2e70cc5de04220046e006067d20068656d1bfa674828768a51d20d5a6")
    }

    func testVerifiedPackageLifecyclePreservesDatabaseAndLogs() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.module.install(requestedVersion: fixture.manifest.version)
        let installed = fixture.module.status()
        XCTAssertEqual(installed.state, .installed)
        XCTAssertEqual(installed.endpoint, "mongodb://127.0.0.1:\(fixture.port)")

        let started = try fixture.module.start()
        XCTAssertEqual(started.state, .running)
        let pid = try XCTUnwrap(started.pid)
        XCTAssertEqual(kill(pid, 0), 0)
        let data = URL(fileURLWithPath: started.dataDirectory).appendingPathComponent("fixture-data.bson")
        let managedLog = fixture.layout.mongoDBLogsDirectoryURL.appendingPathComponent("mongodb.log")
        try Data("database-data".utf8).write(to: data)
        try Data("log-data".utf8).write(to: managedLog)
        XCTAssertEqual(try fixture.module.stop().state, .stopped)
        XCTAssertNotEqual(kill(pid, 0), 0)
        XCTAssertTrue(try fixture.module.remove(requestedVersion: fixture.manifest.version).isEmpty)
        XCTAssertEqual(try Data(contentsOf: data), Data("database-data".utf8))
        XCTAssertEqual(try Data(contentsOf: managedLog), Data("log-data".utf8))
    }

    func testPortConflictPreventsStart() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.module.install(requestedVersion: fixture.manifest.version)
        let listener = try listeningSocket(on: fixture.port)
        defer { close(listener) }
        XCTAssertEqual(fixture.module.status().state, .conflict)
        XCTAssertThrowsError(try fixture.module.start()) {
            XCTAssertEqual($0 as? MongoDBModuleError, .portConflict(fixture.port))
        }
    }

    func testChecksumMismatchDoesNotInstallPackage() throws {
        let fixture = try makeFixture(expectedHash: String(repeating: "0", count: 64))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        XCTAssertThrowsError(try fixture.module.install(requestedVersion: fixture.manifest.version)) {
            XCTAssertEqual($0 as? MongoDBModuleError, .verificationFailed)
        }
        XCTAssertTrue(fixture.module.installedVersions().isEmpty)
    }

    private struct Fixture {
        let root: URL
        let layout: VaelenFilesystemLayout
        let module: MongoDBModule
        let manifest: MongoDBManifest
        let port: Int
    }

    private func makeFixture(expectedHash: String? = nil) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-mongodb-\(UUID().uuidString)", isDirectory: true)
        let release = root.appendingPathComponent("mongodb-release/bin", isDirectory: true)
        try FileManager.default.createDirectory(at: release, withIntermediateDirectories: true)
        let port = try availablePort()
        let executable = release.appendingPathComponent("mongod")
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
            printf 'db version v8.0.34\\n'
            exit 0
        fi
        exec /usr/bin/python3 "$(dirname "$0")/mongo-wire-fixture.py" __PORT__
        """.replacingOccurrences(of: "__PORT__", with: "\(port)")
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let wireFixture = """
        import socket
        import struct
        import sys

        server = socket.socket()
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind(("127.0.0.1", int(sys.argv[1])))
        server.listen()
        while True:
            connection, _ = server.accept()
            header = connection.recv(16)
            message_length = struct.unpack("<i", header[:4])[0]
            body = b""
            while len(body) < message_length - 16:
                body += connection.recv(message_length - 16 - len(body))
            request_id = struct.unpack("<i", header[4:8])[0]
            document = struct.pack("<i", 17) + bytes([1, 111, 107, 0]) + struct.pack("<d", 1.0) + bytes([0])
            response = struct.pack("<iiii", 38, 2, request_id, 2013) + struct.pack("<i", 0) + bytes([0]) + document
            connection.sendall(response)
            connection.close()
        """
        try Data(wireFixture.utf8).write(to: release.appendingPathComponent("mongo-wire-fixture.py"))
        let archive = root.appendingPathComponent("mongodb.tgz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", root.path, "mongodb-release"]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        let bytes = try Data(contentsOf: archive)
        let hash = SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
        let manifest = MongoDBManifest(version: "8.0.34", architecture: "arm64", artifactFile: "mongodb.tgz", artifactURL: archive, artifactSHA256: expectedHash ?? hash, license: "SSPL-1.0")
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let module = MongoDBModule(layout: layout, manifest: manifest, downloader: SystemMongoDBArtifactDownloader(), port: port)
        return Fixture(root: root, layout: layout, module: module, manifest: manifest, port: port)
    }

    private func availablePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "MongoDBModuleTests", code: 1) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        guard withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0 else { throw NSError(domain: "MongoDBModuleTests", code: 2) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }) == 0 else { throw NSError(domain: "MongoDBModuleTests", code: 3) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func listeningSocket(on port: Int) throws -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "MongoDBModuleTests", code: 4) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard result == 0, listen(descriptor, 1) == 0 else {
            close(descriptor)
            throw NSError(domain: "MongoDBModuleTests", code: 5)
        }
        return descriptor
    }
}
