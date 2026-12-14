import Darwin
import Foundation
import XCTest
@testable import VaelenCore
@testable import VaelenIPC
@testable import VaelenDaemonSupport

final class ProjectDevProcessesIntegrationTests: XCTestCase {
    func testViteRunsWithProjectNodeCapturesOutputAndReportsExternalExit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-processes-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = root.appendingPathComponent("shop", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let fakeBin = root.appendingPathComponent("node-bin", isDirectory: true)
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support.appendingPathComponent("state", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: fakeBin, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let pidFile = root.appendingPathComponent("worker.pid")
        let fixture = projectRoot.appendingPathComponent("dev-fixture.py")
        try Data(#"{"scripts":{"dev":"vite"}}"#.utf8).write(to: projectRoot.appendingPathComponent("package.json"))
        try Data(#"""
import subprocess, sys, time
child = subprocess.Popen(['/bin/sleep', '30'])
open(sys.argv[1], 'w').write(str(child.pid))
print('Vite server ready', flush=True)
print('npm arguments: ' + ' '.join(sys.argv[2:]), flush=True)
while True: time.sleep(1)
"""#.utf8).write(to: fixture)
        try writeExecutable("#!/bin/sh\nexit 0\n", to: fakeBin.appendingPathComponent("node"))
        try writeExecutable("#!/bin/sh\nexec /usr/bin/python3 \"$PWD/dev-fixture.py\" '\(pidFile.path)' \"$@\"\n", to: fakeBin.appendingPathComponent("npm"))

        let previousPath = getenv("PATH").map { String(cString: $0) } ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        XCTAssertEqual(setenv("PATH", "\(fakeBin.path):\(previousPath)", 1), 0)
        defer { _ = setenv("PATH", previousPath, 1) }

        let layout = VaelenFilesystemLayout(rootURL: support)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let registry = ProjectRegistry(store: store)
        let project = try await registry.link(path: projectRoot, name: "shop")
        let dispatcher = try CoreRequestDispatcher(
            runtime: CoreRuntime(version: "test", pid: Int32(getpid())),
            registry: registry,
            serviceIntents: ServiceIntentStore(url: layout.stateDirectoryURL.appendingPathComponent("intents.json")),
            serviceInstances: ServiceInstanceRepository(store: store)
        )
        let selector = try XCTUnwrap(project.id?.rawValue.uuidString)
        async let firstStart = Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .start)
        async let duplicateStart = Self.processSnapshot(dispatcher, selector: projectRoot.path, path: projectRoot.path, action: .start)
        let (started, duplicated) = try await (firstStart, duplicateStart)
        XCTAssertEqual(started.processIdentifier, duplicated.processIdentifier, "Concurrent starts must join the same owned child.")
        let rootPID = try XCTUnwrap(started.processIdentifier)
        var observed = started
        for _ in 0..<100 where !observed.output.contains("Vite server ready") { usleep(20_000); observed = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .inspect) }
        XCTAssertEqual(observed.state, .running, String(describing: observed))
        XCTAssertTrue(observed.output.contains("Vite server ready"), observed.output)
        XCTAssertTrue(observed.output.contains("npm arguments: run dev"), observed.output)
        let childPID = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        XCTAssertEqual(kill(childPID, 0), 0)
        usleep(250_000)
        XCTAssertEqual(kill(rootPID, SIGKILL), 0)

        var failed = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .inspect)
        for _ in 0..<100 where failed.state != .failed { usleep(20_000); failed = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .inspect) }
        XCTAssertEqual(failed.state, .failed)
        XCTAssertNil(failed.processIdentifier)
        XCTAssertTrue(failed.detail?.contains("child process is still running") == true, String(describing: failed.detail))
        let stopped = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .stop)
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertNil(stopped.processIdentifier)
        XCTAssertEqual(kill(childPID, 0), -1)

        let restarted = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .start)
        let restartedRootPID = try XCTUnwrap(restarted.processIdentifier)
        var restartedOutput = restarted
        for _ in 0..<100 where !restartedOutput.output.contains("Vite server ready") { usleep(20_000); restartedOutput = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .inspect) }
        let restartedChildPID = try XCTUnwrap(Int32(String(contentsOf: pidFile, encoding: .utf8)))
        XCTAssertEqual(restartedOutput.state, .running)
        XCTAssertEqual(kill(restartedChildPID, 0), 0)
        usleep(250_000)
        let downRequest = IPCRequest(method: .projectDown, params: .projectEnvironment(.init(selector: selector, workingDirectory: projectRoot.path)))
        let downResponse = await dispatcher.dispatch(downRequest, handshaken: true).response
        guard case .projectActivation(let result)? = downResponse.result else {
            throw NSError(domain: "ProjectDevProcessesIntegrationTests", code: 2, userInfo: [NSLocalizedDescriptionKey: downResponse.error?.message ?? "Project down returned no result."])
        }
        XCTAssertEqual(result.execution.state, .succeeded)
        XCTAssertEqual(kill(restartedRootPID, 0), -1)
        XCTAssertEqual(kill(restartedChildPID, 0), -1)
    }

    func testQueueWorkerUsesProjectsSelectedPHPAndStopsOwnedChild() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("queue-worker-process-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = root.appendingPathComponent("shop", isDirectory: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: support.appendingPathComponent("state", isDirectory: true), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data().write(to: projectRoot.appendingPathComponent("artisan"))

        let version = "8.4.99"
        let packageDirectory = support.appendingPathComponent("packages/php/\(version)", isDirectory: true)
        try FileManager.default.createDirectory(at: packageDirectory, withIntermediateDirectories: true)
        let executable = packageDirectory.appendingPathComponent("php")
        let source = root.appendingPathComponent("php-fixture.c")
        try Data(#"""
#include <stdio.h>
#include <string.h>
#include <unistd.h>
#include <stdlib.h>
int main(int argc, char **argv) {
    if (argc == 2 && strcmp(argv[1], "-v") == 0) { puts("PHP 8.4.99 synthetic queue fixture"); return 0; }
    pid_t child = fork();
    if (child == 0) { execl("/bin/sleep", "sleep", "30", (char *)0); _exit(90); }
    if (child < 0) return 91;
    const char *scan = getenv("PHP_INI_SCAN_DIR");
    printf("queue worker started with PHP 8.4.99; child=%d; ini-scan=%s\\n", child, scan ? scan : "unset");
    for (int i = 1; i < argc; i++) printf("arg=%s\\n", argv[i]);
    fflush(stdout);
    for (;;) sleep(1);
}
"""#.utf8).write(to: source)
        let compiler = Process()
        compiler.executableURL = URL(fileURLWithPath: "/usr/bin/clang")
        compiler.arguments = ["-o", executable.path, source.path]
        compiler.standardOutput = FileHandle.nullDevice
        let compilerErrors = Pipe()
        compiler.standardError = compilerErrors
        try compiler.run()
        let diagnostics = compilerErrors.fileHandleForReading.readDataToEndOfFile()
        compiler.waitUntilExit()
        guard compiler.terminationStatus == 0 else { throw NSError(domain: "ProjectDevProcessesIntegrationTests", code: 3, userInfo: [NSLocalizedDescriptionKey: String(decoding: diagnostics, as: UTF8.self)]) }

        let package = PHPPackage(version: version, architecture: "arm64", packagePath: packageDirectory.path, cliPath: executable.path, fpmPath: executable.path, source: "temporary queue process fixture", cliSHA256: "synthetic", fpmSHA256: "synthetic", installedAt: Date())
        try JSONEncoder().encode(package).write(to: packageDirectory.appendingPathComponent(".vaelen-package.json"))
        let layout = VaelenFilesystemLayout(rootURL: support)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let registry = ProjectRegistry(store: store)
        let project = try await registry.link(path: projectRoot, name: "shop")
        let projectID = try XCTUnwrap(project.id)
        try await registry.setPHPOverride(version, for: projectID)
        let php = PHPModule(layout: layout, location: FilePHPManifestLocation(manifestURL: root.appendingPathComponent("missing-manifest.json")))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: Int32(getpid())), registry: registry, php: php, serviceInstances: ServiceInstanceRepository(store: store))
        let selector = projectID.rawValue.uuidString
        let started = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .start, command: .queueWorker)
        let rootPID = try XCTUnwrap(started.processIdentifier)
        var running = started
        for _ in 0..<100 where !running.output.contains("queue worker started") { usleep(20_000); running = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .inspect, command: .queueWorker) }
        XCTAssertEqual(running.state, .running, String(describing: running))
        XCTAssertTrue(running.output.contains("PHP 8.4.99"), running.output)
        XCTAssertTrue(running.output.contains("ini-scan="), running.output)
        XCTAssertTrue(running.output.contains("artisan"), running.output)
        let childPIDText = try XCTUnwrap(running.output.components(separatedBy: "child=").last?.components(separatedBy: ";").first)
        let childPID = try XCTUnwrap(Int32(childPIDText))
        XCTAssertEqual(kill(childPID, 0), 0)
        usleep(250_000)
        let stopped = try await Self.processSnapshot(dispatcher, selector: selector, path: projectRoot.path, action: .stop, command: .queueWorker)
        XCTAssertEqual(stopped.state, .stopped)
        XCTAssertNil(stopped.processIdentifier)
        XCTAssertEqual(kill(rootPID, 0), -1)
        XCTAssertEqual(kill(childPID, 0), -1)
    }

    private static func processSnapshot(_ dispatcher: CoreRequestDispatcher, selector: String, path: String, action: ProjectDevProcessAction, command: ProjectDevProcessCommand = .vite) async throws -> ProjectDevProcessSnapshot {
        let request = IPCRequest(method: .projectDevProcess, params: .projectDevProcess(.init(selector: selector, workingDirectory: path, command: command, action: action)))
        let response = await dispatcher.dispatch(request, handshaken: true).response
        guard case .projectDevProcess(let result)? = response.result else {
            throw NSError(domain: "ProjectDevProcessesIntegrationTests", code: 1, userInfo: [NSLocalizedDescriptionKey: response.error?.message ?? "Core returned no project process result."])
        }
        return result.process
    }

    private func writeExecutable(_ contents: String, to url: URL) throws {
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
