import XCTest
import Darwin
@testable import VaelenCore

final class CompiledSiteSupervisorTests: XCTestCase {
    private final class FakeBuilder: CompiledSiteBuilding, @unchecked Sendable {
        func build(info: CompiledSiteInfo, projectRoot: URL, artifactURL: URL, output: @escaping @Sendable (String) -> Void, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void) throws -> CompiledBuildOutcome {
            let source = (try? String(contentsOf: projectRoot.appendingPathComponent("src/main.rs"), encoding: .utf8)) ?? ""
            if source.contains("BROKEN") {
                throw CompiledBuildFailure(diagnostics: [.init(file: projectRoot.appendingPathComponent("src/main.rs").path, line: 3, column: 5, message: "expected item")])
            }
            var version = "1"
            if let range = source.range(of: "VERSION="), let end = source[range.upperBound...].firstIndex(where: { !$0.isNumber }) {
                version = String(source[range.upperBound..<end])
            } else if let match = source.range(of: "VERSION=") {
                version = String(source[match.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            let script = """
            #!/usr/bin/python3
            import os, socket
            port = int(os.environ["PORT"])
            listener = socket.socket()
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(("127.0.0.1", port))
            listener.listen(8)
            body = b"build-\(version)"
            while True:
                client, _ = listener.accept()
                try:
                    client.recv(4096)
                    client.sendall(b"HTTP/1.1 200 OK\\r\\nContent-Length: " + str(len(body)).encode() + b"\\r\\nConnection: close\\r\\n\\r\\n" + body)
                except Exception:
                    pass
                client.close()
            """
            try FileManager.default.createDirectory(at: artifactURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(script.utf8).write(to: artifactURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: artifactURL.path)
            output("fake build \(version)\n")
            return CompiledBuildOutcome(toolchain: "fake")
        }
    }

    private final class SigpipeSensitiveBuilder: CompiledSiteBuilding, @unchecked Sendable {
        func build(info: CompiledSiteInfo, projectRoot: URL, artifactURL: URL, output: @escaping @Sendable (String) -> Void, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void) throws -> CompiledBuildOutcome {
            let script = """
            #!/usr/bin/python3
            import os, signal, socket, sys, time
            signal.signal(signal.SIGPIPE, signal.SIG_DFL)
            port = int(os.environ["PORT"])
            listener = socket.socket()
            listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            listener.bind(("127.0.0.1", port))
            listener.listen(8)
            print("server running", flush=True)
            while True:
                client, _ = listener.accept()
                try:
                    client.recv(4096)
                    client.sendall(b"HTTP/1.1 200 OK\\r\\nContent-Length: 7\\r\\nConnection: close\\r\\n\\r\\nbuild-1")
                    print("served", flush=True)
                except Exception:
                    pass
                client.close()
            """
            try FileManager.default.createDirectory(at: artifactURL.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(script.utf8).write(to: artifactURL)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: artifactURL.path)
            return CompiledBuildOutcome(toolchain: "fake")
        }
    }

    private final class RouteRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [(port: Int?, body: String?)] = []
        func record(port: Int?, body: String?) {
            lock.lock(); calls.append((port, body)); lock.unlock()
        }
        var last: (port: Int?, body: String?)? {
            lock.lock(); defer { lock.unlock() }; return calls.last
        }
        var all: [(port: Int?, body: String?)] {
            lock.lock(); defer { lock.unlock() }; return calls
        }
    }

    private struct Fixture {
        let root: URL
        let layout: VaelenFilesystemLayout
        let supervisor: CompiledSiteSupervisor
        let recorder: RouteRecorder
        let projectID: ProjectID
        let port: Int
        var sourceURL: URL { root.appendingPathComponent("src/main.rs") }
    }

    private func makeFixture(source: String = "VERSION=1\nfn main() {}\n") async throws -> Fixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-compiled-sup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
        try Data("[package]\nname = \"fake-app\"\nversion = \"0.1.0\"\n".utf8).write(to: root.appendingPathComponent("Cargo.toml"))
        try Data(source.utf8).write(to: root.appendingPathComponent("src/main.rs"))
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let recorder = RouteRecorder()
        let supervisor = CompiledSiteSupervisor(layout: layout, rust: RustToolchainManager(layout: layout), go: GoToolchainManager(layout: layout), builders: [.rust: FakeBuilder(), .go: FakeBuilder()], editorScheme: { "vscode" })
        let projectID = ProjectID()
        let port = try XCTUnwrap(VaelenLoopbackPort.freePort())
        await supervisor.setRouteSink { _, port, body in
            recorder.record(port: port, body: body)
            return true
        }
        return Fixture(root: root, layout: layout, supervisor: supervisor, recorder: recorder, projectID: projectID, port: port)
    }

    private func writeSource(_ fixture: Fixture, _ contents: String) throws {
        try Data(contents.utf8).write(to: fixture.sourceURL)
    }

    private func fetchBody(port: Int) async -> String? {
        guard let (data, _) = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(port)/")!) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    private func waitUntil(timeout: TimeInterval = 15, _ predicate: @Sendable () -> Bool) -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate() { return true }
            usleep(100_000)
        }
        return predicate()
    }

