import XCTest
import Darwin
@testable import VaelenCore

final class OwnedChildProcessTests: XCTestCase {
    private final class ConcurrentResults: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [Bool] = []
        func append(_ value: Bool) { lock.lock(); values.append(value); lock.unlock() }
        var snapshot: [Bool] { lock.lock(); defer { lock.unlock() }; return values }
    }

    func testOwnedLiveChildStopsAndSimilarUnrelatedChildSurvives() throws {
        let owned = try launchSleep()
        let unrelated = try launchSleep()
        defer { _ = kill(unrelated.processIdentifier, SIGKILL) }
        XCTAssertTrue(owned.isRunningAndReapedIfExited())
        XCTAssertTrue(unrelated.process.isRunning)

        XCTAssertTrue(owned.terminateAndWait(timeout: 2))
        XCTAssertFalse(owned.isRunningAndReapedIfExited())
        XCTAssertFalse(owned.process.isRunning)
        XCTAssertTrue(unrelated.process.isRunning, "same-executable unrelated child must not be signaled")
    }

    func testAlreadyExitedChildIsReapedAndReportedStopped() throws {
        let child = try OwnedChildProcess.launch(executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], label: "test exited child")
        for _ in 0..<100 where child.process.isRunning { usleep(10_000) }
        XCTAssertFalse(child.isRunningAndReapedIfExited())
        XCTAssertEqual(child.process.terminationStatus, 0)
        XCTAssertTrue(child.terminateAndWait(timeout: 0.1), "stopping an already-exited child must not wait again")
        XCTAssertFalse(child.isRunningAndReapedIfExited())
    }

    func testStopWithTerminationHandlerAndPipedOutputCompletesOnceAcrossRepeatedReap() throws {
        let output = Pipe()
        let child = try OwnedChildProcess.launch(
            executable: URL(fileURLWithPath: "/bin/sleep"),
            arguments: ["30"],
            label: "handler and pipe fixture",
            output: output
        )
        let terminated = expectation(description: "Foundation termination handler")
        terminated.expectedFulfillmentCount = 1
        terminated.assertForOverFulfill = true
        child.process.terminationHandler = { _ in terminated.fulfill() }

        let group = DispatchGroup()
        let results = ConcurrentResults()
        for _ in 0..<4 {
            group.enter()
            DispatchQueue.global().async {
                results.append(child.terminateAndWait(timeout: 2))
                group.leave()
            }
        }
        XCTAssertEqual(group.wait(timeout: .now() + 3), .success)
        XCTAssertEqual(results.snapshot, [true, true, true, true])
        wait(for: [terminated], timeout: 2)
        XCTAssertEqual(child.process.terminationReason, .uncaughtSignal)
        XCTAssertFalse(child.isRunningAndReapedIfExited())
        XCTAssertTrue(child.terminateAndWait(timeout: 0.1))
        XCTAssertFalse(child.process.isRunning)
        output.fileHandleForReading.closeFile()
    }

    func testUnresponsiveOwnedChildReturnsBoundedFailureAndRemainsObservable() throws {
        let child = try OwnedChildProcess.launch(
            executable: URL(fileURLWithPath: "/usr/bin/perl"),
            arguments: ["-e", "$SIG{TERM} = 'IGNORE'; $|=1; print \"ready\\n\"; sleep 30"],
            label: "test stubborn child",
            output: FileHandle.nullDevice
        )
        defer { _ = kill(child.processIdentifier, SIGKILL) }
        usleep(200_000) // let Perl install its SIGTERM handler before signaling
        XCTAssertTrue(child.isRunningAndReapedIfExited())
        let began = Date()
        XCTAssertFalse(child.terminateAndWait(timeout: 0.2))
        XCTAssertLessThan(Date().timeIntervalSince(began), 1.5)
        XCTAssertTrue(child.isRunningAndReapedIfExited(), "timeout must not be reported as stopped")
    }

    func testForegroundFPMFixtureStopsWorkerAndReleasesUnixSocket() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vln-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let socketPath = root.appendingPathComponent("php-fpm.sock").path
        let workerFile = root.appendingPathComponent("worker.pid").path
        let script = #"""
import os, signal, socket, subprocess, sys, time
sockpath, workerfile = sys.argv[1], sys.argv[2]
listener = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
listener.bind(sockpath); listener.listen(1)
worker = subprocess.Popen(['/bin/sleep', '30'])
open(workerfile, 'w').write(str(worker.pid))
def shutdown(signum, frame):
    worker.terminate(); worker.wait(timeout=2)
    listener.close(); os.unlink(sockpath); sys.exit(0)
