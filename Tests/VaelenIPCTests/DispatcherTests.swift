import XCTest
import Darwin
import CryptoKit
@testable import VaelenCore
@testable import VaelenIPC
@testable import VaelenDaemonSupport

private final class DispatcherTrustFake: @unchecked Sendable, TLSTrustBoundary {
    var trusted = false
    func observe(certificateData: Data) throws -> LocalCATrustService.Observation {
        trusted ? .init(trusted: true, canonical: "trust:empty-array", fingerprint: "empty-fingerprint") : .init(trusted: false, canonical: "trust:nil", fingerprint: nil)
    }
    func trust(certificateData: Data) throws { trusted = true }
    func removeTrust(certificateData: Data) throws { trusted = false }
}

private final class PausedPHPDownloader: @unchecked Sendable {
    private let condition = NSCondition()
    private var entered = false
    private var released = false
    func transfer(_ url: URL, destination: URL, progress: PHPArtifactProgressSink) throws {
        progress.report(0, 100)
        condition.lock(); entered = true; condition.broadcast()
        while !released { condition.wait() }
        condition.unlock()
        throw PHPModuleError.manifestUnavailable
    }
    func waitUntilEntered() async -> Bool {
        for _ in 0..<200 {
            if hasEntered() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
    private func hasEntered() -> Bool { condition.lock(); defer { condition.unlock() }; return entered }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
}

private final class PausedNodeAcquirer: @unchecked Sendable {
    private let condition = NSCondition()
    private var entered = false
    private var released = false
    func acquire() throws {
        condition.lock()
        entered = true
        condition.broadcast()
        while !released { condition.wait() }
        condition.unlock()
        throw NodeError.unavailable("Controlled Node acquisition failure.")
    }
    func waitUntilEntered() async -> Bool {
        for _ in 0..<200 {
            if hasEntered() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }
    private func hasEntered() -> Bool { condition.lock(); defer { condition.unlock() }; return entered }
    func release() { condition.lock(); released = true; condition.broadcast(); condition.unlock() }
}

private final class CompletionFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var completed = false
    func markCompleted() { lock.lock(); completed = true; lock.unlock() }
    func isCompleted() -> Bool { lock.lock(); defer { lock.unlock() }; return completed }
}

private actor ShutdownTestRouter: Router {
    private var running = false
    private var stopFailures = 0
    private var starts = 0
    init(stopFailures: Int = 0) { self.stopFailures = stopFailures }
    func start() async throws { starts += 1; running = true }
    func stop() async throws {
        if stopFailures > 0 { stopFailures -= 1; throw RouterError.notRunning }
        running = false
    }
    func status() async -> RouterStatus { .init(provider: "shutdown-test", state: running ? .running : .stopped, health: running ? .healthy : .unknown, routeCount: 0) }
    func health() async -> RouterHealth { running ? .healthy : .unhealthy }
    func reconcile(routes: [Route]) async throws {}
    func addRoute(_ route: Route) async throws {}
    func updateRoute(_ route: Route) async throws {}
    func removeRoute(id: RouteID) async throws {}
    func observedRoutes() async throws -> [Route] { [] }
    func startCount() -> Int { starts }
}

private actor BlockedRestoreRouter: Router {
    private var attempts = 0
    private var running = false
    func start() async throws { attempts += 1; if attempts == 1 { try await Task.sleep(for: .milliseconds(250)); throw RouterError.notRunning }; running = true }
    func stop() async throws { running = false }
    func status() async -> RouterStatus { .init(provider: "blocked-restore", state: running ? .running : .stopped, health: running ? .healthy : .unknown, routeCount: 0) }
    func health() async -> RouterHealth { running ? .healthy : .unhealthy }
    func reconcile(routes: [Route]) async throws {}
    func addRoute(_ route: Route) async throws {}
    func updateRoute(_ route: Route) async throws {}
    func removeRoute(id: RouteID) async throws {}
    func observedRoutes() async throws -> [Route] { [] }
    func attemptCount() -> Int { attempts }
}

private actor GatedRestoreRouter: Router {
    private var started = false
    private var continuation: CheckedContinuation<Void, Never>?
    func start() async throws {
        started = true
        await withCheckedContinuation { continuation = $0 }
        throw RouterError.notRunning
    }
    func stop() async throws {}
    func status() async -> RouterStatus { .init(provider: "gated-restore", state: .stopped, health: .unknown, routeCount: 0) }
    func health() async -> RouterHealth { .unhealthy }
    func reconcile(routes: [Route]) async throws {}
    func addRoute(_ route: Route) async throws {}
    func updateRoute(_ route: Route) async throws {}
    func removeRoute(id: RouteID) async throws {}
    func observedRoutes() async throws -> [Route] { [] }
    func waitUntilStarted() async {
        while !started { try? await Task.sleep(for: .milliseconds(5)) }
    }
    func release() { continuation?.resume(); continuation = nil }
}

private actor ParkMonitorTestRouter: Router {
    private var running = true
    private var observationsStarted = 0
    private var observationsCompleted = 0
    func start() async throws { running = true }
    func stop() async throws { running = false }
    func status() async -> RouterStatus { .init(provider: "park-monitor-test", state: running ? .running : .stopped, health: running ? .healthy : .unknown, routeCount: 0) }
    func health() async -> RouterHealth { running ? .healthy : .unhealthy }
    func reconcile(routes: [Route]) async throws {}
    func addRoute(_ route: Route) async throws {}
    func updateRoute(_ route: Route) async throws {}
    func removeRoute(id: RouteID) async throws {}
    func observedRoutes() async throws -> [Route] {
        observationsStarted += 1
        try? await Task.sleep(for: .milliseconds(250))
        observationsCompleted += 1
        return []
    }
    func counts() -> (started: Int, completed: Int) { (observationsStarted, observationsCompleted) }
}

private actor ParkReconciliationTestRouter: Router {
    private var running = true
    private var routes: [Route]
    private var failNextReconcile = false
    private var failObservations: Bool
    private var statusCalls = 0
    private var observedRouteCalls = 0

    init(routes: [Route] = [], failObservations: Bool = false) { self.routes = routes; self.failObservations = failObservations }
    func start() async throws { running = true }
    func stop() async throws { running = false }
    func replaceObservedRoutes(_ routes: [Route]) { self.routes = routes }
    func setFailObservations(_ value: Bool) { failObservations = value }
    func status() async -> RouterStatus { statusCalls += 1; return .init(provider: "park-reconciliation-test", state: running ? .running : .stopped, health: running ? .healthy : .unknown, routeCount: routes.count) }
    func health() async -> RouterHealth { running ? .healthy : .unhealthy }
    func failNextApply() { failNextReconcile = true }
    func reconcile(routes: [Route]) async throws {
        if failNextReconcile { failNextReconcile = false; throw RouterError.notRunning }
        self.routes = routes
    }
    func addRoute(_ route: Route) async throws { routes.append(route) }
    func updateRoute(_ route: Route) async throws { routes.removeAll { $0.id == route.id }; routes.append(route) }
    func removeRoute(id: RouteID) async throws { routes.removeAll { $0.id == id } }
    func observedRoutes() async throws -> [Route] { observedRouteCalls += 1; if failObservations { throw RouterError.notRunning }; return routes }
    func observationCounts() -> (status: Int, routes: Int) { (statusCalls, observedRouteCalls) }
}

private actor ProjectRouteActivationRouter: Router {
    private var routes: [Route] = []
    private var failNextReconcile = true
    func start() async throws {}
    func stop() async throws {}
    func status() async -> RouterStatus { .init(provider: "project-route-fixture", state: .running, health: .healthy, routeCount: routes.count) }
    func health() async -> RouterHealth { .healthy }
    func reconcile(routes: [Route]) async throws {
        if failNextReconcile { failNextReconcile = false; throw RouterError.notRunning }
        self.routes = routes
    }
    func addRoute(_ route: Route) async throws { routes.append(route) }
    func updateRoute(_ route: Route) async throws { routes.removeAll { $0.id == route.id }; routes.append(route) }
    func removeRoute(id: RouteID) async throws { routes.removeAll { $0.id == id } }
    func observedRoutes() async throws -> [Route] { routes }
}

private struct ShutdownPortsFake: StandardPortsPrivileged {
    let inspection: StandardPortsInspection
    let removals: ShutdownRemovalCounter
    func inspectForwarding() async throws -> StandardPortsInspection {
        await removals.count() > 0 ? .init(anchorContent: nil, pfConfContent: "# original PF fixture\n") : inspection
    }
    func installForwarding() async throws -> StandardPortsAcquisition { throw StandardPortsPrivilegeError.unavailable }
    func removeForwarding(acquisition: StandardPortsAcquisition) async throws { await removals.increment() }
}

private struct BlockedShutdownPortsFake: StandardPortsPrivileged {
    func inspectForwarding() async throws -> StandardPortsInspection { .init(anchorContent: nil, pfConfContent: "# isolated PF fixture\n") }
    func installForwarding() async throws -> StandardPortsAcquisition { throw StandardPortsPrivilegeError.unavailable }
    func removeForwarding(acquisition: StandardPortsAcquisition) async throws {}
}

private actor ShutdownRemovalCounter {
    private var value = 0
    func increment() { value += 1 }
    func count() -> Int { value }
}

private struct ShutdownTestDNSHelper: PrivilegedDNSHelper {
    let path: String
    func inspectTestResolver() async throws -> ResolverInspection {
        let snapshot = try ResolverFileSnapshot.read(path)
        return .init(exists: snapshot.exists, content: snapshot.bytes.map { String(decoding: $0, as: UTF8.self) }, ownership: snapshot.exists ? .unknown : .none, snapshot: snapshot)
    }
    func installTestResolver(port: Int, replacing: ResolverFileSnapshot?) async throws -> ResolverFileSnapshot { throw DNSCapabilityError.privilegeUnavailable }
    func removeTestResolver(expected: ResolverFileSnapshot, restore: ResolverFileSnapshot) async throws { throw DNSCapabilityError.privilegeUnavailable }
}

private actor ShutdownTestResponder: DNSResponderControlling {
    private var running = false
    private var stops = 0
    private let identity = DNSResponderIdentity(pid: 4242, executablePath: "/fixture/vaelendns", arguments: ["--port", "49173"], startedAt: "fixture")
    func status() async -> DNSResponderStatus { .init(state: running ? .ownedRunning : .stopped, pid: running ? identity.pid : nil, listenerResponding: running, listenerPresent: running, identity: running ? identity : nil) }
    func start() async throws -> DNSResponderIdentity { running = true; return identity }
    func stop(expected: DNSResponderIdentity, timeout: TimeInterval) async throws -> DNSResponderStatus { guard expected == identity else { throw DNSCapabilityError.responderUnverified("identity mismatch") }; stops += 1; running = false; return .init(state: .exited, pid: identity.pid, identity: identity) }
    func stopCount() -> Int { stops }
}

private struct MissingShutdownTestResponder: DNSResponderControlling {
    func validateExecutable() async throws { throw DNSCapabilityError.processFailed("DNS responder executable is unavailable") }
    func status() async -> DNSResponderStatus { .init(state: .stopped) }
    func start() async throws -> DNSResponderIdentity { throw DNSCapabilityError.processFailed("DNS responder executable is unavailable") }
    func stop(expected: DNSResponderIdentity, timeout: TimeInterval) async throws -> DNSResponderStatus { .init(state: .exited, pid: expected.pid, identity: expected) }
}

private struct MutableShutdownDNSHelper: PrivilegedDNSHelper {
    let path: String
    func inspectTestResolver() async throws -> ResolverInspection {
        let snapshot = try ResolverFileSnapshot.read(path)
        return .init(exists: snapshot.exists, content: snapshot.bytes.map { String(decoding: $0, as: UTF8.self) }, ownership: snapshot.exists ? .unknown : .none, snapshot: snapshot)
    }
    func installTestResolver(port: Int, replacing: ResolverFileSnapshot?) async throws -> ResolverFileSnapshot {
        guard try ResolverFileSnapshot.read(path) == replacing else { throw DNSCapabilityError.ownershipMismatch }
        let parent = URL(fileURLWithPath: path).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        try Data("nameserver 127.0.0.1\nport \(port)\n".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        return try ResolverFileSnapshot.read(path)
    }
    func removeTestResolver(expected: ResolverFileSnapshot, restore: ResolverFileSnapshot) async throws {
        guard try ResolverFileSnapshot.read(path) == expected else { throw DNSCapabilityError.ownershipMismatch }
        if restore.exists, let bytes = restore.bytes { try bytes.write(to: URL(fileURLWithPath: path), options: .atomic) }
        else { try FileManager.default.removeItem(atPath: path) }
    }
}

private actor StartupRaceDNSHelper: PrivilegedDNSHelper {
    let path: String
    private var inspections = 0
    private var acquisitions = 0
    init(path: String) { self.path = path }
    func inspectCount() -> Int { inspections }
    func acquisitionCount() -> Int { acquisitions }
    func inspectTestResolver() async throws -> ResolverInspection {
        inspections += 1
        try await Task.sleep(for: .milliseconds(100))
        let snapshot = try ResolverFileSnapshot.read(path)
        return .init(exists: snapshot.exists, content: snapshot.bytes.map { String(decoding: $0, as: UTF8.self) }, ownership: snapshot.exists ? .unknown : .none, snapshot: snapshot)
    }
    func installTestResolver(port: Int, replacing: ResolverFileSnapshot?) async throws -> ResolverFileSnapshot {
        acquisitions += 1
        guard try ResolverFileSnapshot.read(path) == replacing else { throw DNSCapabilityError.ownershipMismatch }
        try Data("nameserver 127.0.0.1\nport \(port)\n".utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        return try ResolverFileSnapshot.read(path)
    }
    func removeTestResolver(expected: ResolverFileSnapshot, restore: ResolverFileSnapshot) async throws {
        guard try ResolverFileSnapshot.read(path) == expected else { throw DNSCapabilityError.ownershipMismatch }
        if restore.exists, let bytes = restore.bytes { try bytes.write(to: URL(fileURLWithPath: path), options: .atomic) }
        else { try FileManager.default.removeItem(atPath: path) }
    }
}

final class DispatcherTests: XCTestCase {

    func testVerifiedRestoreSurvivesPartiallyFailedRollbackCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("restore-cleanup-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target")
        let stage = root.appendingPathComponent("stage")
        let rollback = root.appendingPathComponent("rollback")
        for directory in [target, stage] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try Data("old".utf8).write(to: target.appendingPathComponent("db"))
        try Data("old-extra".utf8).write(to: target.appendingPathComponent("extra"))
        try Data("restored".utf8).write(to: stage.appendingPathComponent("db"))
        let recovery = root.appendingPathComponent("recovery.bundle")
        _ = try ServiceDataBackupStore.create(from: target, at: recovery, engine: "valkey", instance: "main", packageIdentifier: "valkey-9")
        let retained = try CoreRequestDispatcher.installVerifiedServiceData(from: stage, replacing: target, rollback: rollback, expectedCurrentDigest: ServiceDataBackupStore.digestTree(target), expectedRestoredDigest: ServiceDataBackupStore.digestTree(stage), removeRollback: { path in
            try FileManager.default.removeItem(at: path.appendingPathComponent("db"))
            throw CocoaError(.fileWriteNoPermission)
        })
        XCTAssertEqual(retained, rollback.path)
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("db")), Data("restored".utf8))
        XCTAssertEqual(try Data(contentsOf: rollback.appendingPathComponent("extra")), Data("old-extra".utf8))
        XCTAssertEqual(try ServiceDataBackupStore.verify(recovery).manifest.files.count, 2)
        let result = ServiceDataBackupResult(backupAction: .apply, recoveryPath: recovery.path, retainedRollbackPath: retained)
        XCTAssertEqual(try IPCCodec.decode(ServiceDataBackupResult.self, from: IPCCodec.encode(result)), result)
    }

    func testRestoreVerificationFailureRollsBackBeforeCleanup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("restore-verification-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("target")
        let stage = root.appendingPathComponent("stage")
        let rollback = root.appendingPathComponent("rollback")
        for directory in [target, stage] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        try Data("old".utf8).write(to: target.appendingPathComponent("db"))
        try Data("corrupt".utf8).write(to: stage.appendingPathComponent("db"))
        XCTAssertThrowsError(try CoreRequestDispatcher.installVerifiedServiceData(from: stage, replacing: target, rollback: rollback, expectedCurrentDigest: ServiceDataBackupStore.digestTree(target), expectedRestoredDigest: "different-digest", removeRollback: { _ in
            XCTFail("unverified installation must not delete the old data")
        }))
        XCTAssertEqual(try Data(contentsOf: target.appendingPathComponent("db")), Data("old".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: rollback.path))
    }

    func testBackupAndProjectMutationsReserveBeforeStartupBarrier() async throws {
        for backupFirst in [false, true] {
            for mutation in [
                IPCRequest(method: .projectActivate, params: .projectEnvironment(.init(selector: "missing", workingDirectory: "/tmp"))),
                IPCRequest(method: .projectPHP, params: .projectPHP(.init(selector: "missing", workingDirectory: "/tmp", version: "8.4"))),
                IPCRequest(method: .projectPHP, params: .projectPHP(.init(selector: "missing", workingDirectory: "/tmp", useDefault: true)))
            ] {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("backup-admission-\(UUID().uuidString)")
                defer { try? FileManager.default.removeItem(at: root) }
                let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
                let intents = ServiceIntentStore(url: root.appendingPathComponent("intents.json"))
                try intents.set("caddy", enabled: true)
                let router = GatedRestoreRouter()
                let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), router: router, serviceIntents: intents)
                await dispatcher.restoreServicesOnStartup()
                await router.waitUntilStarted()
                let backup = IPCRequest(method: .serviceDataBackup, params: .serviceDataBackup(.init(backupAction: .inspect, path: root.appendingPathComponent("missing.bundle").path)))
                let first = Task { await dispatcher.dispatch(backupFirst ? backup : mutation, handshaken: true) }
                try await Task.sleep(for: .milliseconds(50))
                let completed = CompletionFlag()
                let second = Task {
                    let result = await dispatcher.dispatch(backupFirst ? mutation : backup, handshaken: true)
                    completed.markCompleted()
                    return result
                }
                for _ in 0..<50 where !completed.isCompleted() { try await Task.sleep(for: .milliseconds(5)) }
                XCTAssertTrue(completed.isCompleted(), "conflicting admission must reject before waiting for startup recovery")
                if backupFirst {
                    let read = await dispatcher.dispatch(.init(method: .projectPHP, params: .projectPHP(.init(selector: "missing", workingDirectory: "/tmp"))), handshaken: true)
                    XCTAssertFalse(read.response.error?.message.contains("backup or restore") ?? false, "read-only PHP selection remains available")
                }
                await router.release()
                _ = await first.value
                let rejected = await second.value
                XCTAssertEqual(rejected.response.error?.code, .invalidRequest)
                XCTAssertTrue(rejected.response.error?.message.contains("in progress") ?? false)
                let after = await dispatcher.dispatch(backup, handshaken: true)
                XCTAssertFalse(after.response.error?.message.contains("in progress") ?? false, "reservation is released after failure")
            }
        }
    }

    func testServiceDataBackupInspectAndVerifyNeedNoServiceTarget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("service-backup-dispatch-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data("payload".utf8).write(to: source.appendingPathComponent("value"))
        let bundle = root.appendingPathComponent("bundle", isDirectory: true)
        _ = try ServiceDataBackupStore.create(from: source, at: bundle, engine: "postgresql", instance: "main", packageIdentifier: "postgresql-18.6")
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: ProjectRegistry(store: store))
        for action in [ServiceDataBackupAction.inspect, .verify] {
            let response = await dispatcher.dispatch(.init(method: .serviceDataBackup, params: .serviceDataBackup(.init(backupAction: action, path: bundle.path))), handshaken: true).response
            guard case .serviceDataBackup(let result)? = response.result else { return XCTFail("expected \(action) result, got \(String(describing: response.error))") }
            XCTAssertEqual(result.backupAction, action)
            XCTAssertEqual(result.backup?.manifest.instance, "main")
        }
        let encoded = try IPCCodec.encode(IPCRequest(method: .serviceDataBackup, params: .serviceDataBackup(.init(backupAction: .verify, path: bundle.path))))
        let decoded = try IPCCodec.decode(IPCRequest.self, from: encoded)
        XCTAssertEqual(try decoded.params?.decode(ServiceDataBackupRequest.self).backupAction, .verify)
    }

    func testProjectRouteCreationRetriesWithSameDurableRouteID() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-route-activation-\(UUID().uuidString)", isDirectory: true)
        let projectRoot = root.appendingPathComponent("shop", isDirectory: true)
        try FileManager.default.createDirectory(at: projectRoot.appendingPathComponent("custom-webroot"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try Data("version: 2\nphp: \"8.4\"\nweb:\n  host: shop.test\n  documentRoot: custom-webroot\n  secure: false\n  createRoute: true\n".utf8).write(to: projectRoot.appendingPathComponent("vaelen.yml"))

        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let project = try await registry.link(path: projectRoot, name: "shop")
        let routes = RouteIntentRepository(store: store)
        let router = ProjectRouteActivationRouter()
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: registry, router: router, routeRepository: routes)
        let package = PHPPackage(version: "8.4.24", architecture: "arm64", packagePath: root.path, cliPath: "/fixture/php", fpmPath: "/fixture/php-fpm", source: "fixture", cliSHA256: "", fpmSHA256: "", installedAt: Date())
        await dispatcher.setProjectReadinessTestOverride(.init(
            phpPackage: package,
            phpStatus: .init(version: package.version, package: package, state: .running, pid: 123, socket: root.appendingPathComponent("php.sock").path, health: "healthy", isDefault: true),
            dns: .init(state: .installed, ownership: .vaelen, health: "healthy"),
            ports: .init(state: .healthy)
        ))
        let request = IPCRequest(method: .projectActivate, params: .projectEnvironment(.init(selector: project.id?.rawValue.uuidString, workingDirectory: root.path)))

        let first = await dispatcher.dispatch(request, handshaken: true).response
        guard case .projectActivation(let firstResult)? = first.result else { return XCTFail("expected project activation result") }
        XCTAssertTrue([ProjectReconciliationExecutionState.failed, .partial].contains(firstResult.execution.state))
        let firstRouteResult = firstResult.execution.operations.first(where: { $0.operationID == "route.create" })
        XCTAssertEqual(firstRouteResult?.state, .failed, firstRouteResult?.message ?? "missing route result")
        let retained = try XCTUnwrap(routes.all().first)
        let expectedSocket = root.appendingPathComponent("php.sock").path
        XCTAssertEqual(retained.projectID, project.id?.rawValue)
        XCTAssertEqual(retained.projectPath, project.rootPath.string)
        XCTAssertEqual(retained.route.hostname, "shop.test")
        XCTAssertEqual(retained.route.target, .fastCGI(socketPath: expectedSocket, documentRoot: projectRoot.appendingPathComponent("custom-webroot").path))

        let retry = await dispatcher.dispatch(request, handshaken: true).response
        guard case .projectActivation(let retryResult)? = retry.result else { return XCTFail("expected retry activation result") }
        XCTAssertEqual(retryResult.execution.state, .succeeded)
        XCTAssertEqual(retryResult.execution.finalPlan.state, .satisfied)
        XCTAssertEqual(retryResult.execution.operations.first(where: { $0.operationID == "route.create" })?.state, .succeeded)
        let persistedAfterRetry = try routes.all()
        XCTAssertEqual(persistedAfterRetry.count, 1)
        XCTAssertEqual(persistedAfterRetry.first?.route.id, retained.route.id)
        let liveRoutes = try await router.observedRoutes()
        XCTAssertEqual(liveRoutes, [retained.route])
    }

    @MainActor
    func testLocalProxyCreatePersistsAndRemovePreservesUnrelatedSameHostRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("local-proxy-dispatcher-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let routeRepository = RouteIntentRepository(store: store)
        let proxyRepository = try LocalProxyRepository(databaseURL: root.appendingPathComponent("state/proxies.sqlite"))
        let router = ParkReconciliationTestRouter()
        func makeDispatcher() throws -> CoreRequestDispatcher {
            try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router,
                routeRepository: routeRepository, localProxyRepository: proxyRepository)
        }
        let dispatcher = try makeDispatcher()
        let add = await dispatcher.dispatch(IPCRequest(method: .localProxyAdd,
            params: .localProxyCreate(.init(hostname: "preview.test", upstreamURL: "http://127.0.0.1:1"))), handshaken: true)
        XCTAssertNil(add.response.error)
        XCTAssertEqual(try routeRepository.all().count, 1)
        XCTAssertEqual(try routeRepository.all().first?.route.tls, .local)
        XCTAssertEqual(try proxyRepository.list().count, 1)

        let recoveredDispatcher = try makeDispatcher()
        let list = await recoveredDispatcher.dispatch(IPCRequest(method: .localProxyList), handshaken: true)
        guard case .localProxyList(let result)? = list.response.result else { return XCTFail("persisted proxy was not listed") }
        XCTAssertEqual(result.proxies.map(\.hostname), ["preview.test"])
        XCTAssertEqual(result.proxies.first?.ownershipPhase, .active)

        let remove = await recoveredDispatcher.dispatch(IPCRequest(method: .localProxyRemove,
            params: .localProxyRemove(.init(hostname: "preview.test"))), handshaken: true)
        XCTAssertNil(remove.response.error)
        XCTAssertTrue(try routeRepository.all().isEmpty)
        XCTAssertTrue(try proxyRepository.list().isEmpty)

        let unrelated = RouteIntent(route: Route(hostname: "preview.test", target: .staticFiles(documentRoot: root.path), tls: .disabled))
        try routeRepository.upsert(unrelated)
        let conflictDispatcher = try makeDispatcher()
        let conflict = await conflictDispatcher.dispatch(IPCRequest(method: .localProxyAdd,
            params: .localProxyCreate(.init(hostname: "preview.test", upstreamURL: "http://127.0.0.1:1"))), handshaken: true)
        XCTAssertNotNil(conflict.response.error)
        XCTAssertEqual(try routeRepository.all(), [unrelated])
        XCTAssertTrue(try proxyRepository.list().isEmpty)
    }

    func testLegacyDisabledProxyIsUpgradedToLocalTLSOnReAdd() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("local-proxy-tls-upgrade-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let routeRepository = RouteIntentRepository(store: store)
        let proxyRepository = try LocalProxyRepository(databaseURL: root.appendingPathComponent("state/proxies.sqlite"))
        let legacyRoute = Route(hostname: "legacy.test", target: .http(host: "127.0.0.1", port: 8080), tls: .disabled)
        try routeRepository.upsert(RouteIntent(route: legacyRoute))
        try proxyRepository.createPrepared(route: legacyRoute, expectedRoute: legacyRoute)
        try proxyRepository.activate(routeID: legacyRoute.id, expectedRoute: legacyRoute)
        let router = ParkReconciliationTestRouter(routes: [legacyRoute])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry,
            router: router, routeRepository: routeRepository, localProxyRepository: proxyRepository)

        let add = await dispatcher.dispatch(IPCRequest(method: .localProxyAdd,
            params: .localProxyCreate(.init(hostname: "legacy.test", upstreamURL: "http://127.0.0.1:8080"))), handshaken: true)

        XCTAssertNil(add.response.error)
        let persisted = try routeRepository.all()
        XCTAssertEqual(persisted.count, 1)
        XCTAssertEqual(persisted.first?.route.tls, .local)
        XCTAssertEqual(persisted.first?.route.target, legacyRoute.target)
        XCTAssertEqual(try proxyRepository.list().count, 1)
        XCTAssertEqual(try proxyRepository.list().first?.phase, .active)
        let observed = try await router.observedRoutes()
        XCTAssertEqual(observed.map(\.tls), [.local])
    }

    func testLegacyDisabledProxyUpgradeRecoversWhenRemovalInitiallyFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("local-proxy-tls-upgrade-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let routeRepository = RouteIntentRepository(store: store)
        let proxyRepository = try LocalProxyRepository(databaseURL: root.appendingPathComponent("state/proxies.sqlite"))
        let legacyRoute = Route(hostname: "legacy.test", target: .http(host: "127.0.0.1", port: 8080), tls: .disabled)
        try routeRepository.upsert(RouteIntent(route: legacyRoute))
        try proxyRepository.createPrepared(route: legacyRoute, expectedRoute: legacyRoute)
        try proxyRepository.activate(routeID: legacyRoute.id, expectedRoute: legacyRoute)
        let router = ParkReconciliationTestRouter(routes: [legacyRoute])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry,
            router: router, routeRepository: routeRepository, localProxyRepository: proxyRepository)
        let request = IPCRequest(method: .localProxyAdd,
            params: .localProxyCreate(.init(hostname: "legacy.test", upstreamURL: "http://127.0.0.1:8080")))
        await router.failNextApply()
        let first = await dispatcher.dispatch(request, handshaken: true)
        XCTAssertNotNil(first.response.error)
        await router.replaceObservedRoutes([])
        let retry = await dispatcher.dispatch(request, handshaken: true)
        XCTAssertNil(retry.response.error)
        let persisted = try routeRepository.all()
        XCTAssertEqual(persisted.count, 1)
        XCTAssertEqual(persisted.first?.route.tls, .local)
        XCTAssertEqual(try proxyRepository.list().count, 1)
        XCTAssertEqual(try proxyRepository.list().first?.phase, .active)
    }

    func testSecureSitesByDefaultReadsStoredFalsePreference() async throws {
        let secureKey = "dev.vaelen.settings.sitesSecureHTTPS" as CFString
        let secureDomain = "dev.vaelen.app" as CFString
        let previousSecureValue = CFPreferencesCopyAppValue(secureKey, secureDomain)
        CFPreferencesSetAppValue(secureKey, false as CFPropertyList, secureDomain)
        CFPreferencesAppSynchronize(secureDomain)
        defer {
            CFPreferencesSetAppValue(secureKey, previousSecureValue, secureDomain)
            CFPreferencesAppSynchronize(secureDomain)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("secure-pref-read-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), router: ParkReconciliationTestRouter())
        let secure = await dispatcher.secureSitesByDefault
        XCTAssertFalse(secure)
    }

    func testSecureSitesByDefaultPrefersStoredValueAndDefaultsTrue() {
        XCTAssertTrue(CoreRequestDispatcher.secureSitesByDefault(preferenceValue: nil))
        XCTAssertTrue(CoreRequestDispatcher.secureSitesByDefault(preferenceValue: true))
        XCTAssertFalse(CoreRequestDispatcher.secureSitesByDefault(preferenceValue: false))
    }

    func testLocalProxyDeletionCleanupRetainsOwnershipWhileRouteIntentRemains() async throws {
        for stopped in [true, false] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("local-proxy-delete-recovery-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
            let registry = ProjectRegistry(store: store)
            let routeRepository = RouteIntentRepository(store: store)
            let proxyRepository = try LocalProxyRepository(databaseURL: root.appendingPathComponent("state/proxies.sqlite"))
            let router = ParkReconciliationTestRouter()
            let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router,
                routeRepository: routeRepository, localProxyRepository: proxyRepository)
            let unrelated = RouteIntent(route: Route(hostname: "unrelated.test", target: .staticFiles(documentRoot: root.path), tls: .disabled))
            try routeRepository.upsert(unrelated)
            let add = await dispatcher.dispatch(IPCRequest(method: .localProxyAdd,
                params: .localProxyCreate(.init(hostname: "recover.test", upstreamURL: "http://127.0.0.1:1"))), handshaken: true)
            XCTAssertNil(add.response.error)
            let proxy = try XCTUnwrap(proxyRepository.list().first)

            try store.execute("CREATE TRIGGER reject_proxy_route_delete BEFORE DELETE ON route_intents WHEN OLD.id = '\(proxy.routeID.description)' BEGIN SELECT RAISE(ABORT, 'fixture blocks route deletion'); END")
            let remove = await dispatcher.dispatch(IPCRequest(method: .localProxyRemove,
                params: .localProxyRemove(.init(hostname: "recover.test"))), handshaken: true)
            XCTAssertNotNil(remove.response.error, "the injected persistence failure must surface to the caller")
            XCTAssertEqual(try routeRepository.all().first(where: { $0.route.id == proxy.routeID }), RouteIntent(route: proxy.route))
            XCTAssertEqual(try proxyRepository.list().first?.phase, .deleting)

            if stopped {
                try await router.stop()
            } else {
                await router.replaceObservedRoutes([])
            }
            let cleanupAttempt = await dispatcher.dispatch(IPCRequest(method: .localProxyList), handshaken: true)
            XCTAssertNil(cleanupAttempt.response.error)
            guard case .localProxyList(let result)? = cleanupAttempt.response.result else { return XCTFail("deleting proxy should remain visible for retry") }
            XCTAssertEqual(result.proxies.map(\.hostname), ["recover.test"])
            XCTAssertEqual(result.proxies.first?.ownershipPhase, .deleting)
            let retainedRoutes = try routeRepository.all()
            XCTAssertEqual(retainedRoutes.count, 2)
            XCTAssertTrue(retainedRoutes.contains(where: { $0.route.id == proxy.routeID }))
            XCTAssertTrue(retainedRoutes.contains(where: { $0.route.id == unrelated.route.id }))
            XCTAssertEqual(try proxyRepository.list().map(\.routeID), [proxy.routeID])

            try store.execute("DROP TRIGGER reject_proxy_route_delete")
            let retry = await dispatcher.dispatch(IPCRequest(method: .localProxyRemove,
                params: .localProxyRemove(.init(hostname: "recover.test"))), handshaken: true)
            XCTAssertNil(retry.response.error)
            XCTAssertEqual(try routeRepository.all().map(\.route.id), [unrelated.route.id])
            XCTAssertTrue(try proxyRepository.list().isEmpty)
        }
    }

    func testStartupReconcilesDeletingProxyBeforeReleasingOwnership() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("local-proxy-startup-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let routeRepository = RouteIntentRepository(store: store)
        let proxyRepository = try LocalProxyRepository(databaseURL: root.appendingPathComponent("state/proxies.sqlite"))
        let proxyRoute = Route(hostname: "recover.test", target: .http(host: "127.0.0.1", port: 8080), tls: .disabled)
        let unrelated = RouteIntent(route: Route(hostname: "ordinary.test", target: .staticFiles(documentRoot: root.path), tls: .disabled))
        try routeRepository.upsert(RouteIntent(route: proxyRoute))
        try routeRepository.upsert(unrelated)
        try proxyRepository.createPrepared(route: proxyRoute, expectedRoute: proxyRoute)
        try proxyRepository.activate(routeID: proxyRoute.id, expectedRoute: proxyRoute)
        try proxyRepository.markDeleting(routeID: proxyRoute.id, expectedRoute: proxyRoute)
        let router = ParkReconciliationTestRouter(routes: [proxyRoute, unrelated.route])

        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry,
            router: router, routeRepository: routeRepository, localProxyRepository: proxyRepository)
        XCTAssertEqual(try routeRepository.all(), [unrelated], "restart recovery removes only the proxy's persisted intent")
        XCTAssertEqual(try proxyRepository.list().first?.phase, .deleting, "ownership remains until provider removal is confirmed")

        await router.failNextApply()
        do {
            try await dispatcher.reconcilePersistedRoutesOnStartup()
            XCTFail("failed provider apply must not release deleting ownership")
        } catch {
            XCTAssertEqual(try proxyRepository.list().first?.phase, .deleting)
        }

        await router.setFailObservations(true)
        try await dispatcher.reconcilePersistedRoutesOnStartup()
        XCTAssertEqual(try proxyRepository.list().first?.phase, .deleting, "an unavailable observation retains ownership for retry")

        await router.setFailObservations(false)
        try await dispatcher.reconcilePersistedRoutesOnStartup()
        XCTAssertTrue(try proxyRepository.list().isEmpty, "confirmed provider absence releases the deleting record")
        XCTAssertEqual(try routeRepository.all(), [unrelated], "unrelated route intents remain unchanged")
        let observedAfterRecovery = try await router.observedRoutes()
        XCTAssertEqual(observedAfterRecovery, [unrelated.route], "startup reconciliation forwards only retained routes")
    }

    func testParkReconcileReportsAndSkipsDuplicateChildNamesAcrossParents() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-name-collision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let firstParent = root.appendingPathComponent("first", isDirectory: true)
        let secondParent = root.appendingPathComponent("second", isDirectory: true)
        let firstChild = firstParent.appendingPathComponent("shared-name", isDirectory: true)
        let secondChild = secondParent.appendingPathComponent("shared-name", isDirectory: true)
        try makeWordPress(at: firstChild)
        try makeWordPress(at: secondChild)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: firstParent)
        try await registry.park(path: secondParent)
        let repository = RouteIntentRepository(store: store)
        let router = ParkReconciliationTestRouter()
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        let result = try await dispatcher.reconcileParkedProjectRoutes()

        XCTAssertTrue(result.conflicts.contains { $0.contains("shared-name.test") && $0.contains(firstChild.path) && $0.contains(secondChild.path) })
        XCTAssertTrue(result.added.isEmpty)
        XCTAssertTrue(try repository.all().isEmpty)
        XCTAssertTrue(try repository.parkRouteOwnerships().isEmpty)
        let appliedRoutes = try await router.observedRoutes()
        XCTAssertTrue(appliedRoutes.isEmpty)
    }

    func testParkReconcileSkipsChildCollidingWithExplicitRouteWithoutChangingIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-explicit-collision-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        let child = parent.appendingPathComponent("taken", isDirectory: true)
        try makeWordPress(at: child)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: parent)
        let explicit = RouteIntent(route: Route(hostname: "taken.test", target: .staticFiles(documentRoot: root.appendingPathComponent("elsewhere").path), tls: .local))
        let repository = RouteIntentRepository(store: store)
        try repository.upsert(explicit)
        let router = ParkReconciliationTestRouter(routes: [explicit.route])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        let result = try await dispatcher.reconcileParkedProjectRoutes()

        XCTAssertTrue(result.conflicts.contains { $0.contains("taken.test") })
        XCTAssertEqual(try repository.all(), [explicit])
        XCTAssertTrue(try repository.parkRouteOwnerships().isEmpty)
        let appliedRoutes = try await router.observedRoutes()
        XCTAssertEqual(appliedRoutes, [explicit.route])
    }

    func testExactExplicitHostnameAndDocumentRootIsSilentAndNeverParkOwned() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-exact-existing-route-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        let child = parent.appendingPathComponent("already-served", isDirectory: true)
        try makeWordPress(at: child)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: parent)
        let explicit = RouteIntent(route: Route(hostname: "already-served.test", target: .staticFiles(documentRoot: child.path), tls: .local))
        let repository = RouteIntentRepository(store: store)
        try repository.upsert(explicit)
        let router = ParkReconciliationTestRouter(routes: [explicit.route])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        let result = try await dispatcher.reconcileParkedProjectRoutes()

        XCTAssertTrue(result.conflicts.isEmpty)
        XCTAssertTrue(result.added.isEmpty)
        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertEqual(try repository.all(), [explicit])
        XCTAssertTrue(try repository.parkRouteOwnerships().isEmpty)
        let appliedRoutes = try await router.observedRoutes()
        XCTAssertEqual(appliedRoutes, [explicit.route])
    }

    func testParkChildRemovalDeletesOnlyOwnedRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-child-removal-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        let child = parent.appendingPathComponent("removed-child", isDirectory: true)
        try makeWordPress(at: child)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: parent)
        let route = Route(hostname: "removed-child.test", target: .fastCGI(socketPath: "/fixture/php.sock", documentRoot: child.path), tls: .disabled)
        let parentPath = CanonicalPathService().canonicalize(parent).string
        let childPath = CanonicalPathService().canonicalize(child).string
        let repository = RouteIntentRepository(store: store)
        try repository.insertParkOwnedRoute(RouteIntent(route: route, projectPath: childPath), parentPath: parentPath, childPath: childPath)
        let router = ParkReconciliationTestRouter(routes: [route])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)
        try FileManager.default.removeItem(at: child)

        let result = try await dispatcher.reconcileParkedProjectRoutes()

        XCTAssertEqual(result.removed, ["removed-child.test"])
        XCTAssertTrue(try repository.all().isEmpty)
        XCTAssertTrue(try repository.parkRouteOwnerships().isEmpty)
        let appliedRoutes = try await router.observedRoutes()
        XCTAssertTrue(appliedRoutes.isEmpty)
    }

    func testParkChildRenameRemovesOldOwnedRouteAndPreservesNewExplicitRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-child-rename-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        let oldChild = parent.appendingPathComponent("old-name", isDirectory: true)
        let newChild = parent.appendingPathComponent("new-name", isDirectory: true)
        try makeWordPress(at: oldChild)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: parent)
        let parentPath = CanonicalPathService().canonicalize(parent).string
        let oldPath = CanonicalPathService().canonicalize(oldChild).string
        let oldRoute = Route(hostname: "old-name.test", target: .fastCGI(socketPath: "/fixture/php.sock", documentRoot: oldPath), tls: .disabled)
        let newRoute = Route(hostname: "new-name.test", target: .staticFiles(documentRoot: newChild.path), tls: .local)
        let oldIntent = RouteIntent(route: oldRoute, projectPath: oldPath)
        let newIntent = RouteIntent(route: newRoute)
        let repository = RouteIntentRepository(store: store)
        try repository.insertParkOwnedRoute(oldIntent, parentPath: parentPath, childPath: oldPath)
        try repository.upsert(newIntent)
        let router = ParkReconciliationTestRouter(routes: [oldRoute, newRoute])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)
        try FileManager.default.moveItem(at: oldChild, to: newChild)

        let result = try await dispatcher.reconcileParkedProjectRoutes()

        XCTAssertEqual(result.removed, ["old-name.test"])
        XCTAssertTrue(result.conflicts.isEmpty)
        XCTAssertEqual(try repository.all(), [newIntent])
        XCTAssertTrue(try repository.parkRouteOwnerships().isEmpty)
        let appliedRoutes = try await router.observedRoutes()
        XCTAssertEqual(appliedRoutes, [newRoute])
    }

    func testCoreStartupReconcilesPreviouslyParkedOwnedRouteWithoutParkCommand() async throws {
        let secureKey = "dev.vaelen.settings.sitesSecureHTTPS" as CFString
        let secureDomain = "dev.vaelen.app" as CFString
        let previousSecureValue = CFPreferencesCopyAppValue(secureKey, secureDomain)
        CFPreferencesSetAppValue(secureKey, true as CFPropertyList, secureDomain)
        CFPreferencesAppSynchronize(secureDomain)
        defer {
            CFPreferencesSetAppValue(secureKey, previousSecureValue, secureDomain)
            CFPreferencesAppSynchronize(secureDomain)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-startup-reconcile-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        let child = parent.appendingPathComponent("startup-child", isDirectory: true)
        try makeWordPress(at: child)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: parent)
        let parentPath = CanonicalPathService().canonicalize(parent).string
        let childPath = CanonicalPathService().canonicalize(child).string
        let route = Route(hostname: "startup-child.test", target: .fastCGI(socketPath: "/fixture/php.sock", documentRoot: childPath), tls: .local)
        let repository = RouteIntentRepository(store: store)
        try repository.insertParkOwnedRoute(RouteIntent(route: route, projectPath: childPath), parentPath: parentPath, childPath: childPath)
        let router = ParkReconciliationTestRouter()
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        try await dispatcher.reconcilePersistedRoutesOnStartup()

        let appliedRoutes = try await router.observedRoutes()
        XCTAssertEqual(appliedRoutes, [route])
        XCTAssertEqual(try repository.all().map(\.route), [route])
        XCTAssertEqual(try repository.parkRouteOwnerships(), [.init(routeID: route.id, parentPath: parentPath, childPath: childPath)])
        _ = await dispatcher.shutdownForParentExit()
    }

    func testStartupPrunesRoutesForGoneProjectsKeepsMissingFolderRouteUnserved() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("gone-project-prune-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let repository = RouteIntentRepository(store: store)
        let gonePath = root.appendingPathComponent("gone-project", isDirectory: true)
        try FileManager.default.createDirectory(at: gonePath, withIntermediateDirectories: true)
        let goneProject = try await registry.link(path: gonePath, name: "gone")
        let keptPath = root.appendingPathComponent("kept-project", isDirectory: true)
        try FileManager.default.createDirectory(at: keptPath, withIntermediateDirectories: true)
        let keptProject = try await registry.link(path: keptPath, name: "kept")
        let orphanPath = root.appendingPathComponent("orphan", isDirectory: true)
        try FileManager.default.createDirectory(at: orphanPath, withIntermediateDirectories: true)
        let goneRoute = Route(hostname: "gone.test", target: .staticFiles(documentRoot: goneProject.rootPath.string), tls: .local)
        let orphanRoute = Route(hostname: "orphan.test", target: .staticFiles(documentRoot: orphanPath.path), tls: .local)
        let keptRoute = Route(hostname: "kept.local", target: .staticFiles(documentRoot: keptProject.rootPath.string), tls: .disabled)
        let standaloneRoute = Route(hostname: "standalone.test", target: .staticFiles(documentRoot: root.path), tls: .local)
        try repository.upsert(RouteIntent(route: goneRoute, projectID: goneProject.id?.rawValue, projectPath: goneProject.rootPath.string))
        try repository.upsert(RouteIntent(route: orphanRoute, projectPath: orphanPath.path))
        try repository.upsert(RouteIntent(route: keptRoute, projectID: keptProject.id?.rawValue, projectPath: keptProject.rootPath.string))
        try repository.upsert(RouteIntent(route: standaloneRoute))
        try FileManager.default.removeItem(at: gonePath)
        let router = ParkReconciliationTestRouter(routes: [goneRoute, orphanRoute, keptRoute, standaloneRoute])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        try await dispatcher.reconcilePersistedRoutesOnStartup()

        let remaining = try repository.all()
        XCTAssertEqual(remaining.map(\.route.hostname).sorted(), ["gone.test", "kept.local", "standalone.test"])
        XCTAssertEqual(remaining.first(where: { $0.route.hostname == "kept.local" })?.route.tls, .disabled)
        let observedHostnames = try await router.observedRoutes().map(\.hostname).sorted()
        XCTAssertEqual(observedHostnames, ["kept.local", "standalone.test"])
        let linkedNames = try await registry.linkedProjects().map(\.name).sorted()
        XCTAssertEqual(linkedNames, ["gone", "kept"])
        _ = await dispatcher.shutdownForParentExit()
    }

    func testMissingFolderRouteIsServedAgainWhenFolderReturns() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("missing-folder-route-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let repository = RouteIntentRepository(store: store)
        let projectPath = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let linked = try await registry.link(path: projectPath, name: "returning")
        let route = Route(hostname: "returning.test", target: .staticFiles(documentRoot: linked.rootPath.string), tls: .local)
        try repository.upsert(RouteIntent(route: route, projectID: linked.id?.rawValue, projectPath: linked.rootPath.string))
        try FileManager.default.removeItem(at: projectPath)
        let router = ParkReconciliationTestRouter(routes: [route])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        try await dispatcher.reconcilePersistedRoutesOnStartup()

        XCTAssertEqual(try repository.all().map(\.route.hostname), ["returning.test"])
        let observedWhileMissing = try await router.observedRoutes()
        XCTAssertTrue(observedWhileMissing.isEmpty)

        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let freshProjects = try await registry.linkedProjects()
        let freshProject = try XCTUnwrap(freshProjects.first { $0.id == linked.id })
        _ = try await dispatcher.projectEnvironmentReport(for: freshProject)

        let observedAfterReturn = try await router.observedRoutes()
        XCTAssertEqual(observedAfterReturn.map(\.hostname), ["returning.test"])
        _ = await dispatcher.shutdownForParentExit()
    }

    func testProjectUnlinkRemovesItsRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("unlink-removes-route-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let repository = RouteIntentRepository(store: store)
        let projectPath = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let linked = try await registry.link(path: projectPath, name: "unlinkme")
        let route = Route(hostname: "unlinkme.test", target: .staticFiles(documentRoot: projectPath.path), tls: .local)
        try repository.upsert(RouteIntent(route: route, projectID: linked.id?.rawValue, projectPath: linked.rootPath.string))
        let router = ParkReconciliationTestRouter(routes: [route])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        let response = await dispatcher.dispatch(IPCRequest(method: .projectUnlink, params: .unlink(.init(path: projectPath.path, workingDirectory: root.path))), handshaken: true)

        XCTAssertNil(response.response.error)
        XCTAssertTrue(try repository.all().isEmpty)
        let observedAfterUnlink = try await router.observedRoutes()
        XCTAssertTrue(observedAfterUnlink.isEmpty)
        let remainingProjects = try await registry.linkedProjects()
        XCTAssertTrue(remainingProjects.isEmpty)
    }

    func testProjectUnlinkUnderParkedRootRemovesExplicitRouteButKeepsParkOwnedRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("unlink-under-park-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        let child = parent.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: child.appendingPathComponent("public"), withIntermediateDirectories: true)
        try Data("artisan".utf8).write(to: child.appendingPathComponent("artisan"))
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: parent)
        let linked = try await registry.link(path: child, name: "child-link")
        let repository = RouteIntentRepository(store: store)
        let parentPath = CanonicalPathService().canonicalize(parent).string
        let childPath = CanonicalPathService().canonicalize(child).string
        let parkRoute = Route(hostname: "child.test", target: .staticFiles(documentRoot: child.appendingPathComponent("public").path), tls: .disabled)
        try repository.insertParkOwnedRoute(RouteIntent(route: parkRoute, projectPath: childPath), parentPath: parentPath, childPath: childPath)
        let explicitRoute = Route(hostname: "child-link-test.test", target: .staticFiles(documentRoot: child.appendingPathComponent("public").path), tls: .local)
        try repository.upsert(RouteIntent(route: explicitRoute, projectID: linked.id?.rawValue, projectPath: childPath))
        let router = ParkReconciliationTestRouter(routes: [parkRoute, explicitRoute])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        let response = await dispatcher.dispatch(IPCRequest(method: .projectUnlink, params: .unlink(.init(path: child.path, workingDirectory: root.path))), handshaken: true)

        XCTAssertNil(response.response.error)
        let remaining = try repository.all()
        XCTAssertEqual(remaining.map(\.route.hostname), ["child.test"])
        XCTAssertNil(remaining.first?.projectID)
        XCTAssertEqual(try repository.parkRouteOwnerships().map(\.routeID), [parkRoute.id])
        let observed = try await router.observedRoutes()
        XCTAssertEqual(observed, [parkRoute])
    }

    func testUnavailableParkedParentScanDoesNotDeletePreviouslyOwnedRoute() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-incomplete-scan-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        let child = parent.appendingPathComponent("still-owned", isDirectory: true)
        try makeWordPress(at: child)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: parent)
        let parentPath = CanonicalPathService().canonicalize(parent).string
        let childPath = CanonicalPathService().canonicalize(child).string
        let route = Route(hostname: "still-owned.test", target: .fastCGI(socketPath: "/fixture/php.sock", documentRoot: childPath), tls: .disabled)
        let repository = RouteIntentRepository(store: store)
        let intent = RouteIntent(route: route, projectPath: childPath)
        try repository.insertParkOwnedRoute(intent, parentPath: parentPath, childPath: childPath)
        let router = ParkReconciliationTestRouter(routes: [route])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)
        try FileManager.default.removeItem(at: parent)

        let result = try await dispatcher.reconcileParkedProjectRoutes()

        XCTAssertTrue(result.removed.isEmpty)
        XCTAssertTrue(result.issues.contains { $0.contains("left unchanged") })
        XCTAssertEqual(try repository.all(), [intent])
        XCTAssertEqual(try repository.parkRouteOwnerships(), [.init(routeID: route.id, parentPath: parentPath, childPath: childPath)])
        let appliedRoutes = try await router.observedRoutes()
        XCTAssertEqual(appliedRoutes, [route])
    }

    func testParkReconcileUpgradesParkOwnedRouteToSecureByDefault() async throws {
        let secureKey = "dev.vaelen.settings.sitesSecureHTTPS" as CFString
        let secureDomain = "dev.vaelen.app" as CFString
        let previousSecureValue = CFPreferencesCopyAppValue(secureKey, secureDomain)
        CFPreferencesSetAppValue(secureKey, true as CFPropertyList, secureDomain)
        CFPreferencesAppSynchronize(secureDomain)
        defer {
            CFPreferencesSetAppValue(secureKey, previousSecureValue, secureDomain)
            CFPreferencesAppSynchronize(secureDomain)
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-tls-upgrade-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let parent = root.appendingPathComponent("workspace", isDirectory: true)
        let child = parent.appendingPathComponent("upgraded-child", isDirectory: true)
        try makeWordPress(at: child)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        try await registry.park(path: parent)
        let parentPath = CanonicalPathService().canonicalize(parent).string
        let childPath = CanonicalPathService().canonicalize(child).string
        let route = Route(hostname: "upgraded-child.test", target: .fastCGI(socketPath: "/fixture/php.sock", documentRoot: childPath), tls: .disabled)
        let repository = RouteIntentRepository(store: store)
        try repository.insertParkOwnedRoute(RouteIntent(route: route, projectPath: childPath), parentPath: parentPath, childPath: childPath)
        let router = ParkReconciliationTestRouter(routes: [route])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        let result = try await dispatcher.reconcileParkedProjectRoutes()

        XCTAssertTrue(result.removed.isEmpty)
        let persisted = try repository.all()
        XCTAssertEqual(persisted.count, 1)
        XCTAssertEqual(persisted.first?.route.id, route.id)
        XCTAssertEqual(persisted.first?.route.tls, .local)
        XCTAssertEqual(persisted.first?.route.target, route.target)
        XCTAssertEqual(try repository.parkRouteOwnerships().count, 1)
        let appliedRoutes = try await router.observedRoutes()
        XCTAssertEqual(appliedRoutes.map(\.tls), [.local])
    }

    @discardableResult
    private func makeWordPress(at root: URL) throws -> URL {
        try FileManager.default.createDirectory(at: root.appendingPathComponent("wp-admin"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("wp-includes"), withIntermediateDirectories: true)
        try Data("<?php\n".utf8).write(to: root.appendingPathComponent("wp-config.php"))
        try Data("<?php echo 'fixture';\n".utf8).write(to: root.appendingPathComponent("index.php"))
        return root
    }

    func testProjectObservationSnapshotReusesSharedProbesAndPreservesReportValues() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-observation-snapshot-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let firstPath = try makeWordPress(at: root.appendingPathComponent("first"))
        let secondPath = try makeWordPress(at: root.appendingPathComponent("second"))
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let first = try await registry.link(path: firstPath)
        let second = try await registry.link(path: secondPath)
        let router = ParkReconciliationTestRouter()
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: RouteIntentRepository(store: store))

        let oldResponse = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: first.id?.rawValue.uuidString, workingDirectory: root.path))), handshaken: true).response
        guard case .projectEnvironment(let oldReport)? = oldResponse.result else { return XCTFail("Expected the existing individual-report API") }
        let countsAfterIndividual = await router.observationCounts()
        XCTAssertEqual(countsAfterIndividual.status, 1)
        XCTAssertEqual(countsAfterIndividual.routes, 1)

        let snapshotResponse = await dispatcher.dispatch(.init(method: .projectObservationSnapshot), handshaken: true).response
        guard case .projectObservationSnapshot(let snapshot)? = snapshotResponse.result else { return XCTFail("Expected a shared observation snapshot") }
        let firstResponse = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: first.id?.rawValue.uuidString, workingDirectory: root.path, snapshotID: snapshot.snapshotID))), handshaken: true).response
        let secondResponse = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: second.id?.rawValue.uuidString, workingDirectory: root.path, snapshotID: snapshot.snapshotID))), handshaken: true).response
        guard case .projectEnvironment(let firstReport)? = firstResponse.result,
              case .projectEnvironment(let secondReport)? = secondResponse.result else { return XCTFail("Both per-project reports should complete independently") }

        XCTAssertEqual(firstReport.report, oldReport.report, "Snapshot-backed diagnostics preserve existing report semantics")
        XCTAssertEqual(secondReport.report.identity.name, "second")
        let finalCounts = await router.observationCounts()
        XCTAssertEqual(finalCounts.status - countsAfterIndividual.status, 1, "Router status is sampled once for the shared refresh snapshot")
        XCTAssertEqual(finalCounts.routes - countsAfterIndividual.routes, 1, "Observed routes are sampled once for the shared refresh snapshot")
    }

    func testTwelveProjectRefreshSnapshotProbeAndLatencyTradeoff() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-observation-12-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        var projects = [Project]()
        for index in 0..<12 {
            let path = try makeWordPress(at: root.appendingPathComponent("project-\(index)"))
            projects.append(try await registry.link(path: path))
        }
        let router = ParkReconciliationTestRouter()
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router)

        let individualStart = ContinuousClock.now
        for project in projects {
            let response = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: project.id?.rawValue.uuidString, workingDirectory: root.path))), handshaken: true).response
            guard case .projectEnvironment? = response.result else { return XCTFail("Existing individual report API failed") }
        }
        let individualDuration = individualStart.duration(to: .now)
        let afterIndividual = await router.observationCounts()
        XCTAssertEqual(afterIndividual.status, 12)
        XCTAssertEqual(afterIndividual.routes, 12)

        let snapshotStart = ContinuousClock.now
        let snapshotResponse = await dispatcher.dispatch(.init(method: .projectObservationSnapshot), handshaken: true).response
        guard case .projectObservationSnapshot(let snapshot)? = snapshotResponse.result else { return XCTFail("Snapshot request failed") }
        for project in projects {
            let response = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: project.id?.rawValue.uuidString, workingDirectory: root.path, snapshotID: snapshot.snapshotID))), handshaken: true).response
            guard case .projectEnvironment? = response.result else { return XCTFail("Snapshot report failed") }
        }
        let snapshotDuration = snapshotStart.duration(to: .now)
        let afterSnapshot = await router.observationCounts()
        XCTAssertEqual(afterSnapshot.status - afterIndividual.status, 1)
        XCTAssertEqual(afterSnapshot.routes - afterIndividual.routes, 1)
        print("[ProjectRefreshBench] 12 projects, Core dispatcher only (no socket/handshake): individual=\(individualDuration), shared-snapshot=\(snapshotDuration), router-status-probes=12→1, route-probes=12→1")
    }

    func testProjectCardDiscoveryScalesAcrossIsolatedTwelveThirtyAndHundredProjectFixtures() async throws {
        for count in [12, 30, 100] {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-card-scale-\(count)-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite")))
            for index in 0..<count {
                let path = try makeWordPress(at: root.appendingPathComponent("project-\(index)"))
                _ = try await registry.link(path: path)
            }
            let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry)

            let discoveryStart = ContinuousClock.now
            let discovered = await dispatcher.dispatch(.init(method: .projectList), handshaken: true).response
            let discoveryDuration = discoveryStart.duration(to: .now)
            guard case .projectList(let result)? = discovered.result else { return XCTFail("Project identity discovery failed at N=\(count)") }
            let projects = result.projects
            XCTAssertEqual(projects.count, count)
            XCTAssertTrue(projects.allSatisfy { !$0.name.isEmpty && !$0.path.isEmpty })
            print("[ProjectCardScale] isolated fixture count=\(count) identities=\(discoveryDuration) known-projects-published=\(projects.count)")

            let snapshot = await dispatcher.dispatch(.init(method: .projectObservationSnapshot), handshaken: true).response
            guard case .projectObservationSnapshot(let observation)? = snapshot.result else { return XCTFail("Shared observations failed at N=\(count)") }
            let reportStart = ContinuousClock.now
            var completed = 0
            var firstDetail: Duration?
            await withTaskGroup(of: Bool.self) { group in
                var next = 0
                let limit = min(4, projects.count)
                func submit(_ project: ProjectWire) {
                    group.addTask {
                        let response = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: project.id?.uuidString, workingDirectory: root.path, snapshotID: observation.snapshotID))), handshaken: true).response
                        if case .projectEnvironment? = response.result { return true }
                        return false
                    }
                }
                while next < limit { submit(projects[next]); next += 1 }
                while let success = await group.next() {
                    if success {
                        completed += 1
                        if firstDetail == nil { firstDetail = reportStart.duration(to: .now) }
                    }
                    if next < projects.count { submit(projects[next]); next += 1 }
                }
            }
            XCTAssertEqual(completed, count)
            print("[ProjectCardScale] isolated fixture count=\(count) firstFreshDetail=\(String(describing: firstDetail)) allFreshDetails=\(reportStart.duration(to: .now)) completed=\(completed)")
        }
    }

    func testSnapshotPerProjectFailureDoesNotInvalidateSiblingReport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-observation-partial-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let projectPath = try makeWordPress(at: root.appendingPathComponent("project"))
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite")))
        let project = try await registry.link(path: projectPath)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry)
        let snapshotResponse = await dispatcher.dispatch(.init(method: .projectObservationSnapshot), handshaken: true).response
        guard case .projectObservationSnapshot(let snapshot)? = snapshotResponse.result else { return XCTFail("Expected a shared observation snapshot") }

        let missingResponse = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: "missing", workingDirectory: root.path, snapshotID: snapshot.snapshotID))), handshaken: true).response
        XCTAssertNotNil(missingResponse.error, "A per-project failure should be reported only for that project")
        let validResponse = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: project.id?.rawValue.uuidString, workingDirectory: root.path, snapshotID: snapshot.snapshotID))), handshaken: true).response
        guard case .projectEnvironment(let report)? = validResponse.result else { return XCTFail("A sibling report remains available after another project fails") }
        XCTAssertEqual(report.report.identity.name, "project")
    }

    func testSnapshotExpiryAndCoreRestartReturnRecoverableTokenError() async throws {
        let now = Date()
        XCTAssertTrue(ProjectObservationSnapshotFreshness.isFresh(createdAt: now.addingTimeInterval(-29), now: now))
        XCTAssertFalse(ProjectObservationSnapshotFreshness.isFresh(createdAt: now.addingTimeInterval(-30), now: now))
        XCTAssertFalse(ProjectObservationSnapshotFreshness.isFresh(createdAt: now.addingTimeInterval(1), now: now))

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-observation-restart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let projectPath = try makeWordPress(at: root.appendingPathComponent("project"))
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite")))
        let project = try await registry.link(path: projectPath)
        let firstCore = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry)
        let snapshotResponse = await firstCore.dispatch(.init(method: .projectObservationSnapshot), handshaken: true).response
        guard case .projectObservationSnapshot(let snapshot)? = snapshotResponse.result else { return XCTFail("Expected snapshot") }

        let restartedCore = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 2), registry: registry)
        let staleResponse = await restartedCore.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: project.id?.rawValue.uuidString, workingDirectory: root.path, snapshotID: snapshot.snapshotID))), handshaken: true).response
        XCTAssertEqual(staleResponse.error?.code, .projectObservationSnapshotExpired)
        let recoveredResponse = await restartedCore.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: project.id?.rawValue.uuidString, workingDirectory: root.path))), handshaken: true).response
        guard case .projectEnvironment(let report)? = recoveredResponse.result else { return XCTFail("Fresh individual report should recover after Core restart") }
        XCTAssertEqual(report.report.identity.name, "project")
    }

    func testFailedSharedRouteProbeProducesPartialSnapshotAndUsableReport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-observation-probe-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let projectPath = try makeWordPress(at: root.appendingPathComponent("project"))
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite")))
        let project = try await registry.link(path: projectPath)
        let router = ParkReconciliationTestRouter(failObservations: true)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router)
        let snapshotResponse = await dispatcher.dispatch(.init(method: .projectObservationSnapshot), handshaken: true).response
        guard case .projectObservationSnapshot(let snapshot)? = snapshotResponse.result else { return XCTFail("One failed observation should not fail the whole snapshot") }
        let reportResponse = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: project.id?.rawValue.uuidString, workingDirectory: root.path, snapshotID: snapshot.snapshotID))), handshaken: true).response
        guard case .projectEnvironment(let report)? = reportResponse.result else { return XCTFail("Available project details should survive an unavailable route observation") }
        XCTAssertEqual(report.report.identity.name, "project")
        let counts = await router.observationCounts()
        XCTAssertEqual(counts.routes, 1)
    }

    func testSlowProjectInspectionDoesNotBlockSiblingReport() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-observation-slow-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let slowPath = try makeWordPress(at: root.appendingPathComponent("slow"))
        let fastPath = try makeWordPress(at: root.appendingPathComponent("fast"))
        let fifo = slowPath.appendingPathComponent("vaelen.yml")
        XCTAssertEqual(mkfifo(fifo.path, S_IRUSR | S_IWUSR), 0)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let slowProject = try await registry.link(path: slowPath)
        let fastProject = try await registry.link(path: fastPath)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry)
        let snapshotResponse = await dispatcher.dispatch(.init(method: .projectObservationSnapshot), handshaken: true).response
        guard case .projectObservationSnapshot(let snapshot)? = snapshotResponse.result else { return XCTFail("Expected a snapshot") }

        let writer = Task.detached {
            try await Task.sleep(for: .milliseconds(400))
            let descriptor = open(fifo.path, O_RDWR)
            guard descriptor >= 0 else { return }
            let bytes = Array("version: 1\n".utf8)
            _ = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress!, bytes.count) }
            close(descriptor)
        }
        let slowRequest = IPCRequest(method: .projectStatus, params: .projectEnvironment(.init(selector: slowProject.id?.rawValue.uuidString, workingDirectory: root.path, snapshotID: snapshot.snapshotID)))
        let slowTask = Task { await dispatcher.dispatch(slowRequest, handshaken: true).response }
        try await Task.sleep(for: .milliseconds(50))

        let start = ContinuousClock.now
        let fastResponse = await dispatcher.dispatch(.init(method: .projectStatus, params: .projectEnvironment(.init(selector: fastProject.id?.rawValue.uuidString, workingDirectory: root.path, snapshotID: snapshot.snapshotID))), handshaken: true).response
        let siblingLatency = start.duration(to: .now)
        guard case .projectEnvironment(let fastReport)? = fastResponse.result else { return XCTFail("Fast sibling report should complete while slow inspection is blocked") }
        XCTAssertEqual(fastReport.report.identity.name, "fast")
        XCTAssertLessThan(siblingLatency, .milliseconds(300), "One blocked project-file read must not stall sibling diagnostics")
        print("[ProjectRefreshIsolation] sibling completed in \(siblingLatency) while another project's vaelen.yml read was held for 400ms")
        _ = await slowTask.value
        try await writer.value
    }

    func testShutdownWaitBoundedReturnsImmediatelyWhenConditionAlreadyFalse() async {
        let cleared = await CoreRequestDispatcher.waitBounded(timeout: 5) { false }
        XCTAssertTrue(cleared)
    }

    func testShutdownWaitBoundedTimesOutWhenConditionStaysTrue() async {
        let started = Date()
        let cleared = await CoreRequestDispatcher.waitBounded(timeout: 0.3) { true }
        XCTAssertFalse(cleared)
        XCTAssertLessThan(Date().timeIntervalSince(started), 10)
    }

    func testShutdownWaitBoundedReturnsTrueWhenConditionClears() async {
        let flipTime = Date().addingTimeInterval(0.3)
        let cleared = await CoreRequestDispatcher.waitBounded(timeout: 10) { Date() < flipTime }
        XCTAssertTrue(cleared)
    }

    func testShutdownCancelsAndAwaitsInFlightParkRouteMonitor() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("park-monitor-shutdown-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let router = ParkMonitorTestRouter()
        let dispatcher = try CoreRequestDispatcher(
            runtime: CoreRuntime(version: "test", pid: 1),
            registry: ProjectRegistry(store: store),
            router: router,
            routeRepository: RouteIntentRepository(store: store),
            serviceIntents: ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        )
        await dispatcher.startParkedProjectRouteMonitoring(intervalSeconds: 1)
        for _ in 0..<100 {
            if await router.counts().started > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let entered = await router.counts()
        XCTAssertEqual(entered.started, 1, "the monitor should have entered one route observation")

        let shutdown = await dispatcher.shutdownForParentExit()
        let caddyShutdown = shutdown.components.first(where: { $0.component == "caddy" })
        XCTAssertEqual(caddyShutdown?.succeeded, true, "Core should finish its normal router shutdown after joining the monitor")
        let settled = await router.counts()
        XCTAssertEqual(settled.started, 1)
        XCTAssertEqual(settled.completed, 1, "shutdown must await the in-flight monitor scan")
        try await Task.sleep(for: .milliseconds(1_100))
        let afterCancellation = await router.counts()
        XCTAssertEqual(afterCancellation.started, settled.started, "the cancelled monitor must not start another scan after shutdown")
        XCTAssertEqual(afterCancellation.completed, settled.completed, "completed monitor work must remain settled after shutdown")
    }

    func testCoreStatusWaitsForSavedDNSAutostartAndFirstSnapshotIsHealthy() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("status-after-dns-autostart-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = root.appendingPathComponent("resolver/test")
        try FileManager.default.createDirectory(at: resolver.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("nameserver 192.0.2.53\n".utf8).write(to: resolver)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("dns", enabled: true)
        let responder = ShutdownTestResponder()
        let dns = DNSCapability(helper: StartupRaceDNSHelper(path: resolver.path), responder: responder, port: 49173, ledger: SystemModificationLedger(store: store))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: getpid()), registry: ProjectRegistry(store: store), dns: dns, serviceIntents: intents)

        await dispatcher.restoreServicesOnStartup()
        let began = Date()
        let coreReply = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        let elapsed = Date().timeIntervalSince(began)
        guard case .status(let coreStatus) = coreReply.response.result else { return XCTFail("expected Core status") }
        XCTAssertGreaterThanOrEqual(elapsed, 0.09, "bootstrap status must remain loading until the delayed saved DNS start settles")
        XCTAssertEqual(coreStatus.serviceIntents, ["dns"])
        XCTAssertNil(coreStatus.serviceIssues?["dns"])

        let dnsReply = await dispatcher.dispatch(IPCRequest(method: .dnsStatus), handshaken: true)
        guard case .dnsStatus(let dnsStatus) = dnsReply.response.result else { return XCTFail("expected authoritative DNS snapshot") }
        XCTAssertEqual(dnsStatus.dns.state, .installed)
        XCTAssertEqual(dnsStatus.dns.ownership, .vaelen)
        XCTAssertEqual(dnsStatus.dns.responderState, .ownedRunning)
        XCTAssertEqual(dnsStatus.dns.health, "healthy")
        XCTAssertEqual(try intents.failures()["dns"], nil)
    }

    func testSavedDNSOffRemainsOffAndFailedAutostartRemainsRetryable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("dns-off-and-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let offRoot = root.appendingPathComponent("off")
        try FileManager.default.createDirectory(at: offRoot, withIntermediateDirectories: true)
        let offStore = try SQLiteStateStore(databaseURL: offRoot.appendingPathComponent("state.sqlite"))
        let offIntents = ServiceIntentStore(url: offRoot.appendingPathComponent("service-intents.json"))
        let offResolver = offRoot.appendingPathComponent("resolver/test")
        let offDNS = DNSCapability(helper: ShutdownTestDNSHelper(path: offResolver.path), responder: ShutdownTestResponder(), ledger: SystemModificationLedger(store: offStore))
        let offDispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: getpid()), registry: ProjectRegistry(store: offStore), dns: offDNS, serviceIntents: offIntents)
        await offDispatcher.restoreServicesOnStartup()
        let offStatus = await offDispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let offCore) = offStatus.response.result else { return XCTFail("expected OFF Core status") }
        XCTAssertFalse(offCore.serviceIntents?.contains("dns") ?? true)
        let offDNSReply = await offDispatcher.dispatch(IPCRequest(method: .dnsStatus), handshaken: true)
        guard case .dnsStatus(let offDNSStatus) = offDNSReply.response.result else { return XCTFail("expected OFF DNS status") }
        XCTAssertEqual(offDNSStatus.dns.state, .notInstalled)
        XCTAssertEqual(offDNSStatus.dns.responderState, .stopped)

        let failedRoot = root.appendingPathComponent("failed")
        try FileManager.default.createDirectory(at: failedRoot.appendingPathComponent("resolver"), withIntermediateDirectories: true)
        let failedResolver = failedRoot.appendingPathComponent("resolver/test")
        let failedStore = try SQLiteStateStore(databaseURL: failedRoot.appendingPathComponent("state.sqlite"))
        let failedIntents = ServiceIntentStore(url: failedRoot.appendingPathComponent("service-intents.json"))
        try failedIntents.set("dns", enabled: true)
        let failedDNS = DNSCapability(helper: ShutdownTestDNSHelper(path: failedResolver.path), responder: ShutdownTestResponder(), port: 49174, ledger: SystemModificationLedger(store: failedStore))
        let failedDispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: getpid()), registry: ProjectRegistry(store: failedStore), dns: failedDNS, serviceIntents: failedIntents)
        await failedDispatcher.restoreServicesOnStartup()
        let failedReply = await failedDispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let failedStatus) = failedReply.response.result else { return XCTFail("expected failed-start status") }
        XCTAssertEqual(failedStatus.serviceIssues?["dns"], "macOS authorization for resolver changes is unavailable.")
    }

    func testStartupRestoresProjectClaimedServicesAndSurfacesPerInstanceFailure() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-claim-startup-recovery-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let repository = ServiceInstanceRepository(store: store)
        let project = LinkedProjectRecord(id: ProjectID(), name: "project", canonicalPath: root.path)
        try ProjectRepository(store: store).upsert(project)
        let name = try ProjectInstanceName("primary")
        let record = try ServiceInstanceRecord(id: .init(kind: .postgresql, name: name), packageIdentifier: PostgreSQLServiceModule.packageIdentifier, endpoint: .postgresql(port: 55432), dataDirectory: root.appendingPathComponent("postgresql").path)
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("database"), kind: .postgresql, instance: name, version: PostgreSQLServiceModule.packageIdentifier)
        try repository.replaceProjectClaims([binding], materializing: [record], for: project.id)
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), serviceIntents: intents, serviceInstances: repository)

        await dispatcher.restoreServicesOnStartup()
        let response = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let status) = response.response.result else { return XCTFail("expected Core status") }
        XCTAssertNotNil(status.serviceIssues?["project-service.postgresql.primary"])
        XCTAssertEqual(try repository.projectClaims(for: project.id), [binding])
        XCTAssertEqual(try repository.instance(record.id), record)
    }

    func testStartupClearsProjectServiceFailureAfterItsClaimIsReleased() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-claim-stale-failure-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let repository = ServiceInstanceRepository(store: store)
        let project = LinkedProjectRecord(id: ProjectID(), name: "project", canonicalPath: root.path)
        try ProjectRepository(store: store).upsert(project)
        let name = try ProjectInstanceName("primary")
        let record = try ServiceInstanceRecord(id: .init(kind: .postgresql, name: name), packageIdentifier: PostgreSQLServiceModule.packageIdentifier, endpoint: .postgresql(port: 55433), dataDirectory: root.appendingPathComponent("postgresql").path)
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("database"), kind: .postgresql, instance: name, version: PostgreSQLServiceModule.packageIdentifier)
        try repository.replaceProjectClaims([binding], materializing: [record], for: project.id)
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        let first = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), serviceIntents: intents, serviceInstances: repository)

        await first.restoreServicesOnStartup()
        let failed = await first.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let failedStatus) = failed.response.result else { return XCTFail("expected Core status") }
        XCTAssertNotNil(failedStatus.serviceIssues?["project-service.postgresql.primary"])

        try repository.removeProjectClaims(for: project.id)
        let restarted = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), serviceIntents: intents, serviceInstances: repository)
        await restarted.restoreServicesOnStartup()
        let recovered = await restarted.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let recoveredStatus) = recovered.response.result else { return XCTFail("expected Core status") }
        XCTAssertNil(recoveredStatus.serviceIssues?["project-service.postgresql.primary"])
    }

    func testPostgreSQLLifecycleIntentRestoresUnclaimedInstanceOnStartup() async throws {
        guard let package = ProcessInfo.processInfo.environment["VAELEN_TEST_POSTGRESQL_PACKAGE_ROOT"] else { throw XCTSkip("Run with the verified local PostgreSQL package.") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("pg-intent-restore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("layout"))
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let repository = ServiceInstanceRepository(store: store)
        let module = PostgreSQLServiceModule(layout: layout, repository: repository, packageRoot: URL(fileURLWithPath: package, isDirectory: true))
        let id = ServiceInstanceID(kind: .postgresql, name: try ProjectInstanceName("primary"))
        _ = try module.create(id: id, port: try PostgreSQLServiceModule.availableLoopbackPort())
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        let registry = ProjectRegistry(store: store)
        let first = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, postgresql: module, serviceIntents: intents, serviceInstances: repository)
        defer { try? module.stop(id: id) }

        let started = await first.dispatch(IPCRequest(method: .serviceInstanceLifecycle, params: .serviceInstanceLifecycle(.init(kind: .postgresql, action: .start, name: "primary"))), handshaken: true)
        XCTAssertNil(started.response.error)
        XCTAssertTrue(try intents.enabledServices().contains("postgresql:primary"))
        XCTAssertEqual(try module.status(id: id).health, "healthy")

        try module.stop(id: id)
        XCTAssertEqual(try module.status(id: id).health, "stopped")

        let restarted = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 2), registry: registry, postgresql: module, serviceIntents: ServiceIntentStore(url: root.appendingPathComponent("service-intents.json")), serviceInstances: repository)
        await restarted.restoreServicesOnStartup()
        let barrier = await restarted.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status = barrier.response.result else { return XCTFail("expected Core status") }
        XCTAssertEqual(try module.status(id: id).health, "healthy", "an intent-enabled unclaimed instance must come back on launch")

        let stopped = await restarted.dispatch(IPCRequest(method: .serviceInstanceLifecycle, params: .serviceInstanceLifecycle(.init(kind: .postgresql, action: .stop, name: "primary"))), handshaken: true)
        XCTAssertNil(stopped.response.error)
        XCTAssertFalse(try intents.enabledServices().contains("postgresql:primary"))
    }

    func testProjectUnlinkWaitsForStartupServiceRecoveryToFinish() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-claim-recovery-barrier-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let repository = ServiceInstanceRepository(store: store)
        let registry = ProjectRegistry(store: store)
        let projectPath = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let linked = try await registry.link(path: projectPath, name: "recovery")
        let project = try XCTUnwrap(linked.id)
        let name = try ProjectInstanceName("primary")
        let record = try ServiceInstanceRecord(id: .init(kind: .postgresql, name: name), packageIdentifier: PostgreSQLServiceModule.packageIdentifier, endpoint: .postgresql(port: 55434), dataDirectory: root.appendingPathComponent("postgresql").path)
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("database"), kind: .postgresql, instance: name, version: PostgreSQLServiceModule.packageIdentifier)
        try repository.replaceProjectClaims([binding], materializing: [record], for: project)
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("caddy", enabled: true)
        let router = BlockedRestoreRouter()
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, serviceIntents: intents, serviceInstances: repository)

        await dispatcher.restoreServicesOnStartup()
        for _ in 0..<100 {
            if await router.attemptCount() > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let attempts = await router.attemptCount()
        XCTAssertEqual(attempts, 1)

        let unlinkStarted = CompletionFlag()
        let unlinkCompleted = CompletionFlag()
        let unlink = Task {
            unlinkStarted.markCompleted()
            let response = await dispatcher.dispatch(IPCRequest(method: .projectUnlink, params: .unlink(.init(path: projectPath.path, workingDirectory: root.path))), handshaken: true)
            unlinkCompleted.markCompleted()
            return response
        }
        for _ in 0..<100 where !unlinkStarted.isCompleted() { try await Task.sleep(for: .milliseconds(5)) }
        XCTAssertTrue(unlinkStarted.isCompleted())
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertFalse(unlinkCompleted.isCompleted(), "project ownership must not change during startup recovery")
        XCTAssertEqual(try repository.projectClaims(for: project), [binding])

        let response = await unlink.value
        guard case .projectMutation = response.response.result else { return XCTFail("project unlink failed") }
        XCTAssertTrue(unlinkCompleted.isCompleted())
        XCTAssertTrue(try repository.projectClaims(for: project).isEmpty)
    }

    func testProjectPHPMutationWaitsForStartupServiceRecovery() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-php-recovery-barrier-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let projectPath = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let linked = try await registry.link(path: projectPath, name: "php-recovery")
        let projectID = try XCTUnwrap(linked.id)
        try await registry.setPHPOverride("8.3.0", for: projectID)
        let repository = ServiceInstanceRepository(store: store)
        let instanceName = try ProjectInstanceName("primary")
        let record = try ServiceInstanceRecord(id: .init(kind: .postgresql, name: instanceName), packageIdentifier: PostgreSQLServiceModule.packageIdentifier, endpoint: .postgresql(port: 55436), dataDirectory: root.appendingPathComponent("postgresql").path)
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("database"), kind: .postgresql, instance: instanceName, version: PostgreSQLServiceModule.packageIdentifier)
        try repository.replaceProjectClaims([binding], materializing: [record], for: projectID)
        let router = GatedRestoreRouter()
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("caddy", enabled: true)
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: registry, router: router, serviceIntents: intents, serviceInstances: repository)
        await dispatcher.restoreServicesOnStartup()
        await router.waitUntilStarted()

        let mutationFinished = CompletionFlag()
        let mutation = Task {
            let response = await dispatcher.dispatch(IPCRequest(method: .projectPHP, params: .projectPHP(.init(selector: nil, workingDirectory: projectPath.path, useDefault: true))), handshaken: true)
            mutationFinished.markCompleted()
            return response
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(mutationFinished.isCompleted())
        let overrideDuringRecovery = try await registry.phpOverride(for: projectID)
        XCTAssertEqual(overrideDuringRecovery, "8.3.0", "the selection must not change before startup recovery finishes")
        XCTAssertEqual(try repository.projectClaims(for: projectID), [binding], "the PHP activation must not alter service claims during startup recovery")

        await router.release()
        _ = await mutation.value
        XCTAssertTrue(mutationFinished.isCompleted())
    }

    func testProjectPHPSelectionRollsBackAndNamesCauseWhenVerificationFails() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-php-rollback-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let projectPath = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let linked = try await registry.link(path: projectPath, name: "php-rollback")
        let projectID = try XCTUnwrap(linked.id)
        try await registry.setPHPOverride("8.3.0", for: projectID)
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: registry)

        let response = await dispatcher.dispatch(IPCRequest(method: .projectPHP, params: .projectPHP(.init(selector: nil, workingDirectory: projectPath.path, useDefault: true))), handshaken: true)

        let message = try XCTUnwrap(response.response.error?.message)
        XCTAssertTrue(message.contains("rolled back because"), message)
        XCTAssertTrue(message.contains("previous PHP selection was restored"), message)
        let overrideAfter = try await registry.phpOverride(for: projectID)
        XCTAssertEqual(overrideAfter, "8.3.0")
    }

    func testEnsureCargoAuditWithoutRustToolchainNamesInstallStep() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("cargo-audit-preflight-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: registry, rust: RustToolchainManager(layout: layout))
        do {
            _ = try await dispatcher.ensureCargoAudit()
            XCTFail("missing Rust toolchain must fail the preflight")
        } catch let error as IPCErrorPayload {
            XCTAssertTrue(error.message.contains("Install the Rust toolchain in Settings"), error.message)
            XCTAssertFalse(error.message.contains("No such file"), error.message)
        }
    }

    func testStartupFailureDetailNamesCauseWithoutRawEnumValues() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("startup-detail-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: ProjectRegistry(store: store))

        let caddy = CoreRequestDispatcher.startupFailureDetail(CaddyRuntimeError.packageUnavailable)
        XCTAssertTrue(caddy.contains("Caddy package is not installed"), caddy)
        XCTAssertFalse(caddy.contains("packageUnavailable"), caddy)
        let mysql = CoreRequestDispatcher.startupFailureDetail(MySQLModuleError.packageMissing("8.4.11"))
        XCTAssertTrue(mysql.contains("MySQL 8.4.11 is not installed"), mysql)
        XCTAssertFalse(mysql.contains("packageMissing"), mysql)
        let mailpit = CoreRequestDispatcher.startupFailureDetail(MailpitModuleError.packageMissing("1.31.1"))
        XCTAssertTrue(mailpit.contains("Mailpit 1.31.1 is not installed"), mailpit)
        let php = CoreRequestDispatcher.startupFailureDetail(PHPModuleError.packageMissing("8.4.27"))
        XCTAssertTrue(php.contains("PHP 8.4.27 is not installed"), php)
        XCTAssertFalse(php.contains("packageMissing"), php)
    }

    func testMutationWaitingOnRecoveryIsRejectedAfterShutdownBegins() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-unlink-recovery-shutdown-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let repository = ServiceInstanceRepository(store: store)
        let registry = ProjectRegistry(store: store)
        let projectPath = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let linked = try await registry.link(path: projectPath, name: "shutdown-recovery")
        let projectID = try XCTUnwrap(linked.id)
        let name = try ProjectInstanceName("primary")
        let record = try ServiceInstanceRecord(id: .init(kind: .postgresql, name: name), packageIdentifier: PostgreSQLServiceModule.packageIdentifier, endpoint: .postgresql(port: 55435), dataDirectory: root.appendingPathComponent("postgresql").path)
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("database"), kind: .postgresql, instance: name, version: PostgreSQLServiceModule.packageIdentifier)
        try repository.replaceProjectClaims([binding], materializing: [record], for: projectID)
        let router = GatedRestoreRouter()
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("caddy", enabled: true)
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: registry, router: router, serviceIntents: intents, serviceInstances: repository)
        await dispatcher.restoreServicesOnStartup()
        await router.waitUntilStarted()

        let unlinkFinished = CompletionFlag()
        let unlink = Task {
            let response = await dispatcher.dispatch(IPCRequest(method: .projectUnlink, params: .unlink(.init(path: projectPath.path, workingDirectory: root.path))), handshaken: true)
            unlinkFinished.markCompleted()
            return response
        }
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertFalse(unlinkFinished.isCompleted())
        let shutdown = Task { await dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true) }
        for _ in 0..<100 where !(await dispatcher.isShutdownInProgress()) { try await Task.sleep(for: .milliseconds(5)) }
        let shutdownBegan = await dispatcher.isShutdownInProgress()
        XCTAssertTrue(shutdownBegan)
        await router.release()

        let response = await unlink.value
        XCTAssertEqual(response.response.error?.message, "Core shutdown is in progress. Retry after cleanup completes.")
        XCTAssertEqual(try repository.projectClaims(for: projectID), [binding], "the waiting unlink must not release claims after shutdown starts")
        _ = await shutdown.value
    }

    func testCoreRestartRestoresProjectClaimedMailpitWithoutGlobalIntent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("project-mailpit-core-restart-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var activeModule: MailpitModule?
        defer {
            do {
                if let activeModule, activeModule.status().state == .running { _ = try activeModule.stop() }
                if activeModule?.status().state == .running { XCTFail("Mailpit fixture did not stop; root preserved at \(root.path)") }
                else { try FileManager.default.removeItem(at: root) }
            } catch {
                XCTFail("Mailpit fixture cleanup failed; root preserved at \(root.path): \(error)")
            }
        }
        let fixture = try makeMailpitFixture(root: root, resistant: false)
        activeModule = fixture.module
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("mailpit-core", isDirectory: true))
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let repository = ServiceInstanceRepository(store: store)
        let registry = ProjectRegistry(store: store)
        let projectPath = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectPath, withIntermediateDirectories: true)
        let linked = try await registry.link(path: projectPath, name: "mailpit-recovery")
        let project = try XCTUnwrap(linked.id)
        let primary = try ProjectServiceBinding(alias: ProjectBindingAlias("smtp"), kind: .mailpit, instance: ProjectInstanceName("default"), version: "mailpit-\(MailpitModule.defaultVersion)")
        let secondary = try ProjectServiceBinding(alias: ProjectBindingAlias("inbox"), kind: .mailpit, instance: ProjectInstanceName("default"), version: "mailpit-\(MailpitModule.defaultVersion)")
        let record = try XCTUnwrap(fixture.module.projectBindingSnapshot().record)
        try repository.replaceProjectClaims([primary, secondary], materializing: [record], for: project)
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        let dnsPath = root.appendingPathComponent("resolver/test").path
        func isolatedPorts() -> StandardPortsCapability {
            StandardPortsCapability(
                privileged: ShutdownPortsFake(inspection: .init(anchorContent: nil, pfConfContent: nil), removals: ShutdownRemovalCounter()),
                paths: .init(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path),
                ledger: SystemModificationLedger(store: store),
                portOccupied: { _ in false },
                backendHealthy: { false }
            )
        }
        func isolatedDNS() -> DNSCapability {
            DNSCapability(helper: ShutdownTestDNSHelper(path: dnsPath), responder: ShutdownTestResponder(), port: 49174)
        }

        let firstCore = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, mailpit: fixture.module, dns: isolatedDNS(), ports: isolatedPorts(), serviceIntents: intents, serviceInstances: repository)
        await firstCore.restoreServicesOnStartup()
        let firstStatusResponse = await firstCore.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status = firstStatusResponse.response.result else { return XCTFail("expected first Core status") }
        let firstStatus = fixture.module.status()
        XCTAssertEqual(firstStatus.health, "healthy")
        let firstPID = try XCTUnwrap(firstStatus.pid)
        XCTAssertFalse(try intents.enabledServices().contains("mailpit"), "project ownership must restore independently from the global toggle")
        XCTAssertEqual(Set(try repository.projectClaims(for: project)), Set([primary, secondary]))
        XCTAssertEqual(try repository.instance(record.id), record)

        let firstShutdown = await firstCore.shutdownForParentExit()
        XCTAssertTrue(firstShutdown.completed, "\(firstShutdown.components)")
        XCTAssertEqual(fixture.module.status().state, .stopped)

        let restartedModule = MailpitModule(layout: layout, configuration: fixture.configuration)
        activeModule = restartedModule
        let restartedCore = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 2), registry: registry, mailpit: restartedModule, dns: isolatedDNS(), ports: isolatedPorts(), serviceIntents: intents, serviceInstances: repository)
        await restartedCore.restoreServicesOnStartup()
        let restartedStatusResponse = await restartedCore.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status = restartedStatusResponse.response.result else { return XCTFail("expected restarted Core status") }
        let restartedStatus = restartedModule.status()
        XCTAssertEqual(restartedStatus.health, "healthy")
        XCTAssertNotEqual(restartedStatus.pid, firstPID)
        XCTAssertEqual(Set(try repository.projectClaims(for: project)), Set([primary, secondary]))
        XCTAssertEqual(try repository.instance(record.id), record)

        let finalShutdown = await restartedCore.shutdownForParentExit()
        XCTAssertTrue(finalShutdown.completed, "\(finalShutdown.components)")
        XCTAssertEqual(restartedModule.status().state, .stopped)
    }

    func testSavedDNSAutostartAndConcurrentRetryAcquireOnceAndRecoverOnQuit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("saved-dns-startup-race-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = root.appendingPathComponent("resolver/test")
        try FileManager.default.createDirectory(at: resolver.deletingLastPathComponent(), withIntermediateDirectories: true)
        let preimage = Data("nameserver 192.0.2.53\nsearch local\n".utf8)
        try preimage.write(to: resolver)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("dns", enabled: true)
        let helper = StartupRaceDNSHelper(path: resolver.path)
        let ledger = SystemModificationLedger(store: store)
        let dns = DNSCapability(helper: helper, responder: ShutdownTestResponder(), port: 49173, ledger: ledger)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), dns: dns, serviceIntents: intents)

        await dispatcher.restoreServicesOnStartup()
        for _ in 0..<100 {
            if await helper.inspectCount() > 0 { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let retry = Task { await dispatcher.dispatch(IPCRequest(method: .dnsInstall), handshaken: true) }
        let response = await retry.value
        XCTAssertNil(response.response.error)
        guard case .dnsStatus(let result) = response.response.result else { return XCTFail("saved startup/retry did not return DNS state") }
        XCTAssertEqual(result.dns.health, "healthy")
        let acquisitionCount = await helper.acquisitionCount()
        XCTAssertEqual(acquisitionCount, 1)

        let quit = await dispatcher.shutdownForParentExit()
        XCTAssertTrue(quit.completed)
        XCTAssertEqual(try Data(contentsOf: resolver), preimage)
        XCTAssertEqual(try ledger.resolverOwnershipRecord()?.phase, .resolverRestored)
        XCTAssertEqual(try ledger.dnsRecord()?.active, false)
        XCTAssertEqual(try intents.enabledServices(), ["dns"])
    }

    func testExplicitRouterIntentPersistsAcrossQuitAndStopClearsIt() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("service-intent-dispatcher-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        let registry = ProjectRegistry(store: store)
        let firstRouter = ShutdownTestRouter()
        let first = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: firstRouter, dns: isolatedTestDNS(), serviceIntents: intents)

        _ = await first.dispatch(IPCRequest(method: .routingStart), handshaken: true)
        XCTAssertEqual(try intents.enabledServices(), ["caddy"])
        let quit = await first.shutdownForParentExit()
        XCTAssertTrue(quit.completed)

        let relaunchedRouter = ShutdownTestRouter()
        let relaunched = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 2), registry: registry, router: relaunchedRouter, dns: isolatedTestDNS(), serviceIntents: ServiceIntentStore(url: root.appendingPathComponent("service-intents.json")))
        await relaunched.restoreServicesOnStartup()
        for _ in 0..<100 {
            if await relaunchedRouter.startCount() > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let restoredStarts = await relaunchedRouter.startCount()
        XCTAssertEqual(restoredStarts, 1)

        _ = await relaunched.dispatch(IPCRequest(method: .routingStop), handshaken: true)
        XCTAssertTrue(try intents.enabledServices().isEmpty)
        let stoppedRouter = ShutdownTestRouter()
        let stoppedLaunch = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 3), registry: registry, router: stoppedRouter, dns: isolatedTestDNS(), serviceIntents: intents)
        await stoppedLaunch.restoreServicesOnStartup()
        try await Task.sleep(for: .milliseconds(50))
        let stoppedStarts = await stoppedRouter.startCount()
        XCTAssertEqual(stoppedStarts, 0)
    }

    func testBlockedRestoreKeepsEnabledChoiceAndAttemptsOnlyOnce() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("service-intent-blocked-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let intentStore = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intentStore.set("caddy", enabled: true)
        let router = BlockedRestoreRouter()
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), router: router, serviceIntents: intentStore)

        await dispatcher.restoreServicesOnStartup()
        let statusStartedAt = Date()
        let lightweightStatus = await dispatcher.dispatch(IPCRequest(method: .routingStatus), handshaken: true)
        XCTAssertLessThan(Date().timeIntervalSince(statusStartedAt), 0.2, "a blocked restore must not hold up status IPC")
        XCTAssertNil(lightweightStatus.response.error)
        for _ in 0..<100 {
            if await router.attemptCount() > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        for _ in 0..<100 {
            if !intentStore.failures().isEmpty { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let attempts = await router.attemptCount()
        XCTAssertEqual(attempts, 1)
        XCTAssertEqual(try intentStore.enabledServices(), ["caddy"])
        let observed = await router.status()
        XCTAssertEqual(observed.state, .stopped)
        let coreStatus = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let status) = coreStatus.response.result else { return XCTFail("missing Core status") }
        XCTAssertEqual(status.serviceIssues?["caddy"], "notRunning")

        let retry = await dispatcher.dispatch(IPCRequest(method: .routingStart), handshaken: true)
        XCTAssertNil(retry.response.error)
        let attemptsAfterRetry = await router.attemptCount()
        XCTAssertEqual(attemptsAfterRetry, 2)
    }

    func testPHPInstallProgressIsObservableAndShutdownWaitsForPackageCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("php-dispatch-progress-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support"), logsDirectoryURL: root.appendingPathComponent("logs"))
        let manifestURL = root.appendingPathComponent("manifest.json")

        let artifacts = ["cli": PHPArtifact(file: "cli.tar.gz", url: PHPPackageProvider.artifactURL(version: "8.4.23", kind: "cli"), sha256: String(repeating: "a", count: 64)), "fpm": PHPArtifact(file: "fpm.tar.gz", url: PHPPackageProvider.artifactURL(version: "8.4.23", kind: "fpm"), sha256: String(repeating: "b", count: 64))]
        let manifest = PHPManifest(schemaVersion: 1, module: "php", phpVersion: "8.4.23", platform: "macos", architecture: "arm64", artifacts: artifacts, verification: .init(algorithm: "sha256", authenticity: "trusted-vaelen-release-manifest"))
        try JSONEncoder().encode(manifest).write(to: manifestURL)
        let gate = PausedPHPDownloader()
        let module = PHPModule(layout: layout, location: FilePHPManifestLocation(manifestURL: manifestURL), artifactTransfer: { try gate.transfer($0, destination: $1, progress: $2) })
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), php: module)
        let installRequest = IPCRequest(method: .phpInstall, params: .phpVersion(PHPVersionRequest(version: "8.4.23")))
        let installTask = Task { await dispatcher.dispatch(installRequest, handshaken: true) }
        let downloaderPaused = await gate.waitUntilEntered()
        XCTAssertTrue(downloaderPaused, "injected downloader should pause within install")

        let progress = await dispatcher.dispatch(IPCRequest(method: .phpOperation), handshaken: true)
        XCTAssertNil(progress.response.error)
        guard case .phpOperation(let observed) = progress.response.result else { return XCTFail("missing operation state") }
        XCTAssertEqual(observed.operation?.phase, .downloading)

        let duplicate = await dispatcher.dispatch(IPCRequest(method: .phpUpdate, params: .phpVersion(PHPVersionRequest(version: "8.4.23"))), handshaken: true)
        XCTAssertNotNil(duplicate.response.error, "duplicate package operation must be rejected")

        let shutdownFinished = CompletionFlag()
        let shutdownTask = Task {
            let result = await dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
            shutdownFinished.markCompleted()
            return result
        }
        try await Task.sleep(for: .milliseconds(150))
        let duringShutdown = await dispatcher.dispatch(IPCRequest(method: .phpOperation), handshaken: true)
        guard case .phpOperation(let shutdownProgress) = duringShutdown.response.result else { return XCTFail("progress observation must remain available during shutdown") }
        XCTAssertEqual(shutdownProgress.operation?.phase, .downloading)
        XCTAssertFalse(shutdownFinished.isCompleted(), "shutdown must await the active package operation")
        gate.release()

        let finished = await installTask.value
        XCTAssertNotNil(finished.response.error, "controlled downloader failure should be reported")
        let finalState = await dispatcher.dispatch(IPCRequest(method: .phpOperation), handshaken: true)
        guard case .phpOperation(let failed) = finalState.response.result else { return XCTFail("missing completed operation state") }
        XCTAssertEqual(failed.operation?.phase, .failed)
        _ = await shutdownTask.value
        XCTAssertEqual(module.operationState()?.phase, .failed)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.stagingDirectoryURL.path) && ((try? FileManager.default.contentsOfDirectory(atPath: layout.stagingDirectoryURL.path).isEmpty) == false), "staging artifacts must be cleaned")
    }



    func testNodeInstallShutdownWaitsForStagingCleanup() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("node-dispatch-shutdown-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support"), logsDirectoryURL: root.appendingPathComponent("logs"))
        let release = NodeRelease(
            version: try NodeVersion("24.22.1"),
            architecture: NodePackageManager.hostArchitecture,
            sha256: String(repeating: "0", count: 64),
            npmVersion: "11.19.1",
            contentManifestSHA256: String(repeating: "0", count: 64)
        )
        let gate = PausedNodeAcquirer()
        defer { gate.release() }
        let manager = NodePackageManager(layout: layout, catalog: [release]) { _, _ in try gate.acquire() }
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let dispatcher = try CoreRequestDispatcher(runtime: .init(version: "test", pid: 1), registry: ProjectRegistry(store: store), node: manager)
        let installRequest = IPCRequest(method: .nodeCommand, params: .nodeCommand(.init(.init(action: .install, version: release.version, workingDirectory: root.path))))
        let installTask = Task { await dispatcher.dispatch(installRequest, handshaken: true) }
        guard await gate.waitUntilEntered() else {
            gate.release()
            _ = await installTask.value
            return XCTFail("injected Node acquisition should pause during installation")
        }
        let stagesWhilePaused = try FileManager.default.contentsOfDirectory(atPath: manager.packagesURL.path).filter { $0.hasPrefix(".stage-") }
        XCTAssertEqual(stagesWhilePaused.count, 1)

        let shutdownFinished = CompletionFlag()
        let shutdownTask = Task {
            let result = await dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
            shutdownFinished.markCompleted()
            return result
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(shutdownFinished.isCompleted(), "shutdown must wait for the Node package operation and its cleanup")
        gate.release()

        let install = await installTask.value
        XCTAssertNotNil(install.response.error, "controlled acquisition failure should be reported")
        _ = await shutdownTask.value
        XCTAssertTrue(shutdownFinished.isCompleted())
        let remainingStages = try FileManager.default.contentsOfDirectory(atPath: manager.packagesURL.path).filter { $0.hasPrefix(".stage-") }
        XCTAssertTrue(remainingStages.isEmpty, "shutdown must return only after temporary Node stages are removed")
    }

    func testPHPInstallProgressTravelsOverSeparateUnixIPCClient() async throws {
        let root = URL(fileURLWithPath: "/tmp/php-ipc-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support"), logsDirectoryURL: root.appendingPathComponent("logs"))
        let manifestURL = root.appendingPathComponent("manifest.json")

        let artifacts = ["cli": PHPArtifact(file: "cli.tar.gz", url: PHPPackageProvider.artifactURL(version: "8.4.23", kind: "cli"), sha256: String(repeating: "a", count: 64)), "fpm": PHPArtifact(file: "fpm.tar.gz", url: PHPPackageProvider.artifactURL(version: "8.4.23", kind: "fpm"), sha256: String(repeating: "b", count: 64))]
        let manifest = PHPManifest(schemaVersion: 1, module: "php", phpVersion: "8.4.23", platform: "macos", architecture: "arm64", artifacts: artifacts, verification: .init(algorithm: "sha256", authenticity: "trusted-vaelen-release-manifest"))
        try JSONEncoder().encode(manifest).write(to: manifestURL)
        let gate = PausedPHPDownloader()
        defer { gate.release() }
        let module = PHPModule(layout: layout, location: FilePHPManifestLocation(manifestURL: manifestURL), artifactTransfer: { try gate.transfer($0, destination: $1, progress: $2) })
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))), php: module)
        let paths = CoreEndpointPaths(layout: layout)
        let server = DaemonServer(paths: paths, dispatcher: dispatcher)
        let serverThread = Thread { _ = try? server.run() }
        serverThread.start()
        for _ in 0..<200 where !FileManager.default.fileExists(atPath: paths.socketPath) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.socketPath))

        func client(_ label: String) -> VaelenCoreClient {
            VaelenCoreClient(transport: UnixSocketTransport(path: paths.socketPath), identity: ClientIdentity(name: label, version: VaelenBuildInfo.version))
        }
        let installer = client("php-install-test")
        let observer = client("php-progress-observer")
        let duplicate = client("php-duplicate-test")
        let shutdown = client("php-shutdown-test")
        try await installer.connect(); try await observer.connect(); try await duplicate.connect(); try await shutdown.connect()
        let installTask = Task { try await installer.phpInstall("8.4.23") }
        let isPaused = await gate.waitUntilEntered()
        XCTAssertTrue(isPaused)
        let progress = try await observer.phpOperation()
        XCTAssertEqual(progress?.phase, .downloading)
        XCTAssertEqual(progress?.bytesTransferred, 0)
        XCTAssertEqual(progress?.totalBytes, nil, "CLI alone must not be exposed as the full two-artifact total")
        XCTAssertEqual(progress?.artifactIndex, 1)
        XCTAssertEqual(progress?.artifactCount, 2)

        do { _ = try await duplicate.phpUpdate("8.4.23"); XCTFail("duplicate package request should be rejected") }
        catch { }

        let shutdownFinished = CompletionFlag()
        let shutdownTask = Task {
            let result = try await shutdown.shutdown()
            shutdownFinished.markCompleted()
            return result
        }
        try await Task.sleep(for: .milliseconds(150))
        XCTAssertFalse(shutdownFinished.isCompleted())
        let duringShutdown = try await observer.phpOperation()
        XCTAssertEqual(duringShutdown?.phase, .downloading)
        gate.release()
        do { _ = try await installTask.value; XCTFail("controlled transfer failure should reach installer") } catch { }
        let failed = try await observer.phpOperation()
        XCTAssertEqual(failed?.phase, .failed)
        _ = try await shutdownTask.value
        try await installer.disconnect(); try await observer.disconnect(); try await duplicate.disconnect(); try await shutdown.disconnect()
        for _ in 0..<100 where !serverThread.isFinished { try await Task.sleep(for: .milliseconds(100)) }
        XCTAssertTrue(serverThread.isFinished, "daemon server should exit after shutdown")
    }

    func testInstalledPHPWithoutSavedStartChoiceStaysStoppedOnLaunch() async throws {
        let installedURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/Vaelen/packages/php/8.4.23/.vaelen-package.json")
        guard let data = try? Data(contentsOf: installedURL), let installed = try? JSONDecoder().decode(PHPPackage.self, from: data) else {
            throw XCTSkip("Installed managed PHP package prerequisite unavailable")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("service-intent-never-started-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support"), logsDirectoryURL: root.appendingPathComponent("logs"))
        let packageDirectory = layout.phpPackagesDirectoryURL.appendingPathComponent(installed.version)
        try FileManager.default.createDirectory(at: packageDirectory, withIntermediateDirectories: true)
        let isolatedPackage = PHPPackage(version: installed.version, architecture: installed.architecture, packagePath: packageDirectory.path, cliPath: installed.cliPath, fpmPath: installed.fpmPath, source: installed.source, cliSHA256: installed.cliSHA256, fpmSHA256: installed.fpmSHA256, installedAt: installed.installedAt)
        try JSONEncoder().encode(isolatedPackage).write(to: packageDirectory.appendingPathComponent(".vaelen-package.json"))
        let manifestURL = root.appendingPathComponent("manifest.json")
        let manifest = PHPManifest(schemaVersion: 1, module: "php", phpVersion: installed.version, platform: "macos", architecture: installed.architecture, artifacts: [:], verification: .init(algorithm: "sha256", authenticity: "isolated-installed-runtime"))
        try JSONEncoder().encode(manifest).write(to: manifestURL)
        let module = PHPModule(layout: layout, location: FilePHPManifestLocation(manifestURL: manifestURL))
        let intents = ServiceIntentStore(url: root.appendingPathComponent("state/service-intents.json"))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))), php: module, serviceIntents: intents)

        XCTAssertTrue(try intents.enabledServices().isEmpty)
        await dispatcher.restoreServicesOnStartup()
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(try module.status(requestedVersion: installed.version).state, .stopped)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.phpInstancesDirectoryURL.appendingPathComponent("\(installed.version)/process.json").path))
        XCTAssertTrue(try intents.enabledServices().isEmpty)
    }

    func testSavedDNSBlockedByExternalResolverKeepsFileChoiceAndExposesReason() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("service-intent-dns-conflict-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = root.appendingPathComponent("resolver/test")
        let herd = Data("# Herd resolver\nnameserver 127.0.0.1\nsearch test\n".utf8)
        try FileManager.default.createDirectory(at: resolver.deletingLastPathComponent(), withIntermediateDirectories: true)
        try herd.write(to: resolver)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("dns", enabled: true)
        let dns = DNSCapability(helper: ShutdownTestDNSHelper(path: resolver.path), responder: MissingShutdownTestResponder(), ledger: SystemModificationLedger(store: store))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), dns: dns, serviceIntents: intents)

        await dispatcher.restoreServicesOnStartup()
        try await Task.sleep(for: .milliseconds(100))
        let response = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let status) = response.response.result else { return XCTFail("missing Core status") }
        XCTAssertEqual(status.serviceIssues?["dns"], "DNS responder executable is unavailable")
        XCTAssertEqual(try Data(contentsOf: resolver), herd)
        XCTAssertEqual(try intents.enabledServices(), ["dns"])

        let quit = await dispatcher.shutdownForParentExit()
        XCTAssertTrue(quit.completed, "external resolver with no Vaelen ownership is a no-op: \(quit.components)")
        XCTAssertEqual(try Data(contentsOf: resolver), herd)
        XCTAssertEqual(try intents.enabledServices(), ["dns"])
    }

    func testSavedDNSBlockedByChangedOwnedPreimageReportsSpecificReason() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("service-intent-dns-preimage-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = root.appendingPathComponent("resolver/test")
        try FileManager.default.createDirectory(at: resolver.deletingLastPathComponent(), withIntermediateDirectories: true)
        let baselineBytes = Data("# prior resolver\nnameserver 192.0.2.1\n".utf8)
        try baselineBytes.write(to: resolver)
        let baseline = try ResolverFileSnapshot.read(resolver.path)
        let replacementBytes = Data("# changed externally\nnameserver 192.0.2.99\n".utf8)
        try replacementBytes.write(to: resolver)
        let changed = try ResolverFileSnapshot.read(resolver.path)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let ledger = SystemModificationLedger(store: store)
        try ledger.saveResolverOwnershipRecord(.init(phase: .resolverRestored, previous: baseline, intendedBytes: Data("nameserver 127.0.0.1\nport 53535\n".utf8), written: nil))
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("dns", enabled: true)
        let dns = DNSCapability(helper: ShutdownTestDNSHelper(path: resolver.path), responder: ShutdownTestResponder(), ledger: ledger)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), dns: dns, serviceIntents: intents)

        await dispatcher.restoreServicesOnStartup()
        try await Task.sleep(for: .milliseconds(100))
        let response = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let status) = response.response.result else { return XCTFail("missing Core status") }
        XCTAssertEqual(status.serviceIssues?["dns"], "The resolver no longer matches Vaelen's saved preimage; it was left unchanged.")
        XCTAssertEqual(try ResolverFileSnapshot.read(resolver.path), changed)
        XCTAssertEqual(try Data(contentsOf: resolver), replacementBytes)
        XCTAssertEqual(try intents.enabledServices(), ["dns"])

        let quit = await dispatcher.shutdownForParentExit()
        XCTAssertTrue(quit.completed)
        XCTAssertEqual(try ResolverFileSnapshot.read(resolver.path), changed)
        XCTAssertEqual(try intents.enabledServices(), ["dns"])
    }

    func testSavedStandardPortsAuthorizationBlockIsVisibleAndChoiceRemainsOn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("service-intent-ports-blocked-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = StandardPortsPaths(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try "# isolated PF fixture\n".write(toFile: paths.pfConfPath, atomically: true, encoding: .utf8)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("standard-ports", enabled: true)
        let ports = StandardPortsCapability(privileged: BlockedShutdownPortsFake(), paths: paths, ledger: SystemModificationLedger(store: store), portOccupied: { _ in false }, backendHealthy: { true })
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), dns: isolatedTestDNS(), ports: ports, serviceIntents: intents)

        await dispatcher.restoreServicesOnStartup()
        try await Task.sleep(for: .milliseconds(100))
        let response = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status(let status) = response.response.result else { return XCTFail("missing Core status") }
        XCTAssertEqual(status.serviceIssues?["standard-ports"], "Standard Ports require approval in Vaelen.app.")
        XCTAssertEqual(try intents.enabledServices(), ["standard-ports"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.anchorPath))
    }

    func testPortsInstallHelperFailureReturnsIPCErrorPayloadAndPreservesDesiredOn() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("ports-install-ipc-error-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        let paths = StandardPortsPaths(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path)
        try "# isolated PF fixture\n".write(toFile: paths.pfConfPath, atomically: true, encoding: .utf8)
        let capability = StandardPortsCapability(
            privileged: BlockedShutdownPortsFake(),
            paths: paths,
            ledger: SystemModificationLedger(store: store),
            portOccupied: { _ in false },
            backendHealthy: { true }
        )
        let dispatcher = try CoreRequestDispatcher(
            runtime: CoreRuntime(version: "test", pid: getpid()),
            registry: ProjectRegistry(store: store),
            dns: isolatedTestDNS(),
            ports: capability,
            serviceIntents: intents
        )

        let result = await dispatcher.dispatch(IPCRequest(method: .portsInstall), handshaken: true)

        XCTAssertEqual(result.response.error?.code, .invalidRequest)
        XCTAssertNotNil(result.response.error?.message)
        XCTAssertEqual(try intents.enabledServices(), ["standard-ports"])
    }

    func testQuitReleasesProvenPFForwardingWithoutChangingSavedOnIntent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("service-intent-pf-quit-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let paths = StandardPortsPaths(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path)
        let anchor = StandardPortsForwardingPolicy.anchorRules()
        let references = StandardPortsForwardingPolicy.pfConfReferenceLines(anchorPath: paths.anchorPath).joined(separator: "\n") + "\n"
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let ledger = SystemModificationLedger(store: store)
        let preConf = StandardPortsFileSnapshot(exists: true, bytes: Data("# original PF fixture\n".utf8), owner: 501, group: 20, mode: 0o644)
        let preAnchor = StandardPortsFileSnapshot(exists: false, bytes: nil, owner: nil, group: nil, mode: nil)
        let writtenConf = StandardPortsFileSnapshot(exists: true, bytes: Data(references.utf8), owner: 501, group: 20, mode: 0o644)
        let writtenAnchor = StandardPortsFileSnapshot(exists: true, bytes: Data(anchor.utf8), owner: 501, group: 20, mode: 0o644)
        let acquisition = StandardPortsAcquisition(preimagePFConf: preConf, preimageAnchor: preAnchor, writtenPFConf: writtenConf, writtenAnchor: writtenAnchor, changedPFConf: true, changedAnchor: true, forwardingWasActive: false, pfToken: "fixture-authorization")
        try ledger.recordStandardPorts(anchorRules: anchor, acquisition: acquisition)
        let intents = ServiceIntentStore(url: root.appendingPathComponent("service-intents.json"))
        try intents.set("standard-ports", enabled: true)
        let removals = ShutdownRemovalCounter()
        let privileged = ShutdownPortsFake(inspection: .init(anchorContent: anchor, pfConfContent: references), removals: removals)
        let ports = StandardPortsCapability(privileged: privileged, paths: paths, ledger: ledger, portOccupied: { _ in false }, backendHealthy: { false })
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: ProjectRegistry(store: store), dns: isolatedTestDNS(), ports: ports, serviceIntents: intents)

        let shutdown = await dispatcher.shutdownForParentExit()
        XCTAssertTrue(shutdown.completed, "Quit must release recorded PF state: \(shutdown.components)")
        let removalCount = await removals.count()
        XCTAssertEqual(removalCount, 1)
        XCTAssertEqual(try ledger.standardPortsRecord()?.active, false)
        XCTAssertEqual(try intents.enabledServices(), ["standard-ports"])
        let externalAfter = try await privileged.inspectForwarding()
        XCTAssertNil(externalAfter.anchorContent)
        XCTAssertEqual(externalAfter.pfConfContent, "# original PF fixture\n")
    }

    func testCoreShutdownAllStoppedIsTypedIdempotentAndStopsCoreOnlyOnSuccess() async throws {
        let fixture = try makeShutdownDispatcher()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = await fixture.dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let result) = first.response.result else { return XCTFail("Core shutdown did not return typed outcome") }
        XCTAssertTrue(result.completed, "\(result.components)")
        XCTAssertTrue(result.components.contains { $0.component == "caddy" && $0.succeeded })
        XCTAssertTrue(result.components.contains { $0.component == "dns" && $0.succeeded })
        XCTAssertTrue(result.components.contains { $0.component == "standard-ports-pf" && $0.succeeded })
        let mayExit = await fixture.dispatcher.shouldExitAfterShutdownResponse()
        XCTAssertTrue(mayExit)

        let repeated = await fixture.dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let repeatedResult) = repeated.response.result else { return XCTFail("repeated shutdown missing typed response") }
        XCTAssertEqual(repeatedResult, result)
    }

    func testSuccessfulShutdownResponsePrecedesCoreSocketRemoval() async throws {
        let root = URL(fileURLWithPath: "/private/var/tmp/vq-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let ports = StandardPortsCapability(privileged: ShutdownPortsFake(inspection: .init(anchorContent: nil, pfConfContent: nil), removals: ShutdownRemovalCounter()), paths: .init(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path), ledger: SystemModificationLedger(store: store), portOccupied: { _ in false }, backendHealthy: { false })
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: getpid()), registry: ProjectRegistry(store: store), dns: DNSCapability(helper: ShutdownTestDNSHelper(path: root.appendingPathComponent("resolver/test").path), responder: ShutdownTestResponder(), ledger: SystemModificationLedger(store: store)), ports: ports)
        let paths = CoreEndpointPaths(root: root.appendingPathComponent("core-runtime", isDirectory: true))
        let server = DaemonServer(paths: paths, dispatcher: dispatcher)
        let serverTask = Task.detached { try server.run() }
        for _ in 0..<100 {
            if FileManager.default.fileExists(atPath: paths.socketPath) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.socketPath))
        let client = VaelenCoreClient(transport: UnixSocketTransport(path: paths.socketPath), identity: ClientIdentity(name: "quit-acceptance", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity))
        try await client.connect()
        let result = try await client.shutdown()
        XCTAssertTrue(result.completed, "\(result.components)")
        await client.disconnect()
        try await serverTask.value
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.socketPath), "Core socket must disappear after the successful response")
    }

    func testShutdownFailureIsReportedButDoesNotHoldCoreOpen() async throws {
        let router = ShutdownTestRouter(stopFailures: 1)
        let fixture = try makeShutdownDispatcher(router: router)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let first = await fixture.dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let firstResult) = first.response.result else { return XCTFail("missing shutdown outcome") }
        XCTAssertFalse(firstResult.completed)
        XCTAssertFalse(firstResult.components.first { $0.component == "caddy" }?.succeeded ?? true)
        XCTAssertTrue(firstResult.components.first { $0.component == "dns" }?.succeeded ?? false, "DNS cleanup still runs after Caddy cleanup fails")
        let mayExitAfterFailure = await fixture.dispatcher.shouldExitAfterShutdownResponse()
        XCTAssertTrue(mayExitAfterFailure)
        let blockedStart = await fixture.dispatcher.dispatch(IPCRequest(method: .routingStart), handshaken: true)
        XCTAssertNotNil(blockedStart.response.error, "new service starts must be rejected once shutdown begins")
    }

    func testCoreShutdownStopsOwnedMailpitAndLeavesUnrelatedSameExecutableAlive() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quit-mailpit-\(UUID().uuidString)")
        defer { removeShutdownRoot(root) }
        let fixture = try makeMailpitFixture(root: root, resistant: false)
        let started = try fixture.module.start()
        let pid = try XCTUnwrap(started.pid)
        let unrelatedPorts = try (ephemeralTCPPort(), ephemeralTCPPort())
        let unrelatedDatabase = root.appendingPathComponent("unrelated/messages.db")
        try FileManager.default.createDirectory(at: unrelatedDatabase.deletingLastPathComponent(), withIntermediateDirectories: true)
        let unrelated = Process(); unrelated.executableURL = URL(fileURLWithPath: fixture.executable.path)
        unrelated.arguments = ["--smtp", "127.0.0.1:\(unrelatedPorts.0)", "--listen", "127.0.0.1:\(unrelatedPorts.1)", "--database", unrelatedDatabase.path, "--log-file", root.appendingPathComponent("unrelated/log").path, "--allowed-hosts", "127.0.0.1,localhost"]
        unrelated.standardOutput = FileHandle.nullDevice; unrelated.standardError = FileHandle.nullDevice; try unrelated.run()
        defer { if unrelated.isRunning { unrelated.terminate(); unrelated.waitUntilExit() } }
        XCTAssertTrue(waitForTCP(unrelatedPorts.0)); XCTAssertTrue(waitForTCP(unrelatedPorts.1))

        let core = try makeShutdownDispatcher(root: root, mailpit: fixture.module)
        let reply = await core.dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let result) = reply.response.result else { return XCTFail("missing typed shutdown result") }
        XCTAssertTrue(result.completed, "\(result.components)")
        XCTAssertFalse(processIsLive(pid))
        XCTAssertFalse(waitForTCP(started.smtpPort)); XCTAssertFalse(waitForTCP(started.httpPort))
        XCTAssertTrue(unrelated.isRunning)
        XCTAssertTrue(waitForTCP(unrelatedPorts.0)); XCTAssertTrue(waitForTCP(unrelatedPorts.1))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.module.instanceDatabasePath()))
    }

    func testParentExitCleanupUsesTheSameOwnedMailpitStopRoutine() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("parent-exit-mailpit-\(UUID().uuidString)")
        defer { removeShutdownRoot(root) }
        let fixture = try makeMailpitFixture(root: root, resistant: false)
        let started = try fixture.module.start()
        let pid = try XCTUnwrap(started.pid)
        let core = try makeShutdownDispatcher(root: root, mailpit: fixture.module)

        let result = await core.dispatcher.shutdownForParentExit()

        XCTAssertTrue(result.completed, "\(result.components)")
        XCTAssertFalse(processIsLive(pid))
        XCTAssertFalse(waitForTCP(started.smtpPort)); XCTAssertFalse(waitForTCP(started.httpPort))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.module.instanceDatabasePath()))
        let mayExit = await core.dispatcher.shouldExitAfterShutdownResponse()
        XCTAssertTrue(mayExit)
    }

    func testResistantMailpitDoesNotKeepCoreAliveAfterBestEffortQuit() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quit-mailpit-retry-\(UUID().uuidString)")
        defer { removeShutdownRoot(root) }
        let fixture = try makeMailpitFixture(root: root, resistant: true)
        let started = try fixture.module.start()
        let pid = try XCTUnwrap(started.pid)
        let core = try makeShutdownDispatcher(root: root, mailpit: fixture.module)
        let first = await core.dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let partial) = first.response.result else { return XCTFail("missing partial shutdown result") }
        XCTAssertFalse(partial.completed)
        XCTAssertFalse(partial.components.first { $0.component == "mailpit" }?.succeeded ?? true)
        XCTAssertTrue(processIsLive(pid))
        XCTAssertTrue(waitForTCP(started.smtpPort)); XCTAssertTrue(waitForTCP(started.httpPort))
        XCTAssertTrue(FileManager.default.fileExists(atPath: fixture.processFile.path))
        let mayExit = await core.dispatcher.shouldExitAfterShutdownResponse()
        XCTAssertTrue(mayExit)
        XCTAssertTrue(processIsLive(pid), "a resistant process is not signaled beyond its provider's best effort")
        try FileManager.default.removeItem(at: fixture.resistFile)
        _ = try fixture.module.stop()
        XCTAssertFalse(processIsLive(pid))
        XCTAssertFalse(waitForTCP(started.smtpPort)); XCTAssertFalse(waitForTCP(started.httpPort))
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.processFile.path))
    }

    func testShutdownFencesNewStartsAndStopsAlreadyAdmittedProviderStart() async throws {
        let router = ShutdownTestRouter()
        let fixture = try makeShutdownDispatcher(router: router)
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let startTask = Task { await fixture.dispatcher.dispatch(IPCRequest(method: .routingStart), handshaken: true) }
        for _ in 0..<100 {
            if await router.startCount() > 0 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let starts = await router.startCount()
        let admittedStart = await startTask.value
        XCTAssertEqual(starts, 1, "start response: \(String(describing: admittedStart.response.error))")
        let shutdownTask = Task { await fixture.dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true) }
        for _ in 0..<100 {
            if await fixture.dispatcher.isShutdownInProgress() { break }
            try await Task.sleep(for: .milliseconds(5))
        }
        let lateStart = await fixture.dispatcher.dispatch(IPCRequest(method: .routingStart), handshaken: true)
        XCTAssertNotNil(lateStart.response.error)
        _ = await startTask.value
        let shutdown = await shutdownTask.value
        guard case .shutdown(let result) = shutdown.response.result else { return XCTFail("missing shutdown response") }
        XCTAssertTrue(result.completed, "\(result.components)")
        let routerStatus = await router.status()
        XCTAssertEqual(routerStatus.state, .stopped)
    }

    func testQuitLeavesHistoricalPFFilesAloneWithoutProvenanceAndCompletes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quit-pf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let removals = ShutdownRemovalCounter()
        let observed = StandardPortsInspection(anchorContent: StandardPortsForwardingPolicy.anchorRules(), pfConfContent: StandardPortsForwardingPolicy.pfConfReferenceLines().joined(separator: "\n"))
        let ports = StandardPortsCapability(privileged: ShutdownPortsFake(inspection: observed, removals: removals), paths: .init(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path), ledger: SystemModificationLedger(store: store), portOccupied: { _ in false }, backendHealthy: { false })
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: ProjectRegistry(store: store), dns: isolatedTestDNS(), ports: ports)
        let resultResponse = await dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let result) = resultResponse.response.result else { return XCTFail("missing shutdown response") }
        XCTAssertTrue(result.completed, "unowned historical PF files are not a cleanup obligation: \(result.components)")
        XCTAssertTrue(result.components.first { $0.component == "standard-ports-pf" }?.succeeded ?? false)
        XCTAssertTrue(result.components.first { $0.component == "standard-ports-pf" }?.detail.contains("left unchanged") ?? false)
        let removeCount = await removals.count()
        XCTAssertEqual(removeCount, 0)
        let mayExit = await dispatcher.shouldExitAfterShutdownResponse()
        XCTAssertTrue(mayExit)
    }

    func testResolverEditPreservesExternalResolverAndQuitStopsVaelenResponder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quit-dns-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let resolver = root.appendingPathComponent("resolver/test")
        let responder = ShutdownTestResponder()
        let dns = DNSCapability(helper: MutableShutdownDNSHelper(path: resolver.path), responder: responder, port: 49173, ledger: SystemModificationLedger(store: store))
        _ = try await dns.install()
        let independent = Data("nameserver 192.0.2.99\n# independent\n".utf8)
        try independent.write(to: resolver, options: .atomic)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: ProjectRegistry(store: store), dns: dns)
        let reply = await dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let result) = reply.response.result else { return XCTFail("missing shutdown result") }
        XCTAssertTrue(result.completed, "external resolver drift is preserved while Vaelen releases its resources")
        let dnsResult = try XCTUnwrap(result.components.first { $0.component == "dns" })
        XCTAssertTrue(dnsResult.succeeded)
        XCTAssertEqual(try Data(contentsOf: resolver), independent)
        XCTAssertNil(try SystemModificationLedger(store: store).resolverOwnershipRecord())
        let stops = await responder.stopCount()
        XCTAssertEqual(stops, 1, "independent resolver edit must not prevent responder shutdown")
        let status = await dns.status()
        XCTAssertEqual(status.health, "stopped")
    }

    func testShutdownTreatsUnownedExternalResolverAsHarmlessAndLeavesItByteForByteAlone() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("quit-dns-external-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolver = root.appendingPathComponent("resolver/test")
        try FileManager.default.createDirectory(at: resolver.deletingLastPathComponent(), withIntermediateDirectories: true)
        let herdCompatibleContents = Data("nameserver 127.0.0.1\n".utf8)
        try herdCompatibleContents.write(to: resolver)
        let before = try ResolverFileSnapshot.read(resolver.path)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let responder = ShutdownTestResponder()
        let dns = DNSCapability(layout: VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support")), helper: ShutdownTestDNSHelper(path: resolver.path), responder: responder, port: 49174, ledger: SystemModificationLedger(store: store))
        let ports = StandardPortsCapability(privileged: ShutdownPortsFake(inspection: .init(anchorContent: nil, pfConfContent: nil), removals: ShutdownRemovalCounter()), paths: .init(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path), ledger: SystemModificationLedger(store: store), portOccupied: { _ in false }, backendHealthy: { false })
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: ProjectRegistry(store: store), dns: dns, ports: ports)

        let reply = await dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let result) = reply.response.result else { return XCTFail("missing typed shutdown result") }
        XCTAssertTrue(result.completed, "an unowned external resolver is not a Vaelen cleanup obligation: \(result.components)")
        let dnsOutcome = try XCTUnwrap(result.components.first { $0.component == "dns" })
        XCTAssertTrue(dnsOutcome.succeeded)
        XCTAssertEqual(try ResolverFileSnapshot.read(resolver.path), before)
        XCTAssertEqual(try Data(contentsOf: resolver), herdCompatibleContents)
        XCTAssertNil(try SystemModificationLedger(store: store).resolverOwnershipRecord())
        XCTAssertNil(try SystemModificationLedger(store: store).dnsRecord())
        let responderStops = await responder.stopCount()
        XCTAssertEqual(responderStops, 0)
    }

    func testCoreShutdownStopsCaddyThenContinuesThroughDNSRestore() async throws {
        let root = URL(fileURLWithPath: "/tmp/vln-qcd-\(UUID().uuidString.prefix(8))", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let support = root.appendingPathComponent("support", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: support)
        guard let caddyRootPath = ProcessInfo.processInfo.environment["VAELEN_TEST_CADDY_PACKAGE_ROOT"], !caddyRootPath.isEmpty else {
            throw XCTSkip("Caddy package prerequisite unavailable; set VAELEN_TEST_CADDY_PACKAGE_ROOT to a disposable support root under /private/tmp containing packages/caddy/2.11.4")
        }
        let package: CaddyPackage
        do {
            package = try CaddyModule(layout: VaelenFilesystemLayout(rootURL: URL(fileURLWithPath: caddyRootPath, isDirectory: true))).resolveInstalled(requestedVersion: "2.11.4")
        } catch {
            throw XCTSkip("Caddy package unavailable at VAELEN_TEST_CADDY_PACKAGE_ROOT=\(caddyRootPath); expected a disposable layout with packages/caddy/2.11.4: \(error)")
        }
        let httpPort = try ephemeralTCPPort()
        var httpsPort = try ephemeralTCPPort()
        while httpsPort == httpPort { httpsPort = try ephemeralTCPPort() }
        let supervisor = CaddyProcessSupervisor(layout: layout, configuration: CaddyRuntimeConfiguration(httpPort: httpPort, httpsPort: httpsPort))
        await supervisor.installPackage(package)
        let router = CaddyRouter(layout: layout, supervisor: supervisor)
        try await router.start()

        let resolver = root.appendingPathComponent("resolver/test")
        try FileManager.default.createDirectory(at: resolver.deletingLastPathComponent(), withIntermediateDirectories: true)
        let preimage = Data("nameserver 192.0.2.53\n".utf8)
        try preimage.write(to: resolver)
        let responder = ShutdownTestResponder()
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let dns = DNSCapability(
            layout: layout,
            helper: MutableShutdownDNSHelper(path: resolver.path),
            responder: responder,
            port: 49174,
            ledger: SystemModificationLedger(store: store)
        )
        _ = try await dns.install()
        let ports = StandardPortsCapability(
            privileged: ShutdownPortsFake(inspection: .init(anchorContent: nil, pfConfContent: nil), removals: ShutdownRemovalCounter()),
            paths: .init(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path),
            ledger: SystemModificationLedger(store: store),
            portOccupied: { _ in false },
            backendHealthy: { false }
        )
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: getpid()), registry: ProjectRegistry(store: store), router: router, dns: dns, ports: ports)

        let reply = await dispatcher.dispatch(IPCRequest(method: .shutdown), handshaken: true)
        guard case .shutdown(let result) = reply.response.result else { return XCTFail("missing typed shutdown result") }
        XCTAssertTrue(result.completed, "all shutdown work, including DNS, must complete: \(result.components)")
        let caddyIndex = try XCTUnwrap(result.components.firstIndex { $0.component == "caddy" })
        let dnsIndex = try XCTUnwrap(result.components.firstIndex { $0.component == "dns" })
        XCTAssertLessThan(caddyIndex, dnsIndex)
        let caddyStatus = await supervisor.status()
        let dnsStatus = await dns.status()
        let responderStops = await responder.stopCount()
        XCTAssertEqual(caddyStatus.state, .stopped)
        XCTAssertEqual(dnsStatus.state, .notInstalled)
        XCTAssertEqual(try Data(contentsOf: resolver), preimage)
        XCTAssertEqual(responderStops, 1)
    }

    private struct ShutdownFixture {
        let dispatcher: CoreRequestDispatcher
        let root: URL
    }

    private func isolatedTestDNS() -> DNSCapability {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("dispatcher-dns-\(UUID().uuidString)/resolver/test").path
        return DNSCapability(helper: ShutdownTestDNSHelper(path: path), responder: ShutdownTestResponder(), port: 49173)
    }

    private func makeShutdownDispatcher(root: URL? = nil, router: any Router = InMemoryRouter(), mailpit: MailpitModule? = nil) throws -> ShutdownFixture {
        let root = root ?? FileManager.default.temporaryDirectory.appendingPathComponent("quit-core-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let counter = ShutdownRemovalCounter()
        let ports = StandardPortsCapability(privileged: ShutdownPortsFake(inspection: .init(anchorContent: nil, pfConfContent: nil), removals: counter), paths: .init(anchorPath: root.appendingPathComponent("anchor").path, pfConfPath: root.appendingPathComponent("pf.conf").path), ledger: SystemModificationLedger(store: store), portOccupied: { _ in false }, backendHealthy: { false })
        let dnsPath = root.appendingPathComponent("resolver/test").path
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: ProjectRegistry(store: store), mailpit: mailpit, router: router, dns: DNSCapability(helper: ShutdownTestDNSHelper(path: dnsPath), responder: ShutdownTestResponder(), ledger: SystemModificationLedger(store: store)), ports: ports)
        return ShutdownFixture(dispatcher: dispatcher, root: root)
    }

    private struct ShutdownMailpitFixture {
        let module: MailpitModule
        let executable: URL
        let configuration: MailpitRuntimeConfiguration
        let resistFile: URL
        let processFile: URL
    }

    private func makeMailpitFixture(root: URL, resistant: Bool) throws -> ShutdownMailpitFixture {
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("mailpit-core", isDirectory: true))
        let packageDirectory = layout.mailpitPackagesDirectoryURL.appendingPathComponent(MailpitModule.defaultVersion, isDirectory: true)
        try FileManager.default.createDirectory(at: packageDirectory, withIntermediateDirectories: true)
        let executable = packageDirectory.appendingPathComponent("mailpit")
        let python = #"""
