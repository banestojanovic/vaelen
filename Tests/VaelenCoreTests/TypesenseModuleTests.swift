import XCTest
import CryptoKit
import Darwin
import Foundation
@testable import VaelenCore

final class TypesenseModuleTests: XCTestCase {
    func testOfficialManifestPinsAppleSiliconReleaseAndChecksum() {
        let manifest = TypesenseManifest.official30_2
        XCTAssertEqual(manifest.version, "30.2")
        XCTAssertEqual(manifest.architecture, "arm64")
        XCTAssertEqual(manifest.artifactFile, "typesense-server-30.2-darwin-arm64.tar.gz")
        XCTAssertEqual(manifest.license, "GPL-3.0")
        XCTAssertEqual(manifest.artifactSHA256, "7d8d6d0c33930ad20ea23dd184250547b16615944be891b2078e8a075152fa7e")
    }

    func testVerifiedPackageLifecyclePreservesIndexDataKeyAndLogs() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.module.install(requestedVersion: fixture.manifest.version)
        let installed = fixture.module.status()
        XCTAssertEqual(installed.state, .installed)
        XCTAssertEqual((try FileManager.default.attributesOfItem(atPath: fixture.layout.typesenseInstancesDirectoryURL.appendingPathComponent("admin-api-key").path)[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let started = try fixture.module.start()
        XCTAssertEqual(started.state, .running)
        XCTAssertEqual(started.endpoint, "http://127.0.0.1:\(fixture.port)")
        XCTAssertFalse(started.apiKey.isEmpty)
        let pid = try XCTUnwrap(started.pid)
        XCTAssertEqual(kill(pid, 0), 0)
        let config = try String(contentsOf: fixture.layout.typesenseInstancesDirectoryURL.appendingPathComponent("default/typesense.ini"), encoding: .utf8)
        XCTAssertTrue(config.contains("api-address = 127.0.0.1"))
        XCTAssertTrue(config.contains("peering-address = 127.0.0.1"))
        XCTAssertTrue(config.contains("peering-port = \(fixture.peeringPort)"))

        let data = URL(fileURLWithPath: started.dataDirectory).appendingPathComponent("fixture-index.bin")
        let log = fixture.layout.typesenseLogsDirectoryURL.appendingPathComponent("default.log")
        try Data("index-data".utf8).write(to: data)
        try Data("log-data".utf8).write(to: log)
        XCTAssertEqual(try fixture.module.stop().state, .stopped)
        XCTAssertNotEqual(kill(pid, 0), 0)
        XCTAssertTrue(try fixture.module.remove(requestedVersion: fixture.manifest.version).isEmpty)
        XCTAssertEqual(try Data(contentsOf: data), Data("index-data".utf8))
        XCTAssertEqual(try Data(contentsOf: log), Data("log-data".utf8))
        let savedKey = try String(contentsOf: fixture.layout.typesenseInstancesDirectoryURL.appendingPathComponent("admin-api-key"), encoding: .utf8)
        XCTAssertEqual(savedKey, started.apiKey)
    }

    func testPeeringPortConflictPreventsStart() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try fixture.module.install(requestedVersion: fixture.manifest.version)
        let listener = try listeningSocket(on: fixture.peeringPort)
        defer { close(listener) }
        XCTAssertEqual(fixture.module.status().state, .conflict)
        XCTAssertThrowsError(try fixture.module.start()) {
            XCTAssertEqual($0 as? TypesenseModuleError, .portConflict(fixture.peeringPort))
        }
    }

    func testChecksumMismatchDoesNotInstallPackage() throws {
        let fixture = try makeFixture(expectedHash: String(repeating: "0", count: 64))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        XCTAssertThrowsError(try fixture.module.install(requestedVersion: fixture.manifest.version)) {
            XCTAssertEqual($0 as? TypesenseModuleError, .verificationFailed("Typesense SHA-256 did not match the official release checksum."))
        }
        XCTAssertTrue(fixture.module.installedVersions().isEmpty)
    }

    private struct Fixture {
        let root: URL
        let layout: VaelenFilesystemLayout
        let module: TypesenseModule
        let manifest: TypesenseManifest
        let port: Int
        let peeringPort: Int
    }

    private func makeFixture(expectedHash: String? = nil) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-typesense-\(UUID().uuidString)", isDirectory: true)
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let port = try availablePort()
        var peeringPort = try availablePort()
        while peeringPort == port { peeringPort = try availablePort() }
        let executable = source.appendingPathComponent("typesense-server")
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
            printf 'Typesense 30.2\\n'
            printf 'Invalid configuration: Data directory is not specified.\\n' >&2
            exit 1
        fi
        exec /usr/bin/python3 -c 'import http.server; p=__PORT__; H=type("H",(http.server.BaseHTTPRequestHandler,),{"do_GET":lambda s:(s.send_response(200),s.send_header("Content-Type","application/json"),s.end_headers(),s.wfile.write(b"{\\"ok\\":true}")),"log_message":lambda *a:None}); http.server.HTTPServer(("127.0.0.1",p),H).serve_forever()'
        """
        try Data(script.replacingOccurrences(of: "__PORT__", with: "\(port)").utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let archive = root.appendingPathComponent("typesense.tar.gz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", source.path, "typesense-server"]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw NSError(domain: "TypesenseModuleTests", code: 1) }
        let archiveData = try Data(contentsOf: archive)
        let digest = SHA256.hash(data: archiveData).map { String(format: "%02x", $0) }.joined()
        let manifest = TypesenseManifest(version: "30.2", platform: "macos", architecture: "arm64", artifactFile: "typesense.tar.gz", artifactURL: archive, artifactSHA256: expectedHash ?? digest, license: "GPL-3.0")
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let module = TypesenseModule(layout: layout, manifest: manifest, port: port, peeringPort: peeringPort)
        return Fixture(root: root, layout: layout, module: module, manifest: manifest, port: port, peeringPort: peeringPort)
    }

    private func availablePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "TypesenseModuleTests", code: 2) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let bound = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw NSError(domain: "TypesenseModuleTests", code: 3) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        guard named == 0 else { throw NSError(domain: "TypesenseModuleTests", code: 4) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func listeningSocket(on port: Int) throws -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "TypesenseModuleTests", code: 5) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let bound = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0, listen(descriptor, 1) == 0 else { close(descriptor); throw NSError(domain: "TypesenseModuleTests", code: 6) }
        return descriptor
    }
}
