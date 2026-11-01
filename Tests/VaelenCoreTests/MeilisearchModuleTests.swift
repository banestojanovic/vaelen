import XCTest
import CryptoKit
import Darwin
import Foundation
@testable import VaelenCore

final class MeilisearchModuleTests: XCTestCase {
    func testOfficialManifestUsesAppleSiliconCommunityRelease() {
        let manifest = MeilisearchManifest.official1_56_0
        XCTAssertEqual(manifest.version, "1.56.0")
        XCTAssertEqual(manifest.platform, "macos")
        XCTAssertEqual(manifest.architecture, "arm64")
        XCTAssertEqual(manifest.artifactFile, "meilisearch-macos-apple-silicon")
        XCTAssertEqual(manifest.license, "MIT")
        XCTAssertEqual(manifest.artifactSHA256, "8cf19d5d864fbd22c511c5ca420dd0403d70beb049a65a122861790f2d34f356")
    }

    func testVerifiedPackageLifecycleAndRemovalPreservesIndexDataAndLogs() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let package = try fixture.module.install(requestedVersion: fixture.manifest.version)
        XCTAssertEqual(package.version, fixture.manifest.version)
        XCTAssertEqual(fixture.module.status().state, .installed)

        let started = try fixture.module.start()
        XCTAssertEqual(started.state, .running)
        XCTAssertEqual(started.health, "healthy")
        XCTAssertEqual(started.endpoint, "http://127.0.0.1:\(fixture.port)")
        let pid = try XCTUnwrap(started.pid)
        XCTAssertEqual(kill(pid, 0), 0)

        let data = URL(fileURLWithPath: started.dataDirectory).appendingPathComponent("fixture-index.bin")
        let log = fixture.layout.meilisearchLogsDirectoryURL.appendingPathComponent("default.log")
        try Data("index-data".utf8).write(to: data)
        try Data("log-data".utf8).write(to: log)

        let stopped = try fixture.module.stop()
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertNil(stopped.pid)
        XCTAssertNotEqual(kill(pid, 0), 0)
        XCTAssertTrue(try fixture.module.remove(requestedVersion: fixture.manifest.version).isEmpty)
        XCTAssertEqual(try Data(contentsOf: data), Data("index-data".utf8))
        XCTAssertEqual(try Data(contentsOf: log), Data("log-data".utf8))
    }

    func testChecksumMismatchDoesNotInstallPackage() throws {
        let fixture = try makeFixture(expectedHash: String(repeating: "0", count: 64))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        XCTAssertThrowsError(try fixture.module.install(requestedVersion: fixture.manifest.version)) {
            XCTAssertEqual($0 as? MeilisearchModuleError, .verificationFailed("Meilisearch SHA-256 did not match the official release checksum."))
        }
        XCTAssertTrue(fixture.module.installedVersions().isEmpty)
    }

    func testRestartAppendsToExistingLog() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.module.install(requestedVersion: fixture.manifest.version)
        _ = try fixture.module.start()
        _ = try fixture.module.stop()
        _ = try fixture.module.start()
        _ = try fixture.module.stop()
        let log = fixture.layout.meilisearchLogsDirectoryURL.appendingPathComponent("default.log")
        let contents = try String(contentsOf: log, encoding: .utf8)
        XCTAssertEqual(contents.components(separatedBy: "fake-meilisearch-started").count - 1, 2)
    }

    func testExternalPortConflictIsReportedWithoutAdoptingListener() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.module.install(requestedVersion: fixture.manifest.version)
        let listener = try bindLoopbackListener(fixture.port)
        defer { close(listener) }
        XCTAssertEqual(fixture.module.status().state, .conflict)
        XCTAssertThrowsError(try fixture.module.start()) {
            XCTAssertEqual($0 as? MeilisearchModuleError, .portConflict(fixture.port))
        }
    }

    private struct Fixture {
        let root: URL
        let layout: VaelenFilesystemLayout
        let module: MeilisearchModule
        let manifest: MeilisearchManifest
        let port: Int
    }

    private func makeFixture(expectedHash: String? = nil) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-meilisearch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let artifact = root.appendingPathComponent("fake-meilisearch")
        let source = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
            printf 'meilisearch 1.56.0\\n'
            exit 0
        fi
        exec /usr/bin/python3 -c 'import json,os; from http.server import BaseHTTPRequestHandler,HTTPServer; print("fake-meilisearch-started",flush=True); address=os.environ["MEILI_HTTP_ADDR"].split(":"); Handler=type("Handler",(BaseHTTPRequestHandler,),{"do_GET":lambda self:(self.send_response(200),self.send_header("Content-Type","application/json"),self.end_headers(),self.wfile.write(b"{\\"status\\":\\"available\\"}")),"log_message":lambda self,*args:None}); HTTPServer((address[0],int(address[1])),Handler).serve_forever()'
        """
        try Data(source.utf8).write(to: artifact)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: artifact.path)
        let digest = SHA256.hash(data: Data(source.utf8)).map { String(format: "%02x", $0) }.joined()
        let manifest = MeilisearchManifest(version: "1.56.0", platform: "macos", architecture: "arm64", artifactFile: artifact.lastPathComponent, artifactURL: artifact, artifactSHA256: expectedHash ?? digest, license: "MIT")
        let port = try availablePort()
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        return Fixture(root: root, layout: layout, module: MeilisearchModule(layout: layout, manifest: manifest, port: port), manifest: manifest, port: port)
    }

    private func availablePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "MeilisearchModuleTests", code: 1) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let bound = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw NSError(domain: "MeilisearchModuleTests", code: 2) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        guard named == 0 else { throw NSError(domain: "MeilisearchModuleTests", code: 3) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func bindLoopbackListener(_ port: Int) throws -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "MeilisearchModuleTests", code: 4) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let result = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard result == 0, listen(descriptor, 1) == 0 else { close(descriptor); throw NSError(domain: "MeilisearchModuleTests", code: 5) }
        return descriptor
    }
}