#!/usr/bin/python3
import os,signal,socket,sys,select
a=sys.argv[1:]
smtp=a[a.index('--smtp')+1]; http=a[a.index('--listen')+1]
def ep(v):
 h,p=v.rsplit(':',1); return h,int(p)
listeners=[]
for v in (smtp,http):
 s=socket.socket(); s.setsockopt(socket.SOL_SOCKET,socket.SO_REUSEADDR,1); s.bind(ep(v)); s.listen(8); s.setblocking(False); listeners.append(s)
db=a[a.index('--database')+1]; open(db,'a').close(); resist=os.path.join(os.path.dirname(db),'resist-term')
def term(sig,frame):
 if not os.path.exists(resist): raise SystemExit(0)
signal.signal(signal.SIGTERM,term)
while True:
 ready,_,_=select.select(listeners,[],[],.1)
 for listener in ready:
  client,_=listener.accept()
  try:
   if listener is listeners[0]: client.sendall(b'220 harmless fixture\\r\\n')
   else: client.recv(4096); client.sendall(b'HTTP/1.1 200 OK\\r\\nContent-Length: 2\\r\\nConnection: close\\r\\n\\r\\nok')
  except Exception: pass
  client.close()
"""#
        try Data(python.utf8).write(to: executable)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let package = MailpitPackage(version: MailpitModule.defaultVersion, architecture: "arm64", packagePath: packageDirectory.path, executablePath: executable.path, source: "fixture", artifactSHA256: MailpitManifest.official1_31_1.artifactSHA256, license: "MIT", installedAt: Date())
        try JSONEncoder().encode(package).write(to: packageDirectory.appendingPathComponent(".vaelen-package.json"))
        let configuration = MailpitRuntimeConfiguration(smtpPort: try ephemeralTCPPort(), httpPort: try ephemeralTCPPort())
        let module = MailpitModule(layout: layout, configuration: configuration)
        let resistFile = layout.mailpitInstancesDirectoryURL.appendingPathComponent("default/resist-term")
        try FileManager.default.createDirectory(at: resistFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        if resistant { try Data("resist".utf8).write(to: resistFile) }
        return ShutdownMailpitFixture(module: module, executable: executable, configuration: configuration, resistFile: resistFile, processFile: layout.mailpitInstancesDirectoryURL.appendingPathComponent("default/process.json"))
    }

    private func ephemeralTCPPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { throw NSError(domain: "QuitTest", code: 1) }; defer { close(fd) }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_port = 0; address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw NSError(domain: "QuitTest", code: 2) }
        var result = sockaddr_in(); var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let queried = withUnsafeMutablePointer(to: &result) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard queried == 0 else { throw NSError(domain: "QuitTest", code: 3) }
        return Int(UInt16(bigEndian: result.sin_port))
    }

    private func waitForTCP(_ port: Int) -> Bool {
        let deadline = Date().addingTimeInterval(1)
        repeat {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            if fd >= 0 {
                var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_port = in_port_t(UInt16(port).bigEndian); address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
                let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 } }
                close(fd)
                if connected { return true }
            }
            usleep(10_000)
        } while Date() < deadline
        return false
    }

    private func processIsLive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
    private func removeShutdownRoot(_ root: URL) { guard FileManager.default.fileExists(atPath: root.path) else { return }; let chmod = Process(); chmod.executableURL = URL(fileURLWithPath: "/bin/chmod"); chmod.arguments = ["-R", "u+w", root.path]; try? chmod.run(); chmod.waitUntilExit(); try? FileManager.default.removeItem(at: root) }
    func testProjectRelationshipsTraverseCoreAndRemainIndependentlyDurable() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let project = workspace.appendingPathComponent("project", isDirectory: true)
        for path in ["bootstrap", "config", "public"] {
            try FileManager.default.createDirectory(at: project.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data("marker".utf8).write(to: project.appendingPathComponent("artisan"))
        try Data("<?php".utf8).write(to: project.appendingPathComponent("public/index.php"))
        defer { try? FileManager.default.removeItem(at: root) }
        let database = root.appendingPathComponent("state/state.sqlite")
        let dispatcher = try CoreRequestDispatcher(
            runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1),
            registry: ProjectRegistry(store: try SQLiteStateStore(databaseURL: database))
        )

        let emptyParks = await dispatcher.dispatch(IPCRequest(method: .pathList, params: .listProjects(.init())), handshaken: true)
        guard case .parkedPathList(let emptyParkList) = emptyParks.response.result else { return XCTFail("missing parked-root list") }
        XCTAssertTrue(emptyParkList.paths.isEmpty)
        let emptyLinks = await dispatcher.dispatch(IPCRequest(method: .projectLinks, params: .listProjects(.init())), handshaken: true)
        guard case .projectList(let emptyLinkList) = emptyLinks.response.result else { return XCTFail("missing explicit-link list") }
        XCTAssertTrue(emptyLinkList.projects.isEmpty)

        let parked = await dispatcher.dispatch(IPCRequest(method: .pathPark, params: .park(.init(path: workspace.path, workingDirectory: root.path))), handshaken: true)
        guard case .parkedPathMutation(let parkedResult) = parked.response.result else { return XCTFail("park did not return a typed result") }
        XCTAssertTrue(parkedResult.created)
        let repeatedPark = await dispatcher.dispatch(IPCRequest(method: .pathPark, params: .park(.init(path: workspace.appendingPathComponent(".").path, workingDirectory: root.path))), handshaken: true)
        guard case .parkedPathMutation(let repeatedParkResult) = repeatedPark.response.result else { return XCTFail("repeated park did not return a typed result") }
        XCTAssertFalse(repeatedParkResult.created)
        XCTAssertEqual(repeatedParkResult.path?.id, parkedResult.path?.id)

        let linked = await dispatcher.dispatch(IPCRequest(method: .projectLink, params: .link(.init(path: project.path, workingDirectory: root.path))), handshaken: true)
        guard case .projectMutation(let linkedResult) = linked.response.result else { return XCTFail("link did not return a typed result") }
        XCTAssertTrue(linkedResult.created)
        let repeatedLink = await dispatcher.dispatch(IPCRequest(method: .projectLink, params: .link(.init(path: project.appendingPathComponent(".").path, workingDirectory: root.path))), handshaken: true)
        guard case .projectMutation(let repeatedLinkResult) = repeatedLink.response.result else { return XCTFail("repeated link did not return a typed result") }
        XCTAssertFalse(repeatedLinkResult.created)
        XCTAssertEqual(repeatedLinkResult.project?.id, linkedResult.project?.id)

        let recreated = try CoreRequestDispatcher(
            runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 2),
            registry: ProjectRegistry(store: try SQLiteStateStore(databaseURL: database))
        )
        let persistedParks = await recreated.dispatch(IPCRequest(method: .pathList, params: .listProjects(.init())), handshaken: true)
        guard case .parkedPathList(let persistedParkList) = persistedParks.response.result else { return XCTFail("recreated Core lost parked roots") }
        XCTAssertEqual(persistedParkList.paths.map(\.path), [workspace.standardizedFileURL.path])
        let persistedLinks = await recreated.dispatch(IPCRequest(method: .projectLinks, params: .listProjects(.init())), handshaken: true)
        guard case .projectList(let persistedLinkList) = persistedLinks.response.result else { return XCTFail("recreated Core lost explicit links") }
        XCTAssertEqual(persistedLinkList.projects.map(\.path), [project.standardizedFileURL.path])
        let presented = await recreated.dispatch(IPCRequest(method: .projectList, params: .listProjects(.init())), handshaken: true)
        guard case .projectList(let presentedList) = presented.response.result else { return XCTFail("combined project list unavailable") }
        XCTAssertEqual(presentedList.projects.count, 1)
        XCTAssertEqual(presentedList.projects.first?.detectedFramework, "Laravel")
        XCTAssertEqual(presentedList.projects.first?.sources, ["explicitLink", "parkedFolder"])

        _ = await recreated.dispatch(IPCRequest(method: .pathUnpark, params: .unpark(.init(path: workspace.path, workingDirectory: root.path))), handshaken: true)
        let linksAfterUnpark = await recreated.dispatch(IPCRequest(method: .projectLinks, params: .listProjects(.init())), handshaken: true)
        guard case .projectList(let linksAfterUnparkResult) = linksAfterUnpark.response.result else { return XCTFail("explicit links unavailable after unpark") }
        XCTAssertEqual(linksAfterUnparkResult.projects.map(\.path), [project.standardizedFileURL.path])

        _ = await recreated.dispatch(IPCRequest(method: .pathPark, params: .park(.init(path: workspace.path, workingDirectory: root.path))), handshaken: true)
        _ = await recreated.dispatch(IPCRequest(method: .projectUnlink, params: .unlink(.init(path: project.path, workingDirectory: root.path))), handshaken: true)
        let parksAfterUnlink = await recreated.dispatch(IPCRequest(method: .pathList, params: .listProjects(.init())), handshaken: true)
        guard case .parkedPathList(let parksAfterUnlinkResult) = parksAfterUnlink.response.result else { return XCTFail("parked roots unavailable after unlink") }
        XCTAssertEqual(parksAfterUnlinkResult.paths.map(\.path), [workspace.standardizedFileURL.path])
        XCTAssertTrue(FileManager.default.fileExists(atPath: project.path))
    }

    func testParkedProjectRouteOwnershipSurvivesLinkUnlinkRelinkAndUnparkLifecycle() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let workspace = root.appendingPathComponent("workspace", isDirectory: true)
        let project = workspace.appendingPathComponent("child", isDirectory: true)
        try FileManager.default.createDirectory(at: project.appendingPathComponent("public"), withIntermediateDirectories: true)
        try Data("artisan".utf8).write(to: project.appendingPathComponent("artisan"))
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let repository = RouteIntentRepository(store: store)
        let parentPath = workspace.standardizedFileURL.path
        let childPath = project.standardizedFileURL.path
        _ = try await registry.park(path: workspace)
        let initialRoute = Route(hostname: "child.test", target: .staticFiles(documentRoot: project.appendingPathComponent("public").path), tls: .disabled)
        try repository.insertParkOwnedRoute(.init(route: initialRoute, projectPath: childPath), parentPath: parentPath, childPath: childPath)
        let router = ParkReconciliationTestRouter(routes: [initialRoute])
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, router: router, routeRepository: repository)

        let initialOwner = try XCTUnwrap(repository.parkRouteOwnerships().first)
        XCTAssertEqual(initialOwner.childPath, childPath)
        XCTAssertEqual(initialOwner.routeID, initialRoute.id)

        let linked = await dispatcher.dispatch(.init(method: .projectLink, params: .link(.init(path: project.path, workingDirectory: root.path))), handshaken: true)
        guard case .projectMutation(let linkedResult) = linked.response.result, let firstID = linkedResult.project?.id else { return XCTFail("project link failed") }
        XCTAssertEqual(try repository.parkRouteOwnerships(), [], "an explicitly linked park-served route is promoted to explicit route ownership")
        let linkedRoute = try XCTUnwrap(repository.all().first)
        XCTAssertEqual(linkedRoute.route, initialRoute)
        XCTAssertEqual(linkedRoute.projectID, firstID)
        XCTAssertEqual(linkedRoute.projectPath, childPath)

        let secondRoute = Route(hostname: "api.child.test", target: initialRoute.target, tls: .local)
        _ = await dispatcher.dispatch(.init(method: .routeAdd, params: .route(.init(route: secondRoute, projectID: firstID, projectPath: childPath))), handshaken: true)
        let beforeUnlink = try repository.all().sorted { $0.route.hostname < $1.route.hostname }
        XCTAssertEqual(Set(beforeUnlink.map(\.route.id)), Set([initialRoute.id, secondRoute.id]))
        XCTAssertEqual(beforeUnlink.map(\.projectID), [firstID, firstID])
        let observedBeforeUnlink = try await router.observedRoutes().sorted { $0.hostname < $1.hostname }
        XCTAssertEqual(observedBeforeUnlink, [initialRoute, secondRoute].sorted { $0.hostname < $1.hostname })

        let unlinked = await dispatcher.dispatch(.init(method: .projectUnlink, params: .unlink(.init(path: project.path, workingDirectory: root.path))), handshaken: true)
        guard case .projectMutation = unlinked.response.result else { return XCTFail("project unlink failed") }
        XCTAssertTrue(try repository.all().isEmpty, "unlink removes the project's explicit routes even under a parked root")
        XCTAssertTrue(try repository.parkRouteOwnerships().isEmpty)
        let observedAfterUnlink = try await router.observedRoutes()
        XCTAssertTrue(observedAfterUnlink.isEmpty)

        let relinked = await dispatcher.dispatch(.init(method: .projectLink, params: .link(.init(path: project.path, workingDirectory: root.path))), handshaken: true)
        guard case .projectMutation(let relinkResult) = relinked.response.result, let secondID = relinkResult.project?.id else { return XCTFail("relink failed") }
        XCTAssertNotEqual(secondID, firstID)
        XCTAssertTrue(try repository.all().isEmpty, "removed explicit routes do not come back on relink")
        XCTAssertTrue(try repository.parkRouteOwnerships().isEmpty)

        let unparked = await dispatcher.dispatch(.init(method: .pathUnpark, params: .unpark(.init(path: workspace.path, workingDirectory: root.path))), handshaken: true)
        guard case .parkedPathMutation(let unparkResult) = unparked.response.result else { return XCTFail("unpark failed") }
        XCTAssertTrue(unparkResult.reconciliation?.removed.isEmpty ?? true)
        XCTAssertTrue(try repository.all().isEmpty)
        XCTAssertTrue(try repository.parkRouteOwnerships().isEmpty)
        let remainingProjects = try await registry.linkedProjects()
        XCTAssertTrue(remainingProjects.contains { $0.id?.rawValue == secondID })
        XCTAssertTrue(FileManager.default.fileExists(atPath: childPath))
        let observedAfterUnpark = try await router.observedRoutes()
        XCTAssertTrue(observedAfterUnpark.isEmpty)
    }

    func testM13TrustAndUntrustTraverseDispatcherWithParameterlessRequests() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let fake = DispatcherTrustFake()
        let keychain = LocalCAKeychain(tag: "dev.vaelen.ipc.\(UUID().uuidString)")
        defer { try? keychain.removeCAKey() }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let tls = TLSCapability(layout: layout, store: store, keychain: keychain, trustBoundary: fake)
        _ = try await tls.install()
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: registry, tls: tls)
        let handshake = await dispatcher.dispatch(IPCRequest(method: .handshake, params: .handshake(.init(client: .init(name: "test", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)))), handshaken: false)
        XCTAssertTrue(handshake.handshaken)

        let trusted = await dispatcher.dispatch(IPCRequest(method: .tlsTrustLocalCA), handshaken: true)
        guard case .tlsTrust(let trust)? = trusted.response.result else { return XCTFail("missing typed trust response") }
        XCTAssertEqual(trust.result.operation, .confirmed)
        XCTAssertNil(IPCRequest(method: .tlsTrustLocalCA).params)

        let untrusted = await dispatcher.dispatch(IPCRequest(method: .tlsRemoveLocalCATrust), handshaken: true)
        guard case .tlsTrust(let remove)? = untrusted.response.result else { return XCTFail("missing typed untrust response") }
        XCTAssertEqual(remove.result.operation, .removed)
        XCTAssertNil(IPCRequest(method: .tlsRemoveLocalCATrust).params)
    }

    func testDispatcherHandshakeRequiresMatchingSchemaBeforeNormalDispatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite")))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: registry)

        let old = await dispatcher.dispatch(IPCRequest(method: .handshake, params: .handshake(.init(client: .init(name: "old", version: "0.0.10-dev")))), handshaken: false)
        XCTAssertEqual(old.response.error?.code, .coreIncompatible)
        XCTAssertFalse(old.handshaken)

        let schemaFive = await dispatcher.dispatch(IPCRequest(method: .handshake, params: .handshake(.init(client: .init(name: "installed-val", version: "previous", schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion - 1, buildIdentity: "previous")))), handshaken: false)
        XCTAssertEqual(schemaFive.response.error?.code, .coreIncompatible, "Schema-5 installed CLI cannot issue commands to schema-6 Core")
        XCTAssertFalse(schemaFive.handshaken)

        let current = await dispatcher.dispatch(IPCRequest(method: .handshake, params: .handshake(.init(client: .init(name: "current", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)))), handshaken: false)
        XCTAssertTrue(current.handshaken)
        guard case .handshake(let result) = current.response.result else { return XCTFail("handshake did not return compatibility identity") }
        XCTAssertEqual(result.schemaCompatibilityVersion, VaelenBuildInfo.schemaCompatibilityVersion)
        XCTAssertEqual(result.buildIdentity, VaelenBuildInfo.buildIdentity)
    }

    func testDispatcherRejectsNormalCommandBeforeHandshake() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite")))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: registry)

        let result = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: false)

        XCTAssertEqual(result.response.error?.code, .invalidRequest)
        XCTAssertEqual(result.response.error?.message, "Handshake is required before other requests.")
    }

    func testDispatcherRejectsUnknownMethodStructurally() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite")))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "0.0.1-dev", pid: 1), registry: registry)

        let result = await dispatcher.dispatch(IPCRequest(rawMethod: "project.future"), handshaken: true)

        XCTAssertEqual(result.response.error?.code, .invalidRequest)
    }

    func testRouteMutationPersistsThroughCoreAndSurvivesDispatcherRecreation() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let repository = RouteIntentRepository(store: store)
        let route = Route(hostname: "persisted.test", target: .staticFiles(documentRoot: "/tmp/persisted"), tls: .disabled)
        let intent = RouteIntent(route: route)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "0.0.1-dev", pid: 1), registry: registry, routeRepository: repository)

        let added = await dispatcher.dispatch(IPCRequest(method: .routeAdd, params: .route(intent)), handshaken: true)
        guard case .routeMutation(let addedIntent) = added.response.result else { return XCTFail("route add did not return the route") }
        XCTAssertEqual(addedIntent, intent)

        let recreated = try CoreRequestDispatcher(runtime: CoreRuntime(version: "0.0.1-dev", pid: 2), registry: registry, routeRepository: repository)
        let listed = await recreated.dispatch(IPCRequest(method: .routeList), handshaken: true)
        guard case .routeList(let result) = listed.response.result else { return XCTFail("route list did not return routes") }
        XCTAssertEqual(result.routes, [intent])

        let removed = await recreated.dispatch(IPCRequest(method: .routeRemove, params: .routeRemove(.init(id: route.id))), handshaken: true)
        guard case .routeList(let afterRemoval) = removed.response.result else { return XCTFail("route remove did not return routes") }
        XCTAssertTrue(afterRemoval.routes.isEmpty)
    }

    func testExplicitRouteAssociationChangesOnlyMetadataAndIsIdempotent() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projectRoot = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot.appendingPathComponent("public"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectRoot.appendingPathComponent("bootstrap"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectRoot.appendingPathComponent("config"), withIntermediateDirectories: true)
        try Data("<?php".utf8).write(to: projectRoot.appendingPathComponent("artisan"))
        try Data("<?php".utf8).write(to: projectRoot.appendingPathComponent("public/index.php"))
        try Data("{\"require\":{\"laravel/framework\":\"^11.0\",\"php\":\"^8.3\"}}".utf8).write(to: projectRoot.appendingPathComponent("composer.json"))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let project = try await registry.link(path: projectRoot)
        guard let projectID = project.id else { return XCTFail("linked project did not receive an ID") }
        let repository = RouteIntentRepository(store: store)
        let route = Route(hostname: "project.test", target: .fastCGI(socketPath: "/tmp/php.sock", documentRoot: projectRoot.appendingPathComponent("public").path), tls: .local)
        let intent = RouteIntent(route: route)
        try repository.upsert(intent)
        let router = InMemoryRouter()
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: registry, router: router, routeRepository: repository)

        let request = IPCRequest(method: .routeProjectAssociationAttach, params: .routeAssociation(.init(routeID: route.id, projectID: projectID)))
        let response = await dispatcher.dispatch(request, handshaken: true)
        guard case .routeAssociation(let association) = response.response.result else { return XCTFail("association did not return typed result") }
        XCTAssertEqual(association.state, .associated)
        XCTAssertEqual(association.route.route, route)
        XCTAssertEqual(try repository.all().first?.projectID, projectID.rawValue)
        XCTAssertEqual(try repository.all().first?.projectPath, projectRoot.path)
        let routerStatus = await router.status()
        XCTAssertEqual(routerStatus.routeCount, 0)

        let second = await dispatcher.dispatch(request, handshaken: true)
        guard case .routeAssociation(let repeated) = second.response.result else { return XCTFail("repeated association did not return typed result") }
        XCTAssertEqual(repeated.state, .satisfied)
        XCTAssertEqual(try repository.all().first?.route, route)
    }

    func testRouteAssociationRejectsExistingDifferentProject() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let firstRoot = root.appendingPathComponent("first")
        let secondRoot = root.appendingPathComponent("second")
        try FileManager.default.createDirectory(at: firstRoot, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondRoot, withIntermediateDirectories: true)
        let first = try await registry.link(path: firstRoot)
        let second = try await registry.link(path: secondRoot)
        let repository = RouteIntentRepository(store: store)
        let route = Route(hostname: "owned.test", target: .staticFiles(documentRoot: firstRoot.path), tls: .disabled)
        try repository.upsert(RouteIntent(route: route, projectID: first.id?.rawValue, projectPath: firstRoot.path))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: VaelenBuildInfo.version, pid: 1), registry: registry, routeRepository: repository)

        let response = await dispatcher.dispatch(IPCRequest(method: .routeProjectAssociationAttach, params: .routeAssociation(.init(routeID: route.id, projectID: second.id!))), handshaken: true)
        XCTAssertEqual(response.response.error?.code, .invalidRequest)
        XCTAssertEqual(try repository.all().first?.projectID, first.id?.rawValue)
    }

    func testUnlinkPreservesDurableRouteAssociationAsOrphanedState() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let projectRoot = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        let project = try await registry.link(path: projectRoot)
        let repository = RouteIntentRepository(store: store)
        let route = Route(hostname: "orphan.test", target: .staticFiles(documentRoot: projectRoot.path), tls: .disabled)
        try repository.upsert(RouteIntent(route: route, projectID: project.id?.rawValue, projectPath: projectRoot.path))

        try await registry.unlink(path: projectRoot)

        let persisted = try repository.all().first
        XCTAssertEqual(persisted?.projectID, project.id?.rawValue)
        XCTAssertEqual(persisted?.projectPath, projectRoot.path)
    }

    func testDispatcherDoesNotConvertRepositoryFailureIntoEmptyRoutes() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        try store.execute("DROP TABLE route_intents")
        let registry = ProjectRegistry(store: store)
        let repository = RouteIntentRepository(store: store)

        XCTAssertThrowsError(try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, routeRepository: repository)) { error in
            XCTAssertNotNil(error as? SQLiteStateError)
        }
    }

    func testDispatcherRejectsMalformedTransitionProvenanceAtStartup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        try store.execute("INSERT INTO route_target_transitions (route_id,project_id,previous_route_json,desired_route_json,previous_provider_json,desired_provider_json,previous_socket,desired_socket,state) VALUES ('bad','bad',X'00',X'00',X'00',X'00','a','b','providerPending')")
        let registry = ProjectRegistry(store: store)
        XCTAssertThrowsError(try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, routeRepository: RouteIntentRepository(store: store))) { error in
            XCTAssertEqual(error as? SQLiteStateError, .invalidRecord)
        }
    }

    func testProjectReconciliationRejectsDiscoveredProjects() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projectRoot = root.appendingPathComponent("discovered")
        for path in ["bootstrap", "config", "public"] {
            try FileManager.default.createDirectory(at: projectRoot.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        try Data("marker".utf8).write(to: projectRoot.appendingPathComponent("artisan"))
        try Data("<?php".utf8).write(to: projectRoot.appendingPathComponent("public/index.php"))
        defer { try? FileManager.default.removeItem(at: root) }
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite")))
        _ = try await registry.park(path: root)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "0.0.1-dev", pid: 1), registry: registry)

        let listed = await dispatcher.dispatch(IPCRequest(method: .projectList, params: .listProjects(.init())), handshaken: true)
        guard case .projectList(let listedResult) = listed.response.result else { return XCTFail("combined project list unavailable") }
        XCTAssertEqual(listedResult.projects.first(where: { $0.name == "discovered" })?.registration, "discovered")

        let status = await dispatcher.dispatch(IPCRequest(method: .projectStatus, params: .projectEnvironment(.init(selector: "discovered", workingDirectory: root.path))), handshaken: true)
        XCTAssertNil(status.response.error)

        let result = await dispatcher.dispatch(IPCRequest(method: .projectActivate, params: .projectEnvironment(.init(selector: "discovered", workingDirectory: root.path))), handshaken: true)

        XCTAssertEqual(result.response.error?.code, .invalidRequest)
        XCTAssertEqual(result.response.error?.message, "Project reconciliation requires a registered linked project.")

        let plan = await dispatcher.dispatch(IPCRequest(method: .projectPlan, params: .projectEnvironment(.init(selector: "discovered", workingDirectory: root.path))), handshaken: true)
        XCTAssertEqual(plan.response.error?.code, .invalidRequest)
        XCTAssertEqual(plan.response.error?.message, "Project reconciliation requires a registered linked project.")
    }

    func testProjectActivationStartsOneMailpitForMultipleAliasesAndReusesIt() async throws {
        guard let package = MailpitModule().installedVersions().first else { throw XCTSkip("Mailpit package prerequisite unavailable") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let projectRoot = root.appendingPathComponent("project")
        try FileManager.default.createDirectory(at: projectRoot, withIntermediateDirectories: true)
        var ownedMailpit: MailpitModule?
        var serviceMayHaveStarted = false
        defer {
            let mayRemoveRoot: Bool
            if let mailpit = ownedMailpit, serviceMayHaveStarted || mailpit.status().state == .running {
                do {
                    _ = try mailpit.stop()
                    let state = mailpit.status().state
                    mayRemoveRoot = state == .stopped || state == .installed
                } catch {
                    mayRemoveRoot = false
                }
            } else {
                mayRemoveRoot = true
            }
            if mayRemoveRoot { removeTestRoot(root) }
        }
        let configuration = MailpitRuntimeConfiguration(smtpPort: try availablePort(), httpPort: try availablePort())
        try Data("version: 2\nservices:\n  mail:\n    kind: mailpit\n    instance: default\n    version: mailpit-\(package.version)\n  notifications:\n    kind: mailpit\n    instance: default\n    version: mailpit-\(package.version)\n".utf8).write(to: projectRoot.appendingPathComponent("vaelen.yml"))
        try Data("MAIL_MAILER=smtp\nMAIL_HOST=127.0.0.1\nMAIL_PORT=\(configuration.smtpPort)\nMAIL_PASSWORD=null\n".utf8).write(to: projectRoot.appendingPathComponent(".env"))

        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("vaelen"))
        let finalPackage = layout.mailpitPackagesDirectoryURL.appendingPathComponent(package.version, isDirectory: true)
        try FileManager.default.createDirectory(at: layout.mailpitPackagesDirectoryURL, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: package.packagePath), to: finalPackage)
        let chmod = Process(); chmod.executableURL = URL(fileURLWithPath: "/bin/chmod"); chmod.arguments = ["-R", "u+w", finalPackage.path]; try chmod.run(); chmod.waitUntilExit()
        let copiedPackage = MailpitPackage(version: package.version, architecture: package.architecture, packagePath: finalPackage.path, executablePath: finalPackage.appendingPathComponent("mailpit").path, source: package.source, artifactSHA256: package.artifactSHA256, license: package.license, installedAt: package.installedAt)
        try JSONEncoder().encode(copiedPackage).write(to: finalPackage.appendingPathComponent(".vaelen-package.json"), options: .atomic)
        let mailpit = MailpitModule(layout: layout, configuration: configuration)
        try FileManager.default.createDirectory(at: URL(fileURLWithPath: mailpit.instanceDatabasePath()).deletingLastPathComponent(), withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: mailpit.instanceDatabasePath(), contents: Data())
        ownedMailpit = mailpit
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let registry = ProjectRegistry(store: store)
        _ = try await registry.link(path: projectRoot)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "0.0.1-dev", pid: 1), registry: registry, mailpit: mailpit, router: InMemoryRouter(), routeRepository: RouteIntentRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL.appendingPathExtension("routes"))), serviceInstances: ServiceInstanceRepository(store: store))

        let planResponse = await dispatcher.dispatch(IPCRequest(method: .projectPlan, params: .projectEnvironment(.init(selector: projectRoot.path, workingDirectory: root.path))), handshaken: true)
        guard case .projectPlan(let planResult) = planResponse.response.result else { return XCTFail("project plan did not return a plan") }
        XCTAssertEqual(planResult.plan.state, .actionable)
        XCTAssertEqual(planResult.plan.operations.map(\.id), ["service.mail", "service.notifications"])

        serviceMayHaveStarted = true
        let activationResponse = await dispatcher.dispatch(IPCRequest(method: .projectActivate, params: .projectEnvironment(.init(selector: projectRoot.path, workingDirectory: root.path))), handshaken: true)
        guard case .projectActivation(let activationResult) = activationResponse.response.result else { return XCTFail("project activation did not return an execution result") }
        XCTAssertEqual(activationResult.execution.state, .succeeded)
        XCTAssertEqual(activationResult.execution.operations.filter { $0.state == .succeeded }.count, 2)
        let firstPID = mailpit.status().pid
        XCTAssertEqual(mailpit.status().state, .running)

        let secondResponse = await dispatcher.dispatch(IPCRequest(method: .projectActivate, params: .projectEnvironment(.init(selector: projectRoot.path, workingDirectory: root.path))), handshaken: true)
        guard case .projectActivation(let secondResult) = secondResponse.response.result else { return XCTFail("second activation did not return an execution result") }
        XCTAssertEqual(secondResult.execution.state, .succeeded)
        XCTAssertEqual(mailpit.status().pid, firstPID)
        let downResponse = await dispatcher.dispatch(IPCRequest(method: .projectDown, params: .projectEnvironment(.init(selector: projectRoot.path, workingDirectory: root.path))), handshaken: true)
        guard case .projectActivation(let downResult) = downResponse.response.result else { return XCTFail("project down did not return a release result") }
        XCTAssertEqual(downResult.execution.state, .succeeded)
        XCTAssertEqual(downResult.execution.operations.filter { $0.state == .succeeded }.count, 1)
        XCTAssertEqual(mailpit.status().state, .running)
        XCTAssertEqual(mailpit.status().pid, firstPID)
        _ = try mailpit.stop()
    }

    private func removeTestRoot(_ root: URL) {
        guard FileManager.default.fileExists(atPath: root.path) else { return }
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/bin/chmod"); process.arguments = ["-R", "u+w", root.path]; try? process.run(); process.waitUntilExit(); try? FileManager.default.removeItem(at: root)
    }

    private func availablePort() throws -> Int {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw MailpitModuleError.processFailed("socket") }
        defer { close(descriptor) }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_port = 0; address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw MailpitModuleError.processFailed("bind") }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let result = withUnsafeMutablePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) } }
        guard result == 0 else { throw MailpitModuleError.processFailed("getsockname") }
        return Int(UInt16(bigEndian: address.sin_port))
    }

    func testShutdownWithStopServicesFalseKeepsConfiguredServiceRunning() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("shutdown-keep-services-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let mailpit = MailpitModule(layout: layout)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)

        let keptDispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, mailpit: mailpit)
        let keptResponse = await keptDispatcher.performShutdown(stopServices: false)
        let keptComponent = try XCTUnwrap(keptResponse.components.first { $0.component == "mailpit" })
        XCTAssertTrue(keptComponent.succeeded)
        XCTAssertTrue(keptComponent.detail.contains("Kept running"))
        XCTAssertNotNil(keptResponse.components.first { $0.component == "postgresql" })
        XCTAssertNotNil(keptResponse.components.first { $0.component == "valkey" })

        let stoppedDispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, mailpit: mailpit)
        let stoppedResponse = await stoppedDispatcher.performShutdown(stopServices: true)
        let stoppedComponent = try XCTUnwrap(stoppedResponse.components.first { $0.component == "mailpit" })
        XCTAssertTrue(stoppedComponent.succeeded)
        XCTAssertEqual(stoppedComponent.detail, "Stopped or already stopped.")
    }

    func testCaddyInstallThroughDispatcherRecordsPackage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("caddy-dispatcher-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let caddy = try makeCaddyFixtureModule(root: root)
        let store = try SQLiteStateStore(databaseURL: root.appendingPathComponent("state.sqlite"))
        let registry = ProjectRegistry(store: store)
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: 1), registry: registry, caddy: caddy)

        let before = await dispatcher.dispatch(IPCRequest(method: .caddyVersions), handshaken: true)
        guard case .caddyVersions(let beforeResult)? = before.response.result else { return XCTFail("caddy versions not listed before install") }
        XCTAssertEqual(beforeResult.caddy.available, ["2.11.4"])
        XCTAssertTrue(beforeResult.caddy.installed.isEmpty)

        let install = await dispatcher.dispatch(IPCRequest(method: .caddyInstall, params: .phpVersion(.init(version: "2.11.4"))), handshaken: true)
        XCTAssertNil(install.response.error)
        guard case .caddyVersions(let afterResult)? = install.response.result else { return XCTFail("caddy versions not listed after install") }
        XCTAssertEqual(afterResult.caddy.installed.map(\.version), ["2.11.4"])
    }

    private func makeCaddyFixtureModule(root: URL) throws -> CaddyModule {
        let fixtureRoot = root.appendingPathComponent("fixture", isDirectory: true)
        try FileManager.default.createDirectory(at: fixtureRoot, withIntermediateDirectories: true)
        let source = fixtureRoot.appendingPathComponent("caddy.c")
        let executable = fixtureRoot.appendingPathComponent("caddy")
        try "#include <stdio.h>\n#include <string.h>\nint main(int argc, char **argv) { if (argc > 1 && strcmp(argv[1], \"version\") == 0) { puts(\"v2.11.4\"); return 0; } return 0; }\n".write(to: source, atomically: true, encoding: .utf8)
        let compile = Process()
        let compileOutput = Pipe()
        compile.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        compile.arguments = ["--sdk", "macosx", "clang", "-arch", "arm64", "-mmacosx-version-min=14.0", "-o", executable.path, source.path]
        compile.standardOutput = compileOutput
        compile.standardError = compileOutput
        try compile.run()
        _ = compileOutput.fileHandleForReading.readDataToEndOfFile()
        compile.waitUntilExit()
        guard compile.terminationStatus == 0 else { throw NSError(domain: "DispatcherCaddyFixture", code: Int(compile.terminationStatus)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let artifactFile = "caddy_2.11.4_mac_arm64.tar.gz"
        let archive = fixtureRoot.appendingPathComponent(artifactFile)
        let tar = Process()
        tar.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        tar.arguments = ["-czf", archive.path, "-C", fixtureRoot.path, "caddy"]
        try tar.run()
        tar.waitUntilExit()
        guard tar.terminationStatus == 0 else { throw NSError(domain: "DispatcherCaddyFixture", code: Int(tar.terminationStatus)) }
        let checksum = SHA512.hash(data: try Data(contentsOf: archive)).map { String(format: "%02x", $0) }.joined()
        let checksumFile = fixtureRoot.appendingPathComponent("checksums.txt")
        try "\(checksum)  \(artifactFile)\n".write(to: checksumFile, atomically: true, encoding: .utf8)
        let manifest = CaddyManifest(version: "2.11.4", platform: "macos", architecture: "arm64", artifactFile: artifactFile, artifactURL: archive, artifactSHA512: checksum, checksumURL: checksumFile, signatureURL: checksumFile, certificateURL: checksumFile, verificationMechanism: "test verifier", certificateIdentity: "test", certificateOIDCIssuer: "test", license: "Apache-2.0")
        return CaddyModule(layout: VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true)), manifest: manifest, downloader: CopyCaddyDownloader(), verifier: AcceptingCaddyVerifier())
    }
}

private struct AcceptingCaddyVerifier: CaddyArtifactVerifier {
    func verify(checksum: URL, signature: URL, certificate: URL, identity: String, issuer: String) throws {}
}

private struct CopyCaddyDownloader: CaddyArtifactDownloader {
    func download(_ url: URL, to destination: URL) throws { try FileManager.default.copyItem(at: url, to: destination) }
}
