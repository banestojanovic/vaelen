import XCTest
import Darwin
import Foundation
@testable import VaelenCore

final class MinIOModuleTests: XCTestCase {
    func testPinnedSourceAndToolchainManifest() {
        let manifest = MinIOManifest.community2025_10_15
        XCTAssertEqual(manifest.version, "RELEASE.2025-10-15T17-29-55Z")
        XCTAssertEqual(manifest.sourceModule, "github.com/minio/minio")
        XCTAssertEqual(manifest.sourceCommit, "9e49d5e7a648")
        XCTAssertEqual(manifest.goVersion, "1.27.3")
        XCTAssertEqual(manifest.goArchiveSHA256, "dd3908cf20959d798c1e06ebe5b72213f0505ce01373b40ce3110975a6cd99c2")
    }

    func testLoopbackLifecycleSecuresCredentialsAndPreservesDataWhenRemovingPackage() throws {
        let fixture = try makeFixture()
        defer { fixture.clean() }
        try fixture.write(fixture.package())
        let started = try fixture.module.start()
        XCTAssertEqual(started.state, .running)
        XCTAssertEqual(started.health, "healthy")
        XCTAssertEqual(started.endpoint, "http://127.0.0.1:\(fixture.s3Port)")
        XCTAssertEqual(started.consoleURL, "http://127.0.0.1:\(fixture.consolePort)")
        XCTAssertEqual(started.accessKey, "vaelen")
        let secret = try XCTUnwrap(started.secretKey)
        XCTAssertEqual(secret.count, 64)
        XCTAssertNotEqual(secret, "minioadmin")

        let credentialsURL = fixture.layout.minioInstancesDirectoryURL.appendingPathComponent("root-credentials.json")
        let attributes = try FileManager.default.attributesOfItem(atPath: credentialsURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let data = URL(fileURLWithPath: started.dataDirectory).appendingPathComponent("fixture-object.bin")
        try Data("object-data".utf8).write(to: data)
        let log = fixture.layout.minioLogsDirectoryURL.appendingPathComponent("default.log")
        let stopped = try fixture.module.stop()
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertNil(stopped.pid)

        let restarted = try fixture.module.start()
        XCTAssertEqual(restarted.secretKey, secret)
        _ = try fixture.module.stop()
        XCTAssertTrue(try fixture.module.remove(requestedVersion: fixture.manifest.version).isEmpty)
        XCTAssertEqual(try Data(contentsOf: data), Data("object-data".utf8))
        XCTAssertEqual(try JSONDecoder().decode(TestCredentials.self, from: Data(contentsOf: credentialsURL)), TestCredentials(accessKey: "vaelen", secretKey: secret))
        XCTAssertTrue(FileManager.default.fileExists(atPath: log.path))
    }

    func testBothPortsReportExternalConflictsWithoutAdoptingListeners() throws {
        let fixture = try makeFixture()
        defer { fixture.clean() }
        let package = fixture.package()
        try fixture.write(package)

        for (port, expected) in [(fixture.s3Port, "port-conflict-\(fixture.s3Port)"), (fixture.consolePort, "port-conflict-\(fixture.consolePort)")] {
            let listener = try bindLoopbackListener(port)
            XCTAssertEqual(fixture.module.status().state, .conflict)
            XCTAssertEqual(fixture.module.status().health, expected)
            XCTAssertThrowsError(try fixture.module.start()) {
                XCTAssertEqual($0 as? MinIOModuleError, .portConflict(port))
            }
            close(listener)
        }
    }

    func testUnsupportedVersionDoesNotDownloadOrCreatePackage() throws {
        let fixture = try makeFixture()
        defer { fixture.clean() }
        XCTAssertThrowsError(try fixture.module.install(requestedVersion: "unrecognized")) {
            XCTAssertEqual($0 as? MinIOModuleError, .unsupportedVersion("unrecognized"))
        }
        XCTAssertTrue(fixture.module.installedVersions().isEmpty)
    }

    func testCredentialsWithBroadPermissionsAreNotReturnedOrReplaced() throws {
        let fixture = try makeFixture()
        defer { fixture.clean() }
        try fixture.write(fixture.package())
        try FileManager.default.createDirectory(at: fixture.layout.minioInstancesDirectoryURL, withIntermediateDirectories: true)
        let credentialsURL = fixture.layout.minioInstancesDirectoryURL.appendingPathComponent("root-credentials.json")
        let data = try JSONEncoder().encode(TestCredentials(accessKey: "vaelen", secretKey: String(repeating: "a", count: 64)))
        try data.write(to: credentialsURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: credentialsURL.path)
        let status = fixture.module.status()
        XCTAssertNil(status.accessKey)
        XCTAssertNil(status.secretKey)
        XCTAssertThrowsError(try fixture.module.start()) {
            XCTAssertEqual($0 as? MinIOModuleError, .validationFailed("Saved MinIO credentials cannot be safely read; the existing file was preserved."))
        }
        XCTAssertEqual(try Data(contentsOf: credentialsURL), data)
    }

    func testLivePinnedSourceBuildAndLoopbackLifecycle() throws {
        guard ProcessInfo.processInfo.environment["VAELEN_MINIO_LIVE_DOWNLOAD"] == "1" else { throw XCTSkip("Set VAELEN_MINIO_LIVE_DOWNLOAD=1 to build and run the pinned MinIO Community release in a disposable support directory.") }
        let fixture = try makeFixture()
        let preserveRoot = ProcessInfo.processInfo.environment["VAELEN_MINIO_LIVE_KEEP_ROOT"] == "1"
        defer { if !preserveRoot { fixture.clean() } }
        let package = try fixture.module.install(requestedVersion: fixture.manifest.version)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: package.executablePath))
        let started = try fixture.module.start()
        let credentials = fixture.layout.minioInstancesDirectoryURL.appendingPathComponent("root-credentials.json")
        XCTAssertTrue(FileManager.default.fileExists(atPath: credentials.path))
        XCTAssertEqual(started.state, .running)
        XCTAssertEqual(started.health, "healthy")
        XCTAssertEqual(started.installedVersion, fixture.manifest.version)
        XCTAssertEqual(started.accessKey, "vaelen")
        XCTAssertEqual(started.secretKey?.count, 64)
        let object = URL(fileURLWithPath: started.dataDirectory).appendingPathComponent("fixture-object.bin")
        try Data("live-object-data".utf8).write(to: object)
        _ = try fixture.module.stop()
        _ = try fixture.module.remove(requestedVersion: fixture.manifest.version)
        XCTAssertEqual(try Data(contentsOf: object), Data("live-object-data".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: credentials.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: URL(fileURLWithPath: started.logPath).path))
    }

    private struct Fixture {
        let root: URL
        let layout: VaelenFilesystemLayout
        let module: MinIOModule
        let manifest: MinIOManifest
        let artifact: URL
        let s3Port: Int
        let consolePort: Int

        func package() -> MinIOPackage {
            let directory = layout.minioPackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
            return MinIOPackage(version: manifest.version, architecture: "arm64", packagePath: directory.path, executablePath: directory.appendingPathComponent("minio").path, sourcePath: layout.minioSourcesDirectoryURL.appendingPathComponent(manifest.version).path, sourceCommit: manifest.sourceCommit, goVersion: manifest.goVersion, installedAt: Date())
        }

        func write(_ package: MinIOPackage) throws {
            let directory = URL(fileURLWithPath: package.packagePath, isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: artifact, to: URL(fileURLWithPath: package.executablePath))
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: package.executablePath)
            try JSONEncoder().encode(package).write(to: directory.appendingPathComponent(".vaelen-package.json"))
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: directory.appendingPathComponent(".vaelen-package.json").path)
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: directory.path)
        }

        func clean() {
            _ = try? module.stop()
            guard FileManager.default.fileExists(atPath: root.path) else { return }
            if let urls = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)?.allObjects as? [URL] {
                for url in urls.reversed() { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
            }
            try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
            try? FileManager.default.removeItem(at: root)
        }
    }

    private struct TestCredentials: Codable, Equatable { let accessKey: String; let secretKey: String }

    private func makeFixture() throws -> Fixture {
        let root = ProcessInfo.processInfo.environment["VAELEN_MINIO_LIVE_ROOT"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-minio-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let artifact = root.appendingPathComponent("fake-minio")
        let source = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
            printf 'minio version \(MinIOModule.defaultVersion)\n'
            exit 0
        fi
        exec /usr/bin/python3 -c 'import http.server,socketserver,sys,threading,time; ports=[sys.argv[i+1].split(":") for i,x in enumerate(sys.argv) if x=="--address" or x=="--console-address"]; H=type("H",(http.server.BaseHTTPRequestHandler,),{"do_GET":lambda self:(self.send_response(200 if self.path.startswith("/minio/health/ready") else 404),self.end_headers()),"log_message":lambda self,*a:None}); servers=[http.server.ThreadingHTTPServer((h,int(p)),H) for h,p in ports]; [threading.Thread(target=s.serve_forever,daemon=True).start() for s in servers]; print("fake-minio-started",flush=True); time.sleep(3600)' "$@"
        """
        try Data(source.utf8).write(to: artifact)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: artifact.path)
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let s3Port = try availablePort()
        var consolePort = try availablePort()
        while consolePort == s3Port { consolePort = try availablePort() }
        return Fixture(root: root, layout: layout, module: MinIOModule(layout: layout, manifest: .community2025_10_15, s3Port: s3Port, consolePort: consolePort), manifest: .community2025_10_15, artifact: artifact, s3Port: s3Port, consolePort: consolePort)
    }

    private func availablePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "MinIOModuleTests", code: 1) }
        defer { close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let bound = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw NSError(domain: "MinIOModuleTests", code: 2) }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        guard named == 0 else { throw NSError(domain: "MinIOModuleTests", code: 3) }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    private func bindLoopbackListener(_ port: Int) throws -> Int32 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw NSError(domain: "MinIOModuleTests", code: 4) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let bound = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { close(descriptor); throw NSError(domain: "MinIOModuleTests", code: 5) }
        guard listen(descriptor, 1) == 0 else { close(descriptor); throw NSError(domain: "MinIOModuleTests", code: 6) }
        return descriptor
    }
}
