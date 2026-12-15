import Foundation
import XCTest
@testable import VaelenCore

final class PHPReleaseAssetsTests: XCTestCase {
    func testVaelenBuiltPhp84InstallsFromLocalReleaseServerWithoutDownloadCache() throws {
        try assertReleaseInstall(version: "8.4.28")
    }

    func testVaelenBuiltPhp85InstallsFromLocalReleaseServerWithoutDownloadCache() throws {
        try assertReleaseInstall(version: "8.5.13")
    }

    private func assertReleaseInstall(version: String) throws {
        let releaseFolder = Self.repositoryRoot.appendingPathComponent(".build/php-release/php-\(version)", isDirectory: true)
        guard FileManager.default.fileExists(atPath: releaseFolder.appendingPathComponent("php-\(version)-cli-macos-aarch64.tar.gz").path),
              FileManager.default.fileExists(atPath: releaseFolder.appendingPathComponent("php-\(version)-fpm-macos-aarch64.tar.gz").path) else {
            throw XCTSkip("Release folder for PHP \(version) is not packaged under .build/php-release.")
        }
        let root = URL(fileURLWithPath: "/private/var/tmp/vaelen-release-\(UUID().uuidString.prefix(8))", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true), logsDirectoryURL: root.appendingPathComponent("logs", isDirectory: true))
        try FileManager.default.createDirectory(at: layout.configurationDirectoryURL, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let catalogURL = try XCTUnwrap(Bundle.module.url(forResource: "php-catalog", withExtension: "json"))
        let server = try ReleaseFileServer(directory: Self.repositoryRoot.appendingPathComponent(".build/php-release", isDirectory: true))
        defer { server.stop() }
        let baseURL = server.baseURL.appendingPathComponent("php-\(version)", isDirectory: true)
        let location = FilePHPManifestLocation(manifestURL: catalogURL, baseURL: baseURL)
        let module = PHPModule(layout: layout, location: location, includesBundledCatalog: false)
        let package = try module.install(requestedVersion: version)
        let cli = URL(fileURLWithPath: package.cliPath)
        XCTAssertTrue(FileManager.default.fileExists(atPath: cli.path))
        let process = Process()
        process.executableURL = cli
        process.arguments = ["-m"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let modules = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        XCTAssertEqual(process.terminationStatus, 0)
        XCTAssertTrue(modules.lowercased().contains("pdo_sqlite"), "Installed PHP \(version) must carry pdo_sqlite:\n\(modules)")
        XCTAssertTrue(modules.lowercased().contains("sqlite3"), "Installed PHP \(version) must carry sqlite3:\n\(modules)")
    }

    private static var repositoryRoot: URL {
        URL(fileURLWithPath: #filePath, isDirectory: false)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
    }
}

private final class ReleaseFileServer: @unchecked Sendable {
    let baseURL: URL
    private let process: Process

    init(directory: URL) throws {
        var lastError: Error?
        var started: Process?
        var chosenPort = 0
        for _ in 0..<20 {
            let port = Int.random(in: 20000...40000)
            let candidate = Process()
            candidate.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            candidate.arguments = ["-m", "http.server", String(port), "--bind", "127.0.0.1", "--directory", directory.path]
            candidate.standardOutput = Pipe()
            candidate.standardError = Pipe()
            do {
                try candidate.run()
            } catch {
                lastError = error
                continue
            }
            if Self.waitForPort(port) {
                started = candidate
                chosenPort = port
                break
            }
            candidate.terminate()
            candidate.waitUntilExit()
        }
        guard let started, chosenPort != 0 else { throw lastError ?? CocoaError(.fileNoSuchFile) }
        process = started
        baseURL = URL(string: "http://127.0.0.1:\(chosenPort)")!
    }

    func stop() {
        process.terminate()
        process.waitUntilExit()
    }

    private static func waitForPort(_ port: Int) -> Bool {
        func canConnect() -> Bool {
            var hints = addrinfo()
            hints.ai_socktype = SOCK_STREAM
            var result: UnsafeMutablePointer<addrinfo>?
            guard getaddrinfo("127.0.0.1", String(port), &hints, &result) == 0, let result else { return false }
            defer { freeaddrinfo(result) }
            let fd = socket(result.pointee.ai_family, result.pointee.ai_socktype, result.pointee.ai_protocol)
            guard fd >= 0 else { return false }
            defer { close(fd) }
            return connect(fd, result.pointee.ai_addr, socklen_t(result.pointee.ai_addrlen)) == 0
        }
        for _ in 0..<50 {
            if canConnect() { return true }
            Thread.sleep(forTimeInterval: 0.1)
        }
        return false
    }
}
