import XCTest
import CryptoKit
import Foundation
@testable import VaelenCore

final class CloudflareTunnelModuleTests: XCTestCase {
    func testOfficialManifestPinsCloudflareArm64Release() {
        XCTAssertEqual(CloudflareTunnelModule.manifest.version, "2026.10.7")
        XCTAssertEqual(CloudflareTunnelModule.manifest.architecture, "arm64")
        XCTAssertEqual(CloudflareTunnelModule.manifest.artifactSHA256, "3586ccf397e98e5f437e60e7c307ca6ac463e110580503af8bb8e6f9ebf831bd")
        XCTAssertTrue(CloudflareTunnelModule.manifest.artifactURL.absoluteString.contains("cloudflare/cloudflared/releases/download/2026.10.7"))
    }

    func testVerifiedQuickTunnelLifecycleAndEmailRestriction() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let status = try fixture.module.start(projectPath: "/fixture/project", origin: URL(string: "http://example.test")!, allowedEmails: ["Dev@Example.com", "*@example.org"])
        XCTAssertEqual(status.state, .running)
        XCTAssertEqual(status.publicURL, "https://fixture.trycloudflare.com")
        XCTAssertEqual(status.allowedEmails, ["*@example.org", "dev@example.com"])
        XCTAssertEqual(status.projectPath, "/fixture/project")
        let output = try String(contentsOfFile: status.logPath, encoding: .utf8)
        XCTAssertTrue(output.contains("--http-host-header example.test"))
        XCTAssertEqual(try JSONDecoder().decode(CloudflareTunnelPackage.self, from: Data(contentsOf: fixture.layout.packagesDirectoryURL.appendingPathComponent("cloudflared/.vaelen-cloudflared.json"))).artifactSHA256, fixture.manifest.artifactSHA256)
        XCTAssertEqual(try fixture.module.stop().state, .stopped)
        XCTAssertEqual(fixture.module.status().state, .stopped)
    }

    func testStartedAtIsSetWhileRunningAndClearedOnStop() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let before = Date()
        let status = try fixture.module.start(projectPath: "/fixture/project", origin: URL(string: "http://example.test")!)
        let startedAt = try XCTUnwrap(status.startedAt)
        XCTAssertGreaterThanOrEqual(startedAt, before)
        XCTAssertLessThanOrEqual(startedAt, Date())
        XCTAssertEqual(fixture.module.status().startedAt, startedAt)
        let stopped = try fixture.module.stop()
        XCTAssertNil(stopped.startedAt)
        XCTAssertNil(fixture.module.status().startedAt)
    }

    func testChecksumMismatchDoesNotInstallPackage() throws {
        let fixture = try makeFixture(expectedHash: String(repeating: "0", count: 64))
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        XCTAssertThrowsError(try fixture.module.start(projectPath: "/fixture/project", origin: URL(string: "http://example.test")!)) {
            XCTAssertEqual($0 as? CloudflareTunnelError, .packageVerificationFailed)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.layout.packagesDirectoryURL.appendingPathComponent("cloudflared").path))
    }

    func testRejectsUnsafeOriginsAndInvalidEmailsBeforeDownloading() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        XCTAssertThrowsError(try fixture.module.start(projectPath: "/fixture/project", origin: URL(string: "https://user:secret@example.test/path")!)) {
            XCTAssertEqual($0 as? CloudflareTunnelError, .invalidOrigin)
        }
        XCTAssertThrowsError(try fixture.module.start(projectPath: "/fixture/project", origin: URL(string: "http://example.test")!, allowedEmails: ["no-at-sign"])) {
            XCTAssertEqual($0 as? CloudflareTunnelError, .invalidEmail("no-at-sign"))
        }
        XCTAssertEqual(fixture.downloader.downloads, 0)
    }

    func testStopRejectsWhilePackageInstallationIsInProgress() throws {
        let fixture = try makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let downloadEntered = DispatchSemaphore(value: 0)
        let continueDownload = DispatchSemaphore(value: 0)
        let downloader = BlockingDownloader(archive: fixture.downloader.archive, entered: downloadEntered, continuation: continueDownload)
        let module = CloudflareTunnelModule(layout: fixture.layout, manifest: fixture.manifest, downloader: downloader)
        let startFinished = DispatchSemaphore(value: 0)
        let startSucceeded = StartSuccess()
        DispatchQueue.global().async {
            startSucceeded.set((try? module.start(projectPath: "/fixture/project", origin: URL(string: "http://example.test")!)) != nil)
            startFinished.signal()
        }
        XCTAssertEqual(downloadEntered.wait(timeout: .now() + 2), .success)
        XCTAssertThrowsError(try module.stop()) { error in
            XCTAssertEqual(error as? CloudflareTunnelError, .startupInProgress)
        }
        XCTAssertEqual(module.status().state, .starting)
        continueDownload.signal()
        XCTAssertEqual(startFinished.wait(timeout: .now() + 5), .success)
        XCTAssertTrue(startSucceeded.value)
        XCTAssertEqual(try module.stop().state, .stopped)
    }

    func testRetryRetainsAndCleansDescendantsAfterLauncherExits() throws {
        let fixture = try makeFixture(persistentWorker: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = try fixture.module.start(projectPath: "/fixture/project", origin: URL(string: "http://example.test")!)
        let workerPIDFile = fixture.layout.rootURL.appendingPathComponent("runtime/cloudflared-home/worker.pid")
        var workerPIDValue: Int32?
        let workerDeadline = Date().addingTimeInterval(2)
        while workerPIDValue == nil && Date() < workerDeadline {
            workerPIDValue = try? Int32(String(contentsOfFile: workerPIDFile.path, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines))
            if workerPIDValue == nil { usleep(20_000) }
        }
        let workerPID = try XCTUnwrap(workerPIDValue)
        XCTAssertEqual(kill(workerPID, 0), 0)
        XCTAssertEqual(kill(try XCTUnwrap(first.pid), SIGKILL), 0)
        let failureDeadline = Date().addingTimeInterval(2)
        while Date() < failureDeadline && fixture.module.status().state != .failed { usleep(20_000) }
        XCTAssertEqual(fixture.module.status().state, .failed)
        XCTAssertEqual(kill(workerPID, 0), 0)

        let second = try fixture.module.start(projectPath: "/fixture/project", origin: URL(string: "http://example.test")!)
        XCTAssertEqual(second.state, .running)
        XCTAssertNotEqual(second.pid, first.pid)
        XCTAssertEqual(kill(workerPID, 0), -1, "retry must stop the previous tunnel's exact process group before replacing its owner")
        XCTAssertEqual(try fixture.module.stop().state, .stopped)
    }

    private struct Fixture {
        let root: URL
        let layout: VaelenFilesystemLayout
        let module: CloudflareTunnelModule
        let manifest: CloudflareTunnelManifest
        let downloader: FixtureDownloader
    }

    private final class DownloadCounter: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        func increment() { lock.lock(); value += 1; lock.unlock() }
        func read() -> Int { lock.lock(); defer { lock.unlock() }; return value }
    }

    private final class StartSuccess: @unchecked Sendable {
        private let lock = NSLock()
        private var result = false
        var value: Bool { lock.lock(); defer { lock.unlock() }; return result }
        func set(_ value: Bool) { lock.lock(); result = value; lock.unlock() }
    }

    private struct FixtureDownloader: CloudflareTunnelDownloader {
        let archive: URL
        let counter: DownloadCounter
        var downloads: Int { counter.read() }
        func download(_ source: URL, to destination: URL) throws {
            counter.increment()
            try FileManager.default.copyItem(at: archive, to: destination)
        }
    }

    private struct BlockingDownloader: CloudflareTunnelDownloader {
        let archive: URL
        let entered: DispatchSemaphore
        let continuation: DispatchSemaphore

        func download(_ source: URL, to destination: URL) throws {
            entered.signal()
            continuation.wait()
            try FileManager.default.copyItem(at: archive, to: destination)
        }
    }

    func testTunnelProcessSurvivesOutputAfterStartReturns() throws {
        let fixture = try makeFixture(chattyAfterStart: true)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let status = try fixture.module.start(projectPath: "/fixture/project", origin: URL(string: "http://example.test")!)
        XCTAssertEqual(status.state, .running)
        Thread.sleep(forTimeInterval: 3.5)
        XCTAssertEqual(fixture.module.status().state, .running)
        XCTAssertEqual(fixture.module.status().publicURL, "https://fixture.trycloudflare.com")
        XCTAssertEqual(try fixture.module.stop().state, .stopped)
        XCTAssertEqual(fixture.module.status().state, .stopped)
        XCTAssertNil(fixture.module.status().publicURL)
    }

    private func makeFixture(expectedHash: String? = nil, persistentWorker: Bool = false, chattyAfterStart: Bool = false) throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-cloudflare-test-\(UUID().uuidString)", isDirectory: true)
        let release = root.appendingPathComponent("release", isDirectory: true)
        try FileManager.default.createDirectory(at: release, withIntermediateDirectories: true)
        let executable = release.appendingPathComponent("cloudflared")
        let workerSetup = persistentWorker ? "/usr/bin/perl -e '$SIG{TERM} = \"IGNORE\"; open my $f, \">\", \"$ENV{HOME}/worker.pid\" or die; print $f $$; close $f; sleep 30' &" : ""
        let script = """
        #!/bin/sh
        if [ "$1" = "--version" ]; then
            printf 'cloudflared version fixture-1\n'
            exit 0
        fi
        \(workerSetup)
        printf 'args:%s\n' "$*"
        printf 'https://fixture.'
        sleep 0.05
        printf 'trycloudflare.com\n'
        \(chattyAfterStart ? "sleep 2\n        printf 'late-line\\n'" : "")
        trap 'exit 0' TERM
        while true; do sleep 1; done
        """
        try Data(script.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
        let archive = root.appendingPathComponent("cloudflared.tgz")
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", release.path, "cloudflared"]
        try tar.run()
        tar.waitUntilExit()
        XCTAssertEqual(tar.terminationStatus, 0)
        let data = try Data(contentsOf: archive)
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        let manifest = CloudflareTunnelManifest(version: "fixture-1", architecture: "arm64", artifactURL: archive, artifactSHA256: expectedHash ?? hash)
        let downloader = FixtureDownloader(archive: archive, counter: DownloadCounter())
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        return Fixture(root: root, layout: layout, module: CloudflareTunnelModule(layout: layout, manifest: manifest, downloader: downloader), manifest: manifest, downloader: downloader)
    }
}