signal.signal(signal.SIGQUIT, shutdown)
while True: time.sleep(1)
"""#
        let master = try OwnedChildProcess.launch(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", script, socketPath, workerFile], label: "PHP-FPM foreground fixture")
        defer { _ = master.terminateAndWait(timeout: 2, signal: SIGKILL, waitForDescendants: true) }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: workerFile) { usleep(20_000) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: socketPath), "foreground master must own its Unix listening socket")
        let workerPID = try XCTUnwrap(Int32(String(contentsOfFile: workerFile, encoding: .utf8)))
        XCTAssertEqual(kill(workerPID, 0), 0, "master-created worker must be live before shutdown")

        XCTAssertTrue(master.terminateAndWait(timeout: 3, signal: SIGQUIT, waitForDescendants: true))
        XCTAssertFalse(master.process.isRunning)
        XCTAssertFalse(FileManager.default.fileExists(atPath: socketPath), "master must release its Unix socket on graceful shutdown")
        XCTAssertEqual(kill(workerPID, 0), -1, "master-created worker must be gone after successful shutdown")
    }

    func testOwnedProjectProcessRedirectsOutputToFileAndWaitsForGroupExit() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("owned-process-output-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let outputURL = root.appendingPathComponent("build.log")
        XCTAssertTrue(FileManager.default.createFile(atPath: outputURL.path, contents: nil))
        let output = try FileHandle(forWritingTo: outputURL)
        let child = try OwnedProjectProcess.launch(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "printf stdout; printf stderr >&2"], workingDirectory: root, environment: ProcessInfo.processInfo.environment, label: "owned file output fixture", output: output)

        XCTAssertEqual(child.waitUntilExit(), 0)
        try output.close()
        XCTAssertEqual(try String(contentsOf: outputURL, encoding: .utf8), "stdoutstderr")
    }

    func testOwnedProjectProcessInheritsOnlyStandardDescriptors() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("owned-process-fds-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let leaked = Pipe()
        defer { try? leaked.fileHandleForReading.close(); try? leaked.fileHandleForWriting.close() }
        let outputURL = root.appendingPathComponent("fds.log")
        XCTAssertTrue(FileManager.default.createFile(atPath: outputURL.path, contents: nil))
        let output = try FileHandle(forWritingTo: outputURL)
        let probe = "for fd in 0 1 2 \(leaked.fileHandleForReading.fileDescriptor) \(leaked.fileHandleForWriting.fileDescriptor); do if { true <&$fd; } 2>/dev/null || { true >&$fd; } 2>/dev/null; then printf 'open:%s\\n' $fd; fi; done"
        let child = try OwnedProjectProcess.launch(executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", probe], workingDirectory: root, environment: ProcessInfo.processInfo.environment, label: "descriptor inheritance fixture", output: output)

        XCTAssertEqual(child.waitUntilExit(), 0)
        try output.close()
        let open = try String(contentsOf: outputURL, encoding: .utf8).split(separator: "\n").map(String.init)
        XCTAssertEqual(open, ["open:0", "open:1", "open:2"])
    }

    func testXdebugShutdownEscalatesToSignalOwnedDescendants() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xdebug-shutdown-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let childPIDFile = root.appendingPathComponent("child.pid")
        let readyFile = root.appendingPathComponent("child.ready")
        let script = #"""
import subprocess, sys, time
child = subprocess.Popen(['/usr/bin/perl', '-e', '$SIG{TERM} = "IGNORE"; open my $f, ">", $ARGV[0] or die; print $f "ready"; close $f; sleep 30', sys.argv[2]])
while not __import__('os').path.exists(sys.argv[2]): time.sleep(0.01)
open(sys.argv[1], 'w').write(str(child.pid))
while True: time.sleep(1)
"""#
        let (master, outputHandle) = try OwnedProjectProcess.launch(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", script, childPIDFile.path, readyFile.path], workingDirectory: root, environment: ProcessInfo.processInfo.environment, label: "Xdebug build shutdown fixture")
        defer {
            _ = master.terminateAndWait(timeout: 2, signal: SIGKILL)
            outputHandle.closeFile()
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: childPIDFile.path) { usleep(20_000) }
        let workerPID = try XCTUnwrap(Int32(String(contentsOfFile: childPIDFile.path, encoding: .utf8)))
        XCTAssertEqual(kill(workerPID, 0), 0)
        let unrelated = try launchSleep()
        defer { _ = kill(unrelated.processIdentifier, SIGKILL) }

        XCTAssertTrue(master.terminateAndWait(timeout: 3, signal: SIGTERM))
        XCTAssertEqual(kill(workerPID, 0), -1, "SIGKILL escalation must stop the exact captured descendant")
        XCTAssertTrue(unrelated.process.isRunning, "shutdown must not signal a similar unrelated child outside its process group")
    }

    func testXdebugShutdownWaitsForDescendantSpawnedByTerminationHandler() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("xdebug-shutdown-handler-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let childPIDFile = root.appendingPathComponent("child.pid")
        let readyFile = root.appendingPathComponent("ready")
        let script = #"""
