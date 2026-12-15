import XCTest
import Darwin
@testable import VaelenCore
@testable import VaelenIPC
@testable import VaelenDaemonSupport

private final class FakeCompiledBuilder: CompiledSiteBuilding, @unchecked Sendable {
    func build(info: CompiledSiteInfo, projectRoot: URL, artifactURL: URL, output: @escaping @Sendable (String) -> Void, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void) throws -> CompiledBuildOutcome {
        let source = (try? String(contentsOf: projectRoot.appendingPathComponent("src/main.rs"), encoding: .utf8)) ?? ""
        if source.contains("BROKEN") {
            throw CompiledBuildFailure(diagnostics: [.init(file: projectRoot.appendingPathComponent("src/main.rs").path, line: 3, column: 5, message: "expected item")])
        }
        var version = "1"
        if let range = source.range(of: "VERSION="), let end = source[range.upperBound...].firstIndex(where: { !$0.isNumber }) {
            version = String(source[range.upperBound..<end])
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

final class CompiledSiteDispatcherTests: XCTestCase {
    func testCompiledSiteRouteStartFailureAndRecoveryThroughDispatcher() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-compiled-dispatch-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = root.appendingPathComponent("axumdemo", isDirectory: true)
        try FileManager.default.createDirectory(at: projectRoot.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
        try Data("[package]\nname = \"axumdemo\"\nversion = \"0.1.0\"\n".utf8).write(to: projectRoot.appendingPathComponent("Cargo.toml"))
        try Data("VERSION=1\nfn main() {}\n".utf8).write(to: projectRoot.appendingPathComponent("src/main.rs"))
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let routes = RouteIntentRepository(store: store)
        let router = InMemoryRouter()
        try await router.start()
        let supervisor = CompiledSiteSupervisor(layout: layout, builders: [.rust: FakeCompiledBuilder(), .go: FakeCompiledBuilder()], editorScheme: { "vscode" })
        let dispatcher = try CoreRequestDispatcher(
            runtime: .init(version: "test", pid: 1),
            registry: registry,
            router: router,
            routeRepository: routes,
            compiledSites: supervisor,
            rust: RustToolchainManager(layout: layout),
            go: GoToolchainManager(layout: layout)
        )
        await addTeardownBlock {
            await supervisor.stopAll()
            try? await router.stop()
            try? FileManager.default.removeItem(at: root)
        }

        let project = try await registry.link(path: projectRoot, name: "axumdemo")
        let linkedID = try XCTUnwrap(project.id)
        let assignedOptional = try await registry.compiledSite(for: linkedID)
        let assigned = try XCTUnwrap(assignedOptional)
        XCTAssertEqual(assigned.kind, .rust)

        func dispatch(_ action: ProjectCompiledSiteAction, secure: Bool? = nil) async throws -> ProjectCompiledSiteResult {
            let request = IPCRequest(method: .projectCompiledSite, params: .projectCompiledSite(.init(selector: projectRoot.path, workingDirectory: root.path, compiledAction: action, rebuildOnSave: false, secure: secure)))
            let response = await dispatcher.dispatch(request, handshaken: true).response
            guard case .projectCompiledSite(let result)? = response.result else {
                return XCTFail("expected compiled site result, got \(String(describing: response.error))") as! ProjectCompiledSiteResult
            }
            return result
        }

        let routed = try await dispatch(.route, secure: true)
        let route = try XCTUnwrap(routed.route)
        XCTAssertEqual(route.hostname, "axumdemo.test")
        XCTAssertEqual(route.tls, .local)
        XCTAssertEqual(route.target, .http(host: "127.0.0.1", port: assigned.port))

        _ = try await dispatch(.start)
        let running = try await pollCompiled(dispatcher: dispatcher, projectRoot: projectRoot, root: root) { $0?.state == .running }
        XCTAssertEqual(running?.activePort, assigned.port, "snapshot=\(String(describing: running))")

        try Data("VERSION=1\nBROKEN\n".utf8).write(to: projectRoot.appendingPathComponent("src/main.rs"))
        _ = try await dispatch(.rebuild)
        let failed = try await pollCompiled(dispatcher: dispatcher, projectRoot: projectRoot, root: root) { $0?.state == .compileFailed }
        XCTAssertEqual(failed?.errors.first?.line, 3)
        var intentAfterFailure = try XCTUnwrap(routes.all().first)
        for _ in 0..<50 {
            if intentAfterFailure.route.compileErrorBody?.contains("src/main.rs:3:5") == true { break }
            try? await Task.sleep(for: .milliseconds(100))
            intentAfterFailure = try XCTUnwrap(routes.all().first)
        }
        XCTAssertEqual(intentAfterFailure.route.target, .http(host: "127.0.0.1", port: assigned.port))
        XCTAssertTrue(intentAfterFailure.route.compileErrorBody?.contains("src/main.rs:3:5") == true, intentAfterFailure.route.compileErrorBody ?? "nil")

        try Data("VERSION=2\nfn main() {}\n".utf8).write(to: projectRoot.appendingPathComponent("src/main.rs"))
        _ = try await dispatch(.rebuild)
        let recovered = try await pollCompiled(dispatcher: dispatcher, projectRoot: projectRoot, root: root) { $0?.state == .running && ($0?.errors.isEmpty ?? false) }
        let recoveredPort = try XCTUnwrap(recovered?.activePort)
        XCTAssertNotEqual(recoveredPort, assigned.port)
        let intentAfterFix = try XCTUnwrap(routes.all().first)
        XCTAssertEqual(intentAfterFix.route.target, .http(host: "127.0.0.1", port: recoveredPort))
        XCTAssertNil(intentAfterFix.route.compileErrorBody)
    }

    func testRustAndGoInspectAndIPCClassification() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-compiled-ipc-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state/state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let rust = RustToolchainManager(layout: layout)
        try FileManager.default.createDirectory(at: rust.rustupHomeURL.appendingPathComponent("toolchains/stable-\(RustToolchainManager.targetTriple)", isDirectory: true), withIntermediateDirectories: true)
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: registry, rust: rust, go: GoToolchainManager(layout: layout))

        let rustResponse = await dispatcher.dispatch(.init(method: .rustCommand, params: .rustCommand(.init(rustAction: .inspect))), handshaken: true).response
        guard case .rustCommand(let rustResult)? = rustResponse.result else { return XCTFail("expected rust result, got \(String(describing: rustResponse.error))") }
        XCTAssertEqual(rustResult.rustToolchain.installed, ["stable"])

        let encodedRequest = try IPCCodec.encode(IPCRequest(method: .rustCommand, params: .rustCommand(.init(rustAction: .install, version: "stable"))))
        let decodedRequest = try IPCCodec.decode(IPCRequest.self, from: encodedRequest)
        XCTAssertEqual(try decodedRequest.params?.decode(RustCommandParams.self).rustAction, .install)

        let encodedResult = try IPCCodec.encode(rustResult)
        let decodedResult = try JSONDecoder().decode(ResponseResult.self, from: encodedResult)
        guard case .rustCommand(let roundTripped) = decodedResult else { return XCTFail("expected rustCommand classification") }
        XCTAssertEqual(roundTripped.rustToolchain.installed, ["stable"])

        let compiledEncoded = try IPCCodec.encode(IPCRequest(method: .projectCompiledSite, params: .projectCompiledSite(.init(selector: nil, workingDirectory: root.path, compiledAction: .start, rebuildOnSave: true))))
        let compiledDecoded = try IPCCodec.decode(IPCRequest.self, from: compiledEncoded)
        XCTAssertEqual(try compiledDecoded.params?.decode(ProjectCompiledSiteParams.self).compiledAction, .start)

        let compiledResult = ProjectCompiledSiteResult(compiledSite: nil, route: Route(hostname: "app.test", target: .http(host: "127.0.0.1", port: 4321), tls: .local))
        let decodedCompiledResult = try JSONDecoder().decode(ResponseResult.self, from: IPCCodec.encode(compiledResult))
        guard case .projectCompiledSite(let roundTrippedCompiled) = decodedCompiledResult else { return XCTFail("expected projectCompiledSite classification, got \(decodedCompiledResult)") }
        XCTAssertEqual(roundTrippedCompiled.route?.hostname, "app.test")
    }

    func testLaravelConfigureEnvironmentRunCommandAndCommandList() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-laravel-dispatch-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = root.appendingPathComponent("laravelapp", isDirectory: true)
        try FileManager.default.createDirectory(at: projectRoot.appendingPathComponent("src", isDirectory: true), withIntermediateDirectories: true)
        try Data("[package]\nname = \"laravelapp\"\nversion = \"0.1.0\"\n\n[dependencies]\nlaravel-rust = \"0.3\"\n".utf8).write(to: projectRoot.appendingPathComponent("Cargo.toml"))
        try Data("VERSION=1\nfn main() {}\n".utf8).write(to: projectRoot.appendingPathComponent("src/main.rs"))
        try Data("APP_NAME=Laravel\nAPP_URL=http://localhost\n".utf8).write(to: projectRoot.appendingPathComponent(".env"))
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let routes = RouteIntentRepository(store: store)
        let router = InMemoryRouter()
        try await router.start()
        let supervisor = CompiledSiteSupervisor(layout: layout, builders: [.rust: FakeCompiledBuilder(), .go: FakeCompiledBuilder()], editorScheme: { "vscode" })
        let dispatcher = try CoreRequestDispatcher(
            runtime: .init(version: "test", pid: 1),
            registry: registry,
            router: router,
            routeRepository: routes,
            compiledSites: supervisor,
            rust: RustToolchainManager(layout: layout),
            go: GoToolchainManager(layout: layout)
        )
        await addTeardownBlock {
            await supervisor.stopAll()
            try? await router.stop()
            try? FileManager.default.removeItem(at: root)
        }

        let project = try await registry.link(path: projectRoot, name: "laravelapp")
        let linkedID = try XCTUnwrap(project.id)
        let assignedOptional = try await registry.compiledSite(for: linkedID)
        let assigned = try XCTUnwrap(assignedOptional)

        func dispatch(_ action: ProjectCompiledSiteAction, secure: Bool? = nil, commandName: String? = nil) async throws -> ProjectCompiledSiteResult {
            let request = IPCRequest(method: .projectCompiledSite, params: .projectCompiledSite(.init(selector: projectRoot.path, workingDirectory: root.path, compiledAction: action, rebuildOnSave: false, secure: secure, commandName: commandName)))
            let response = await dispatcher.dispatch(request, handshaken: true).response
            guard case .projectCompiledSite(let result)? = response.result else {
                return XCTFail("expected compiled site result, got \(String(describing: response.error))") as! ProjectCompiledSiteResult
            }
            return result
        }

        let routed = try await dispatch(.route, secure: true)
        XCTAssertEqual(routed.route?.hostname, "laravelapp.test")

        let configured = try await dispatch(.configureEnvironment)
        XCTAssertTrue(configured.detail?.contains("Wrote") == true, configured.detail ?? "nil")
        let envText = try String(contentsOf: projectRoot.appendingPathComponent(".env"), encoding: .utf8)
        XCTAssertTrue(envText.contains("SERVER_HOST=127.0.0.1"), envText)
        XCTAssertTrue(envText.contains("SERVER_PORT=\(assigned.port)"), envText)
        XCTAssertTrue(envText.contains("APP_URL=https://laravelapp.test"), envText)

        _ = try await dispatch(.start)
        let running = try await pollCompiled(dispatcher: dispatcher, projectRoot: projectRoot, root: root) { $0?.state == .running }
        XCTAssertTrue(running?.isLaravel == true, String(describing: running))

        let artifact = await supervisor.compiledArtifactURL(projectID: linkedID)
        try Data("#!/bin/sh\necho ran:$@\n".utf8).write(to: artifact)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: artifact.path)
        let ran = try await dispatch(.runCommand, commandName: "migrate")
        XCTAssertEqual(ran.commandExitCode, 0)
        XCTAssertTrue(ran.commandOutput?.contains("ran:migrate") == true, ran.commandOutput ?? "nil")