    func testStartBuildsAndRunsThenNeverDownSwitchAndCompileFailureKeepsOldServing() async throws {
        let fixture = try await makeFixture()
        addTeardownBlock {
            let semaphore = DispatchSemaphore(value: 0)
            Task { await fixture.supervisor.stopAll(); semaphore.signal() }
            semaphore.wait(timeout: .now() + 10)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        let started = await fixture.supervisor.start(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port, rebuildOnSave: false)
        XCTAssertEqual(started.state, .building)
        let running = await waitSnapshot(fixture, state: .running)
        let first = try XCTUnwrap(running)
        XCTAssertEqual(first.activePort, fixture.port)
        let firstBody = await fetchBody(port: fixture.port)
        XCTAssertEqual(firstBody, "build-1")
        let firstPid = try XCTUnwrap(first.processIdentifier)

        try writeSource(fixture, "VERSION=2\nfn main() {}\n")
        _ = await fixture.supervisor.rebuild(projectID: fixture.projectID)
        let switched = await waitSnapshot(fixture, state: .running) { $0.processIdentifier != nil && $0.processIdentifier != firstPid }
        let second = try XCTUnwrap(switched)
        let secondPort = try XCTUnwrap(second.activePort)
        XCTAssertNotEqual(secondPort, fixture.port)
        let secondBody = await fetchBody(port: secondPort)
        XCTAssertEqual(secondBody, "build-2")
        var oldPortBody = "still serving"
        for _ in 0..<50 {
            oldPortBody = await fetchBody(port: fixture.port) ?? ""
            if oldPortBody.isEmpty { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(oldPortBody.isEmpty)
        XCTAssertEqual(fixture.recorder.last?.port, secondPort)
        XCTAssertNil(fixture.recorder.last?.body)

        try writeSource(fixture, "VERSION=2\nBROKEN\n")
        _ = await fixture.supervisor.rebuild(projectID: fixture.projectID)
        let failed = await waitSnapshot(fixture, state: .compileFailed)
        let failure = try XCTUnwrap(failed)
        XCTAssertEqual(failure.errors.first?.line, 3)
        XCTAssertEqual(failure.errors.first?.column, 5)
        let bodyAfterFailure = await fetchBody(port: secondPort)
        XCTAssertEqual(bodyAfterFailure, "build-2")
        let errorBody = try XCTUnwrap(fixture.recorder.last?.body)
        XCTAssertTrue(errorBody.contains("src/main.rs:3:5"), errorBody)
        XCTAssertTrue(errorBody.contains("vscode://file/"), errorBody)

        try writeSource(fixture, "VERSION=3\nfn main() {}\n")
        _ = await fixture.supervisor.rebuild(projectID: fixture.projectID)
        let fixed = await waitSnapshot(fixture, state: .running) { $0.errors.isEmpty }
        let third = try XCTUnwrap(fixed)
        let thirdPort = try XCTUnwrap(third.activePort)
        let thirdBody = await fetchBody(port: thirdPort)
        XCTAssertEqual(thirdBody, "build-3")
        XCTAssertNil(fixture.recorder.last?.body)

        _ = await fixture.supervisor.stop(projectID: fixture.projectID)
        let stopped = await fixture.supervisor.snapshot(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port)
        XCTAssertEqual(stopped.state, .stopped)
        let stoppedBody = await fetchBody(port: thirdPort)
        XCTAssertNil(stoppedBody)
    }

    func testZeroPortSnapshotDoesNotPoisonFirstLaunchPort() async throws {
        let fixture = try await makeFixture()
        addTeardownBlock {
            let semaphore = DispatchSemaphore(value: 0)
            Task { await fixture.supervisor.stopAll(); semaphore.signal() }
            semaphore.wait(timeout: .now() + 10)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        _ = await fixture.supervisor.start(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port, rebuildOnSave: false)
        let poisoned = await fixture.supervisor.snapshot(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: 0)
        XCTAssertEqual(poisoned.port, fixture.port)
        var running: CompiledSiteSnapshot?
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            let current = await fixture.supervisor.snapshot(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: 0)
            if current.state == .running { running = current; break }
            try? await Task.sleep(for: .milliseconds(150))
        }
        let first = try XCTUnwrap(running)
        XCTAssertEqual(first.activePort, fixture.port)
        XCTAssertEqual(first.port, fixture.port)
        let body = await fetchBody(port: fixture.port)
        XCTAssertEqual(body, "build-1")
        XCTAssertFalse(fixture.recorder.all.compactMap { $0.port }.contains(0))
    }

    func testInitialBuildFailureShowsErrorsAndWatcherRebuildsAfterFix() async throws {
        let fixture = try await makeFixture(source: "BROKEN\n")
        addTeardownBlock {
            let semaphore = DispatchSemaphore(value: 0)
            Task { await fixture.supervisor.stopAll(); semaphore.signal() }
            semaphore.wait(timeout: .now() + 10)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        _ = await fixture.supervisor.start(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port, rebuildOnSave: true)
        let failed = await waitSnapshot(fixture, state: .failed)
        XCTAssertNotNil(failed)
        XCTAssertNotNil(fixture.recorder.last?.body)

        try writeSource(fixture, "VERSION=7\nfn main() {}\n")
        let recovered = await waitSnapshot(fixture, state: .running, timeout: 20)
        let snapshot = try XCTUnwrap(recovered)
        let recoveredBody = await fetchBody(port: snapshot.activePort ?? fixture.port)
        XCTAssertEqual(recoveredBody, "build-7")
        XCTAssertNil(fixture.recorder.last?.body)
    }

    func testReclaimPreviewExcludesRunningSiteAndRemovesStoppedArtifacts() async throws {
        let fixture = try await makeFixture()
        addTeardownBlock {
            let semaphore = DispatchSemaphore(value: 0)
            Task { await fixture.supervisor.stopAll(); semaphore.signal() }
            semaphore.wait(timeout: .now() + 10)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        _ = await fixture.supervisor.start(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port, rebuildOnSave: false)
        _ = await waitSnapshot(fixture, state: .running)
        let projects = [CompiledReclaimProject(id: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust)]
        let whileRunning = await fixture.supervisor.reclaimPreview(projects: projects)
        XCTAssertFalse(whileRunning.contains { $0.id.hasPrefix("site:") })

        let sharedTarget = fixture.layout.cacheDirectoryURL.appendingPathComponent("cargo-target/debug", isDirectory: true)
        try FileManager.default.createDirectory(at: sharedTarget, withIntermediateDirectories: true)
        try Data("deps".utf8).write(to: sharedTarget.appendingPathComponent("libfake.rlib"))

        _ = await fixture.supervisor.stop(projectID: fixture.projectID)
        let preview = await fixture.supervisor.reclaimPreview(projects: projects)
        XCTAssertTrue(preview.contains { $0.id == "shared:rust" }, "\(preview)")
        XCTAssertTrue(preview.contains { $0.id.hasPrefix("site:") }, "\(preview)")
        let removed = await fixture.supervisor.performReclaim(ids: preview.map(\.id), projects: projects)
        XCTAssertEqual(Set(removed).count, removed.count)
        XCTAssertFalse(FileManager.default.fileExists(atPath: sharedTarget.path))
        let after = await fixture.supervisor.reclaimPreview(projects: projects)
        XCTAssertTrue(after.isEmpty, "\(after)")
    }

    func testCompileErrorHTMLLinksEditorWithFileLineAndEscapesMessages() {
        let html = CompiledSiteSupervisor.compileErrorHTML(diagnostics: [.init(file: "/tmp/app/src/main.rs", line: 12, column: 4, message: "bad <thing>")], editorScheme: "vscode")
        XCTAssertTrue(html.contains("vscode://file/tmp/app/src/main.rs:12:4"))
        XCTAssertTrue(html.contains("bad &lt;thing&gt;"))
        let plain = CompiledSiteSupervisor.compileErrorHTML(diagnostics: [.init(file: "", line: 0, message: "nope")], editorScheme: nil)
        XCTAssertTrue(plain.contains("nope"))
        XCTAssertFalse(plain.contains("href"))
    }

    private func makeBuildDirProject() throws -> (base: URL, project: URL, layout: VaelenFilesystemLayout) {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-builddir-\(UUID().uuidString)", isDirectory: true)
        let project = base.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
        try Data("[package]\nname = \"fake-app\"\nversion = \"0.1.0\"\n".utf8).write(to: project.appendingPathComponent("Cargo.toml"))
        try Data("fn main() {}\n".utf8).write(to: project.appendingPathComponent("src/main.rs"))
        addTeardownBlock { try? FileManager.default.removeItem(at: base) }
        return (base, project, VaelenFilesystemLayout(rootURL: base.appendingPathComponent("support", isDirectory: true)))
    }

    private func writeBuildDir(_ project: URL, _ value: String) throws {
        let cargoDirectory = project.appendingPathComponent(".cargo", isDirectory: true)
        try FileManager.default.createDirectory(at: cargoDirectory, withIntermediateDirectories: true)
        try Data("[build]\nbuild-dir = \"\(value)\"\n".utf8).write(to: cargoDirectory.appendingPathComponent("config.toml"))
    }

    private func resolvedPath(_ url: URL) -> String {
        url.resolvingSymlinksInPath().standardizedFileURL.path
    }

    func testProjectBuildDirectoryRefusesDotAndParent() throws {
        let (_, project, layout) = try makeBuildDirProject()
        try writeBuildDir(project, ".")
        XCTAssertNil(RustSiteBuilder.projectBuildDirectory(at: project, layout: layout))
        try writeBuildDir(project, "..")
        XCTAssertNil(RustSiteBuilder.projectBuildDirectory(at: project, layout: layout))
    }

    func testProjectBuildDirectoryRefusesVaelenRootsThemselves() throws {
        let (_, project, layout) = try makeBuildDirProject()
        try writeBuildDir(project, layout.rootURL.path)
        XCTAssertNil(RustSiteBuilder.projectBuildDirectory(at: project, layout: layout))
        try writeBuildDir(project, layout.cacheDirectoryURL.path)
        XCTAssertNil(RustSiteBuilder.projectBuildDirectory(at: project, layout: layout))
    }

    func testProjectBuildDirectoryRefusesSymlinkEscapingProject() throws {
        let (base, project, layout) = try makeBuildDirProject()
        let outside = base.appendingPathComponent("outside", isDirectory: true)
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("escape"), withDestinationURL: outside)
        try writeBuildDir(project, "escape/sub")
        XCTAssertNil(RustSiteBuilder.projectBuildDirectory(at: project, layout: layout))
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("self"), withDestinationURL: project)
        try writeBuildDir(project, "self")
        XCTAssertNil(RustSiteBuilder.projectBuildDirectory(at: project, layout: layout))
    }

    func testProjectBuildDirectoryAcceptsValidSubdirectory() throws {
        let (_, project, layout) = try makeBuildDirProject()
        try writeBuildDir(project, "target-vaelen")
        let result = RustSiteBuilder.projectBuildDirectory(at: project, layout: layout)
        XCTAssertEqual(result.map(resolvedPath), resolvedPath(project) + "/target-vaelen")
    }

    func testProjectBuildDirectoryExpandsTemplates() throws {
        let (_, project, layout) = try makeBuildDirProject()
        try writeBuildDir(project, "{workspace-root}/target-vaelen")
        let fromWorkspace = RustSiteBuilder.projectBuildDirectory(at: project, layout: layout)
        XCTAssertEqual(fromWorkspace.map(resolvedPath), resolvedPath(project) + "/target-vaelen")
        try writeBuildDir(project, "{cargo-cache-home}/stepg-target")
        let fromCacheHome = RustSiteBuilder.projectBuildDirectory(at: project, layout: layout)
        let expected = RustToolchainManager(layout: layout).cargoHomeURL.appendingPathComponent("stepg-target")
        XCTAssertEqual(fromCacheHome.map(resolvedPath), resolvedPath(expected))
    }

    func testProjectBuildDirectorySkipsWorkspacePathHashTemplate() throws {
        let (_, project, layout) = try makeBuildDirProject()
        try writeBuildDir(project, "target-{workspace-path-hash}")
        XCTAssertNil(RustSiteBuilder.projectBuildDirectory(at: project, layout: layout))
    }

    func testReclaimNeverListsOrRemovesProjectWhenBuildDirIsDot() async throws {
        let fixture = try await makeFixture()
        addTeardownBlock {
            let semaphore = DispatchSemaphore(value: 0)
            Task { await fixture.supervisor.stopAll(); semaphore.signal() }
            semaphore.wait(timeout: .now() + 10)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        try writeBuildDir(fixture.root, ".")
        try Data("keep".utf8).write(to: fixture.root.appendingPathComponent("keep.txt"))
        let projects = [CompiledReclaimProject(id: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust)]
        let preview = await fixture.supervisor.reclaimPreview(projects: projects)
        XCTAssertFalse(preview.contains { $0.id.hasPrefix("build:") }, "\(preview)")
        _ = await fixture.supervisor.performReclaim(ids: preview.map(\.id), projects: projects)
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("Cargo.toml").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("src/main.rs").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.root.appendingPathComponent("keep.txt").path))
    }

    func testLaravelFlavorSiteStartsThroughUpReadiness() async throws {
        let fixture = try await makeFixture()
        addTeardownBlock {
            let semaphore = DispatchSemaphore(value: 0)
            Task { await fixture.supervisor.stopAll(); semaphore.signal() }
            semaphore.wait(timeout: .now() + 10)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        try Data("[package]\nname = \"fake-app\"\nversion = \"0.1.0\"\n\n[dependencies]\nlaravel-rust = \"0.3\"\n".utf8).write(to: fixture.root.appendingPathComponent("Cargo.toml"))
        _ = await fixture.supervisor.start(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port, rebuildOnSave: false)
        let running = await waitSnapshot(fixture, state: .running)
        let snapshot = try XCTUnwrap(running)
        XCTAssertTrue(snapshot.isLaravel)
        let body = await fetchBody(port: fixture.port)
        XCTAssertEqual(body, "build-1")
        _ = await fixture.supervisor.stop(projectID: fixture.projectID)
    }

    func testHTTPReadyReflectsStatusCodes() async throws {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        XCTAssertGreaterThanOrEqual(listener, 0)
        var acceptTimeout = timeval(tv_sec: 5, tv_usec: 0)
        setsockopt(listener, SOL_SOCKET, SO_RCVTIMEO, &acceptTimeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        try XCTSkipUnless(bound == 0, "Loopback bind unavailable")
        var boundAddress = sockaddr_in()
        var boundLength = socklen_t(MemoryLayout<sockaddr_in>.size)
        XCTAssertEqual(withUnsafeMutablePointer(to: &boundAddress) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &boundLength) } }, 0)
        let port = Int(UInt16(bigEndian: boundAddress.sin_port))
        XCTAssertEqual(listen(listener, 1), 0)
        let server = Thread {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { return }
            defer { close(client) }
            var request = [UInt8](repeating: 0, count: 1024)
            _ = Darwin.recv(client, &request, request.count, 0)
            let response = "HTTP/1.0 200 OK\r\nContent-Length: 2\r\n\r\nok"
            _ = response.withCString { Darwin.send(client, $0, strlen($0), 0) }
        }
        server.start()
        XCTAssertTrue(CompiledSiteSupervisor.httpReady(port: port, path: "/up"))
        close(listener)
        XCTAssertFalse(CompiledSiteSupervisor.httpReady(port: port, path: "/up"))
    }

    func testSiteSurvivesStdoutWritesAfterLaunch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-compiled-sup-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
        try Data("[package]\nname = \"fake-app\"\nversion = \"0.1.0\"\n".utf8).write(to: root.appendingPathComponent("Cargo.toml"))
        try Data("fn main() {}\n".utf8).write(to: root.appendingPathComponent("src/main.rs"))
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let recorder = RouteRecorder()
        let supervisor = CompiledSiteSupervisor(layout: layout, rust: RustToolchainManager(layout: layout), go: GoToolchainManager(layout: layout), builders: [.rust: SigpipeSensitiveBuilder(), .go: SigpipeSensitiveBuilder()], editorScheme: { "vscode" })
        let projectID = ProjectID()
        let port = try XCTUnwrap(VaelenLoopbackPort.freePort())
        await supervisor.setRouteSink { _, port, body in
            recorder.record(port: port, body: body)
            return true
        }
        addTeardownBlock {
            let semaphore = DispatchSemaphore(value: 0)
            Task { await supervisor.stopAll(); semaphore.signal() }
            semaphore.wait(timeout: .now() + 10)
        }
        _ = await supervisor.start(projectID: projectID, name: "fake-app", path: root.path, kind: .rust, port: port, rebuildOnSave: false)
        let running = await waitSnapshot(Fixture(root: root, layout: layout, supervisor: supervisor, recorder: recorder, projectID: projectID, port: port), state: .running, timeout: 10)
        XCTAssertNotNil(running, "site should reach running and stay there when its stdout pipe stays open")
        let body = await fetchBody(port: port)
        XCTAssertEqual(body, "build-1")
        try? await Task.sleep(for: .seconds(1))
        let still = await supervisor.snapshot(projectID: projectID, name: "fake-app", path: root.path, kind: .rust, port: port)
        XCTAssertEqual(still.state, .running)
        _ = await fetchBody(port: port)
        try? await Task.sleep(for: .seconds(1))
        let afterServe = await supervisor.snapshot(projectID: projectID, name: "fake-app", path: root.path, kind: .rust, port: port)
        XCTAssertEqual(afterServe.state, .running)
    }