import signal, subprocess, sys, time
def shutdown(signum, frame):
    child = subprocess.Popen(['/usr/bin/perl', '-e', '$SIG{TERM} = "IGNORE"; sleep 30'])
    open(sys.argv[1], 'w').write(str(child.pid))
    raise SystemExit(0)
signal.signal(signal.SIGTERM, shutdown)
open(sys.argv[2], 'w').write('ready')
while True: time.sleep(1)
"""#
        let (master, outputHandle) = try OwnedProjectProcess.launch(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", script, childPIDFile.path, readyFile.path], workingDirectory: root, environment: ProcessInfo.processInfo.environment, label: "Xdebug shutdown handler fixture")
        defer {
            _ = master.terminateAndWait(timeout: 2, signal: SIGKILL)
            outputHandle.closeFile()
        }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: readyFile.path) { usleep(20_000) }

        XCTAssertTrue(master.terminateAndWait(timeout: 3, signal: SIGTERM))
        let workerPID = try XCTUnwrap(Int32(String(contentsOfFile: childPIDFile.path, encoding: .utf8)))
        XCTAssertEqual(kill(workerPID, 0), -1)
    }

    func testProjectDevProcessCapturesOutputAndStopsOwnedDescendants() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-dev-process-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let childPIDFile = root.appendingPathComponent("child.pid")
        let script = #"""
import signal, subprocess, sys, time
child = subprocess.Popen(['/bin/sleep', '30'])
open(sys.argv[1], 'w').write(str(child.pid))
print('Vite server ready', flush=True)
signal.signal(signal.SIGTERM, lambda signum, frame: sys.exit(0))
while True: time.sleep(1)
"""#
        let (child, outputHandle) = try OwnedProjectProcess.launch(executable: URL(fileURLWithPath: "/usr/bin/python3"), arguments: ["-c", script, childPIDFile.path], workingDirectory: root, environment: ProcessInfo.processInfo.environment, label: "project command fixture")
        let session = ProjectDevProcessSession(projectID: ProjectID(), projectName: "Fixture", projectPath: root.path, command: .vite, workingDirectory: root.path, child: child, outputHandle: outputHandle)
        defer { _ = session.stop() }
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: childPIDFile.path) { usleep(20_000) }
        usleep(100_000)
        let workerPID = try XCTUnwrap(Int32(String(contentsOf: childPIDFile, encoding: .utf8)))
        let running = session.snapshot()
        XCTAssertTrue(running.output.contains("Vite server ready"))
        XCTAssertEqual(running.processIdentifier, child.processIdentifier)
        XCTAssertEqual(kill(workerPID, 0), 0)
        XCTAssertEqual(kill(child.processIdentifier, SIGKILL), 0)
        usleep(100_000)
        let failed = session.snapshot()
        XCTAssertEqual(failed.state, .failed)
        XCTAssertEqual(failed.processIdentifier, nil)
        XCTAssertTrue(failed.detail?.contains("child process is still running") == true, "Unexpected post-exit snapshot: \(String(describing: failed.detail)); descendants live: \(child.hasLiveOwnedDescendants)")
        XCTAssertEqual(child.terminationStatus, 137)
        XCTAssertEqual(kill(child.processIdentifier, 0), 0, "The exited leader must remain waitable while a descendant pins its process group")
        XCTAssertTrue(session.stop(), "Stop must clean up a child left behind after the root command is killed externally; remaining descendants: \(child.hasLiveOwnedDescendants)")
        XCTAssertEqual(session.snapshot().state, .stopped)
        XCTAssertEqual(kill(child.processIdentifier, 0), -1)
        XCTAssertEqual(kill(workerPID, 0), -1)
    }

    func testProjectDevProcessDrainsOutputAfterFastCommandExits() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("project-fast-command-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (child, outputHandle) = try OwnedProjectProcess.launch(executable: URL(fileURLWithPath: "/usr/bin/printf"), arguments: ["final-output"], workingDirectory: directory, environment: ProcessInfo.processInfo.environment, label: "fast project command fixture")
        let session = ProjectDevProcessSession(projectID: ProjectID(), projectName: "Fixture", projectPath: directory.path, command: .vite, workingDirectory: directory.path, child: child, outputHandle: outputHandle)
        usleep(100_000)
        let snapshot = session.snapshot()
        XCTAssertEqual(snapshot.state, .exited)
        XCTAssertTrue(snapshot.outputComplete)
        XCTAssertEqual(snapshot.output, "final-output")
    }

    private func launchSleep() throws -> OwnedChildProcess {
        try OwnedChildProcess.launch(executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["30"], label: "test sleep")
    }
}
