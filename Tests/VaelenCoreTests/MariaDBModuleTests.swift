import XCTest
import Foundation
import Darwin
@testable import VaelenCore

final class MariaDBModuleTests: XCTestCase {
    func testPinnedManifestDescribesVaelenManagedAppleSiliconRuntime() {
        let manifest = MariaDBManifest.official11_8_9
        XCTAssertEqual(manifest.version, "11.8.9")
        XCTAssertEqual(manifest.minimumMacOS, "15.0")
        XCTAssertEqual(manifest.bottles.count, 3)
        XCTAssertEqual(manifest.bottles.map(\.formula), ["mariadb@11.8", "openssl@4", "pcre2"])
        XCTAssertTrue(manifest.bottles.allSatisfy { $0.sha256.count == 64 })
        XCTAssertTrue(manifest.bottles.allSatisfy { $0.artifactURL.host == "ghcr.io" })
    }

    func testPinnedBottleInstallAndServiceLifecycle() throws {
        let environment = ProcessInfo.processInfo.environment
        let useRegistry = environment["VAELEN_MARIADB_LIVE_DOWNLOAD"] == "1"
        guard useRegistry || environment["VAELEN_MARIADB_BOTTLES"] != nil else {
            throw XCTSkip("Set VAELEN_MARIADB_BOTTLES for local bottles or VAELEN_MARIADB_LIVE_DOWNLOAD=1 for the official registry.")
        }
        let root = URL(fileURLWithPath: "/private/tmp/vm-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let port = try availablePort()
        let downloader: any MariaDBArtifactDownloader = useRegistry
            ? SystemMariaDBArtifactDownloader()
            : BottleDirectoryDownloader(directory: URL(fileURLWithPath: environment["VAELEN_MARIADB_BOTTLES"]!))
        let module = MariaDBModule(layout: layout, downloader: downloader, port: port)
        let package = try module.install(requestedVersion: MariaDBModule.defaultVersion)
        let metadata = try Data(contentsOf: URL(fileURLWithPath: package.packagePath).appendingPathComponent(".vaelen-package.json"))
        XCTAssertEqual(try JSONDecoder().decode(MariaDBPackage.self, from: metadata), package)
        XCTAssertEqual(package.packagePath, layout.mariaDBPackagesDirectoryURL.resolvingSymlinksInPath().appendingPathComponent(package.version).standardizedFileURL.path)
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: package.serverPath))
        XCTAssertEqual(module.status().state, .installed)
        let started = try module.start()
        XCTAssertEqual(started.state, .running)
        XCTAssertEqual(started.health, "healthy")
        XCTAssertEqual(started.port, port)
        let stopped = try module.stop()
        XCTAssertEqual(stopped.state, .stopped)
        let dataMarker = URL(fileURLWithPath: stopped.dataDirectory).appendingPathComponent("mysql", isDirectory: true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataMarker.path))
        XCTAssertTrue(try module.remove(requestedVersion: MariaDBModule.defaultVersion).isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataMarker.path))
    }

    func testChecksumMismatchLeavesNoInstalledPackage() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-mariadb-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let module = MariaDBModule(layout: layout, downloader: InvalidArtifactDownloader())
        XCTAssertThrowsError(try module.install(requestedVersion: MariaDBModule.defaultVersion)) {
            XCTAssertEqual($0 as? MariaDBModuleError, .verificationFailed("The mariadb@11.8 package checksum did not match its pinned release digest."))
        }
        XCTAssertTrue(module.installedVersions().isEmpty)
        XCTAssertEqual(module.status().state, .notInstalled)
    }
}

private struct BottleDirectoryDownloader: MariaDBArtifactDownloader {
    let directory: URL
    func download(_ source: URL, repository: String, to destination: URL) throws {
        let name: String
        switch repository {
        case "mariadb/11.8": name = "mariadb-11.8.9-arm64-sequoia.bottle.tar.gz"
        case "openssl/4": name = "openssl-4.tar.gz"
        case "pcre2": name = "pcre2.tar.gz"
        default: throw MariaDBModuleError.validationFailed("Unexpected package repository: \(repository)")
        }
        try FileManager.default.copyItem(at: directory.appendingPathComponent(name), to: destination)
    }
}

private func availablePort() throws -> Int {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw NSError(domain: "MariaDBModuleTests", code: 1) }
    defer { close(descriptor) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = 0
    address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
    let bound = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
    guard bound == 0 else { throw NSError(domain: "MariaDBModuleTests", code: 2) }
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let named = withUnsafeMutablePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
    guard named == 0 else { throw NSError(domain: "MariaDBModuleTests", code: 3) }
    return Int(UInt16(bigEndian: address.sin_port))
}

private struct InvalidArtifactDownloader: MariaDBArtifactDownloader {
    func download(_ source: URL, repository: String, to destination: URL) throws {
        try Data("not a package".utf8).write(to: destination)
    }
}