        try Data("#!/bin/sh\nprintf 'Commands:\\n  migrate               Run migrations\\n\\n queue\\n  queue:work            Process jobs\\n'\n".utf8).write(to: artifact)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: artifact.path)
        let listed = try await dispatch(.commandList)
        XCTAssertEqual(listed.availableCommands, ["migrate", "queue:work"])
    }

    func testGoProfileLaunchesInstanceOnProfilePortThroughDispatcher() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-go-profile-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = root.appendingPathComponent("godemo", isDirectory: true)
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        try Data("module example.com/godemo\n\ngo 1.24\n".utf8).write(to: projectRoot.appendingPathComponent("go.mod"))
        try Data("package main\n\nfunc main() {}\n".utf8).write(to: projectRoot.appendingPathComponent("main.go"))
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        let go = GoToolchainManager(layout: layout)
        let rust = RustToolchainManager(layout: layout)
        func writeExecutable(_ url: URL, _ script: String) throws {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(script.utf8).write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        }
        try writeExecutable(rust.samplyExecutableURL, "#!/bin/sh\nwhile [ $# -gt 0 ]; do if [ \"$1\" = \"--\" ]; then shift; break; fi; shift; done\nexec \"$@\"\n")
        try writeExecutable(go.goExecutableURL("1.24.5"), #"""
#!/bin/sh
out=""
while [ $# -gt 0 ]; do case "$1" in -o) out="$2"; shift 2;; *) shift;; esac; done
cat > "$out" <<'PYEOF'
#!/usr/bin/python3
import os, socket
port = int(os.environ["PORT"])
listener = socket.socket()
listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
listener.bind(("127.0.0.1", port))
listener.listen(8)
while True:
    client, _ = listener.accept()
    try:
        client.recv(4096)
        client.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok")
    except Exception:
        pass
    client.close()
PYEOF
chmod +x "$out"
"""#)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let routes = RouteIntentRepository(store: store)
        let router = InMemoryRouter()
        try await router.start()
        let supervisor = CompiledSiteSupervisor(layout: layout, builders: [.rust: FakeCompiledBuilder(), .go: FakeCompiledBuilder()], editorScheme: { "vscode" })
        let dispatcher = try CoreRequestDispatcher(
            runtime: .init(version: "test", pid: 1),
            registry: registry,
            router: router,
            routeRepository: routes,
            compiledSites: supervisor,
            rust: rust,
            go: go
        )
        await addTeardownBlock {
            for recording in await dispatcher.profileRecordings.values {
                recording.process.terminate()
            }
            for task in await dispatcher.profileStopTasks.values {
                task.cancel()
            }
            await supervisor.stopAll()
            try? await router.stop()
            try? FileManager.default.removeItem(at: root)
        }

        let project = try await registry.link(path: projectRoot, name: "godemo")
        let linkedID = try XCTUnwrap(project.id)
        await addTeardownBlock {
            try? FileManager.default.removeItem(at: VaelenFilesystemLayout().cacheDirectoryURL.appendingPathComponent("profile/\(linkedID.rawValue.uuidString)", isDirectory: true))
        }
        let assignedOptional = try await registry.compiledSite(for: linkedID)
        let assigned = try XCTUnwrap(assignedOptional)
        XCTAssertEqual(assigned.kind, .go)

        func dispatch(_ action: ProjectCompiledSiteAction) async throws -> ProjectCompiledSiteResult {
            let request = IPCRequest(method: .projectCompiledSite, params: .projectCompiledSite(.init(selector: projectRoot.path, workingDirectory: root.path, compiledAction: action, rebuildOnSave: false)))
            let response = await dispatcher.dispatch(request, handshaken: true).response
            guard case .projectCompiledSite(let result)? = response.result else {
                return XCTFail("expected compiled site result, got \(String(describing: response.error))") as! ProjectCompiledSiteResult
            }
            return result
        }

        _ = try await dispatch(.route)
        _ = try await dispatch(.start)
        let running = try await pollCompiled(dispatcher: dispatcher, projectRoot: projectRoot, root: root) { $0?.state == .running }
        XCTAssertEqual(running?.activePort, assigned.port, "snapshot=\(String(describing: running))")

        let profiled = try await dispatch(.profile)
        XCTAssertEqual(profiled.profileRecording, true, profiled.detail ?? "nil")
        let intent = try XCTUnwrap(routes.all().first)
        guard case .http(_, let profilePort) = intent.route.target else { return XCTFail("expected http route target, got \(intent.route.target)") }
        XCTAssertNotEqual(profilePort, assigned.port)
    }

    private func pollCompiled(dispatcher: CoreRequestDispatcher, projectRoot: URL, root: URL, timeout: TimeInterval = 20, where predicate: (CompiledSiteSnapshot?) -> Bool) async throws -> CompiledSiteSnapshot? {
        let deadline = Date().addingTimeInterval(timeout)
        var latest: CompiledSiteSnapshot?
        while Date() < deadline {
            let request = IPCRequest(method: .projectCompiledSite, params: .projectCompiledSite(.init(selector: projectRoot.path, workingDirectory: root.path, compiledAction: .inspect, rebuildOnSave: false)))
            let response = await dispatcher.dispatch(request, handshaken: true).response
            if case .projectCompiledSite(let result)? = response.result {
                latest = result.compiledSite
                if predicate(latest) { return latest }
            }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return latest
    }
}