    private func waitSnapshot(_ fixture: Fixture, state: CompiledSiteState, timeout: TimeInterval = 15, where predicate: @escaping @Sendable (CompiledSiteSnapshot) -> Bool = { _ in true }) async -> CompiledSiteSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            let snapshot = await fixture.supervisor.snapshot(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port)
            if snapshot.state == state && predicate(snapshot) { return snapshot }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return await fixture.supervisor.snapshot(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port)
    }

    func testProfileRouteSwitchesToProfilePortAndRestoresSupervisedPort() async throws {
        let fixture = try await makeFixture()
        let profileScript = fixture.root.appendingPathComponent("profile-server.py")
        let profilePort = try XCTUnwrap(VaelenLoopbackPort.freePort())
        let script = """
        import os, socket
        port = int(os.environ["PORT"])
        listener = socket.socket()
        listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        listener.bind(("127.0.0.1", port))
        listener.listen(8)
        body = b"profile-instance"
        while True:
            client, _ = listener.accept()
            try:
                client.recv(4096)
                client.sendall(b"HTTP/1.1 200 OK\\r\\nContent-Length: " + str(len(body)).encode() + b"\\r\\nConnection: close\\r\\n\\r\\n" + body)
            except Exception:
                pass
            client.close()
        """
        try Data(script.utf8).write(to: profileScript)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [profileScript.path]
        process.environment = ["PORT": String(profilePort), "PATH": "/usr/bin:/bin"]
        try process.run()
        addTeardownBlock {
            if process.isRunning { process.terminate() }
            let semaphore = DispatchSemaphore(value: 0)
            Task { await fixture.supervisor.stopAll(); semaphore.signal() }
            semaphore.wait(timeout: .now() + 10)
            try? FileManager.default.removeItem(at: fixture.root)
        }
        _ = await fixture.supervisor.start(projectID: fixture.projectID, name: "fake-app", path: fixture.root.path, kind: .rust, port: fixture.port, rebuildOnSave: false)
        let runningSnapshot = await waitSnapshot(fixture, state: .running)
        let running = try XCTUnwrap(runningSnapshot)
        XCTAssertEqual(running.activePort, fixture.port)

        let routedToProfile = await fixture.supervisor.routeToProfilePort(projectID: fixture.projectID, port: profilePort)
        XCTAssertTrue(routedToProfile)
        XCTAssertEqual(fixture.recorder.last?.port, profilePort)
        XCTAssertNil(fixture.recorder.last?.body)
        let profileBody = await fetchBody(port: profilePort)
        XCTAssertEqual(profileBody, "profile-instance")

        let restored = await fixture.supervisor.restoreSupervisedRoute(projectID: fixture.projectID)
        XCTAssertTrue(restored)
        XCTAssertEqual(fixture.recorder.last?.port, fixture.port)
        XCTAssertNil(fixture.recorder.last?.body)
        let supervisedBody = await fetchBody(port: fixture.port)
        XCTAssertEqual(supervisedBody, "build-1")

        let deadPort = try XCTUnwrap(VaelenLoopbackPort.freePort())
        let callsBefore = fixture.recorder.all.count
        let routedToDead = await fixture.supervisor.routeToProfilePort(projectID: fixture.projectID, port: deadPort)
        XCTAssertFalse(routedToDead)
        XCTAssertEqual(fixture.recorder.all.count, callsBefore)

        _ = await fixture.supervisor.stop(projectID: fixture.projectID)
        let restoredAfterStop = await fixture.supervisor.restoreSupervisedRoute(projectID: fixture.projectID)
        XCTAssertTrue(restoredAfterStop)
        XCTAssertEqual(fixture.recorder.last?.port, fixture.port)
        XCTAssertNil(fixture.recorder.last?.body)
    }
}
