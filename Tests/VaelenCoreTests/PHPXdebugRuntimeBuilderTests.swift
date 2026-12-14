import Foundation
import XCTest
@testable import VaelenCore

final class PHPXdebugRuntimeBuilderTests: XCTestCase {
    private var tempDirectories: [URL] = []

    override func tearDown() {
        for directory in tempDirectories {
            try? FileManager.default.removeItem(at: directory)
        }
        tempDirectories = []
        super.tearDown()
    }

    private func makeTempDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("xdebug-builder-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        tempDirectories.append(directory)
        return directory
    }

    private func launchChild(executable: String, arguments: [String]) throws -> OwnedProjectProcess {
        let directory = try makeTempDirectory()
        let log = directory.appendingPathComponent("child.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        defer { try? handle.close() }
        return try OwnedProjectProcess.launch(
            executable: URL(fileURLWithPath: executable),
            arguments: arguments,
            workingDirectory: directory,
            environment: ProcessInfo.processInfo.environment,
            label: "builder wait test child",
            output: handle
        )
    }

    func testBuildWaitTimesOutAndTerminatesChild() throws {
        let child = try launchChild(executable: "/bin/sleep", arguments: ["30"])
        let started = Date()
        XCTAssertThrowsError(try PHPXdebugRuntimeBuilder.waitForBuildChild(child, timeout: 0.3, exitGrace: 5, shouldStop: { false }, progress: {})) { error in
            XCTAssertEqual(error as? PHPXdebugRuntimeBuilder.BuildWaitError, .timedOut)
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
        XCTAssertFalse(child.hasLiveOwnedDescendants)
    }

    func testBuildWaitReturnsChildExitStatus() throws {
        let child = try launchChild(executable: "/bin/sh", arguments: ["-c", "exit 7"])
        let status = try PHPXdebugRuntimeBuilder.waitForBuildChild(child, timeout: 10, exitGrace: 5, shouldStop: { false }, progress: {})
        XCTAssertEqual(status, 7)
    }

    func testBuildWaitTerminatesLingeringDescendantAfterRootExit() throws {
        let child = try launchChild(executable: "/bin/sh", arguments: ["-c", "sleep 30 & exit 3"])
        let started = Date()
        let status = try PHPXdebugRuntimeBuilder.waitForBuildChild(child, timeout: 10, exitGrace: 0.5, shouldStop: { false }, progress: {})
        XCTAssertEqual(status, 3)
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
        XCTAssertFalse(child.hasLiveOwnedDescendants)
    }

    func testBuildWaitReturnsAfterStopRequest() throws {
        let child = try launchChild(executable: "/bin/sleep", arguments: ["30"])
        let stopTime = Date().addingTimeInterval(0.3)
        let started = Date()
        let status = try PHPXdebugRuntimeBuilder.waitForBuildChild(child, timeout: 30, exitGrace: 5, shouldStop: { Date() >= stopTime }, progress: {})
        XCTAssertEqual(status, 143)
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
    }

    func testValidationTimesOutForHangingBinary() throws {
        let directory = try makeTempDirectory()
        let script = directory.appendingPathComponent("php")
        try "#!/bin/sh\nsleep 30\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        let paths = PHPXdebugRuntimePaths(directory: directory, cli: script, fpm: script, module: directory.appendingPathComponent("xdebug.so"))
        let started = Date()
        XCTAssertThrowsError(try PHPXdebugRuntimeBuilder.validate(paths, version: "8.4.24", timeout: 0.3)) { error in
            XCTAssertTrue(String(describing: error).contains("timed out"), "unexpected error: \(error)")
        }
        XCTAssertLessThan(Date().timeIntervalSince(started), 15)
    }

    func testBuildToolResourcesResolveInModuleBundle() {
        XCTAssertNotNil(PHPXdebugRuntimeBuilder.buildToolResource("spc", in: Bundle.module))
        XCTAssertNotNil(PHPXdebugRuntimeBuilder.buildToolResource("pkgconf", in: Bundle.module))
    }

    func testBuildToolResourcesResolveInFlattenedBundleLayout() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("xdebug-tools-flat-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["spc", "pkgconf"] {
            let source = try XCTUnwrap(PHPXdebugRuntimeBuilder.buildToolResource(name, in: Bundle.module))
            try FileManager.default.copyItem(at: source, to: directory.appendingPathComponent("\(name).tar.gz"))
        }
        let bundle = try XCTUnwrap(Bundle(url: directory))
        XCTAssertNotNil(PHPXdebugRuntimeBuilder.buildToolResource("spc", in: bundle))
        XCTAssertNotNil(PHPXdebugRuntimeBuilder.buildToolResource("pkgconf", in: bundle))
    }
}
