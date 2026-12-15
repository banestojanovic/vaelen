import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    func withPHPPackageOperation<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        guard phpPackageOperationsInFlight == 0 else { throw PHPModuleError.operationInProgress("another PHP package operation is active") }
        guard !shutdownBegun else { throw PHPModuleError.operationInProgress("Core shutdown is in progress") }
        phpPackageOperationsInFlight += 1
        defer { phpPackageOperationsInFlight -= 1 }
        return try await body()
    }

    func installPostgreSQL(_ module: PostgreSQLServiceModule) async throws -> String {
        guard !postgresqlInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "A PostgreSQL package build is already in progress.") }
        guard !shutdownBegun else { throw IPCErrorPayload(code: .invalidRequest, message: "Core shutdown is in progress.") }
        postgresqlInstallInFlight = true
        defer { postgresqlInstallInFlight = false }
        return try await Task.detached(priority: .utility) { try module.install() }.value
    }

    func installValkey(_ module: ValkeyServiceModule) async throws -> String {
        guard !valkeyInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "A Valkey package build is already in progress.") }
        guard !shutdownBegun else { throw IPCErrorPayload(code: .invalidRequest, message: "Core shutdown is in progress.") }
        valkeyInstallInFlight = true
        defer { valkeyInstallInFlight = false }
        return try await Task.detached(priority: .utility) { try module.install() }.value
    }

    func installMinIO(_ module: MinIOModule, version: String) async throws -> MinIOPackage {
        guard !minioInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "A MinIO source build is already in progress.") }
        guard !shutdownBegun else { throw IPCErrorPayload(code: .invalidRequest, message: "Core shutdown is in progress.") }
        minioInstallInFlight = true
        defer { minioInstallInFlight = false }
        return try await Task.detached(priority: .utility) { try module.install(requestedVersion: version) }.value
    }

    func installTypesense(_ module: TypesenseModule, version: String) async throws -> TypesensePackage {
        guard !typesenseInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "A Typesense download is already in progress.") }
        guard !shutdownBegun else { throw IPCErrorPayload(code: .invalidRequest, message: "Core shutdown is in progress.") }
        typesenseInstallInFlight = true
        defer { typesenseInstallInFlight = false }
        return try await Task.detached(priority: .utility) { try module.install(requestedVersion: version) }.value
    }

    func installMongoDB(_ module: MongoDBModule, version: String) async throws -> MongoDBPackage {
        guard !mongoDBInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "A MongoDB download is already in progress.") }
        guard !shutdownBegun else { throw IPCErrorPayload(code: .invalidRequest, message: "Core shutdown is in progress.") }
        mongoDBInstallInFlight = true
        defer { mongoDBInstallInFlight = false }
        return try await Task.detached(priority: .utility) { try module.install(requestedVersion: version) }.value
    }

    func selectDefaultAndReconcile(module: PHPModule, version: String) async throws -> PHPDefaultSelectionResult {

        let catalog = try await Task.detached { try module.selectDefault(requestedVersion: version) }.value
        try serviceIntents.set("php:\(version)", enabled: true)
        let reconcileStarted = ContinuousClock.now
        var failures = [String]()
        failures.append(contentsOf: await reresolvePHPSockets())
        let converged = await reconcileInheritedPHPRoutes(failures: &failures)
        _ = converged
        let reconciliationFinished = ContinuousClock.now
        lastPHPDefaultSwitchTimings = module.defaultSwitchTimings().merging(["apply_verify_ms": timingMilliseconds(reconcileStarted.duration(to: reconciliationFinished))]) { _, new in new }
        logger.info("PHP default switch version=\(version, privacy: .public) routing-reconciliation_ms=\(self.timingMilliseconds(reconcileStarted.duration(to: reconciliationFinished)), privacy: .public) failures=\(failures.count, privacy: .public)")
        let issues = await phpProjectIssues(from: failures)
        return PHPDefaultSelectionResult(catalog: catalog, projectIssues: issues, routingIssues: failures.filter { $0.hasPrefix("Routing:") })
    }

    func phpProjectIssues(from failures: [String]) async -> [PHPDefaultProjectIssue] {
        let projects = (try? await registry.linkedProjects()) ?? []
        return projects.compactMap { project in
            let related = failures.filter { $0.hasPrefix("\(project.name):") }
            guard !related.isEmpty else { return nil }
            return PHPDefaultProjectIssue(projectName: project.name, message: related.joined(separator: "; "))
        }
    }

    func reconcileInheritedPHPRoutes(failures: inout [String]) async -> Bool {
        let reconcileStarted = ContinuousClock.now
        let projects = (try? await registry.linkedProjects()) ?? []
        let overrides = (try? await registry.phpOverrides()) ?? [:]
        let inheritedProjects = projects.filter { $0.id.map { overrides[$0] == nil } == true }
        let scanFinished = ContinuousClock.now

        guard let observations = try? await collectProjectReportObservations() else {
            failures.append("Routing: Vaelen could not observe current project routes; retry the update")
            return false
        }

        var changed = [(Project, RouteID)]()
        for project in inheritedProjects {
            guard let id = project.id else { continue }
            guard let report = try? await projectEnvironmentReport(for: project, observations: observations) else {
                failures.append("\(project.name): Vaelen could not observe this project's PHP route; retry the update")
                continue
            }
            guard (try? await registry.phpOverride(for: id)) == nil,
                  (try? await registry.linkedProject(id: id)) != nil else { continue }
            for target in report.routeTargets where target.disposition != .satisfied {
                guard target.disposition == .actionable || target.disposition == .pending,
                      let socket = target.desiredSocket, let repository = routeRepository else {
                    failures.append("\(project.name): \(target.reason ?? "PHP route target cannot be reconciled")")
                    continue
                }
                do {
                    if target.persistedSocket != socket {
                        let transition = try repository.persistFastCGITargetTransition(id: target.routeID, projectID: id.rawValue, expectedSocket: target.persistedSocket, desiredSocket: socket)
                        routeIntents[target.routeID] = transition.intent
                    }
                    changed.append((project, target.routeID))
                } catch { failures.append("\(project.name): \(error.localizedDescription)") }
            }
        }
        let planned = ContinuousClock.now
        if !changed.isEmpty {
            var routingFailed = false
            do { try await router.reconcile(routes: servedRoutes) }
            catch { failures.append("Routing: \(error.localizedDescription)"); routingFailed = true }
            guard let verifiedObservations = try? await collectProjectReportObservations() else {
                failures.append("Routing: Vaelen could not verify the applied routes; retry the update")
                return false
            }
            for project in inheritedProjects where !routingFailed && changed.contains(where: { $0.0.id == project.id }) {
                guard let report = try? await projectEnvironmentReport(for: project, observations: verifiedObservations) else {
                    failures.append("\(project.name): Vaelen could not verify this project's route after the update")
                    continue
                }
                for (owner, routeID) in changed where owner.id == project.id {
                    if report.routeTargets.first(where: { $0.routeID == routeID })?.disposition != .satisfied {
                        failures.append("\(project.name): route \(routeID) is still pending; retry after resolving routing health")
                    }
                }
            }
        }
        let finished = ContinuousClock.now
        let failureCount = failures.count
        logger.info("PHP inherited-route convergence projects=\(inheritedProjects.count, privacy: .public) scan_ms=\(self.timingMilliseconds(reconcileStarted.duration(to: scanFinished)), privacy: .public) planning_ms=\(self.timingMilliseconds(scanFinished.duration(to: planned)), privacy: .public) apply_verify_ms=\(self.timingMilliseconds(planned.duration(to: finished)), privacy: .public) failures=\(failureCount, privacy: .public)")
        return failures.isEmpty
    }

    func reresolvePHPSockets() async -> [String] {
        guard let php, let routeRepository else { return [] }
        let installedVersions = php.eligibleInstalledVersions().map(\.version)
        let defaultVersion = php.defaultVersion()
        let overrides = (try? await registry.phpOverrides()) ?? [:]
        let projects = (try? await registry.linkedProjects()) ?? []
        let pathService = CanonicalPathService()
        func project(for intent: RouteIntent) -> Project? {
            if let projectID = intent.projectID, let project = projects.first(where: { $0.id?.rawValue == projectID }) { return project }
            guard let projectPath = intent.projectPath else { return nil }
            let canonical = pathService.canonicalize(projectPath).string
            return projects.first { $0.rootPath.string == canonical }
        }
        let current = routeIntents.values.sorted { $0.route.hostname < $1.route.hostname }
        var socketByVersion = [String: String?]()
        let resolution = PHPRouteSocketReresolver.reresolve(
            intents: current,
            installedVersions: installedVersions,
            defaultVersion: defaultVersion,
            overrideVersion: { intent in
                guard let project = project(for: intent), let id = project.id else { return nil }
                return overrides[id]
            },
            socketPath: { version in
                if let cached = socketByVersion[version] { return cached }
                let socket = (try? php.status(requestedVersion: version))?.socket
                socketByVersion[version] = socket
                return socket
            }
        )
        var issues = resolution.issues.map { issue -> String in
            if let intent = current.first(where: { $0.route.id == issue.routeID }), let project = project(for: intent) {
                return "\(project.name): \(issue.message)"
            }
            return "Routing: \(issue.hostname): \(issue.message)"
        }
        let pendingByRoute = Dictionary(uniqueKeysWithValues: ((try? routeRepository.pendingTransitions()) ?? []).map { ($0.routeID, $0) })
        let currentByID = Dictionary(uniqueKeysWithValues: current.map { ($0.route.id, $0) })
        var changed = false
        for updated in resolution.intents {
            guard let before = currentByID[updated.route.id], before.route.target != updated.route.target else { continue }
            guard case .fastCGI(let desiredSocket, _) = updated.route.target,
                  case .fastCGI(let currentSocket, _) = before.route.target else { continue }
            let issuePrefix = project(for: before).map { "\($0.name): " } ?? "Routing: \(before.route.hostname): "
            if let transition = pendingByRoute[updated.route.id] {
                if transition.desiredSocket == desiredSocket {
                    routeIntents[updated.route.id] = updated
                    changed = true
                } else {
                    issues.append("\(issuePrefix)a PHP route change is already in progress; retry after it completes")
                }
                continue
            }
            let currentVersion = PHPRouteSocketReresolver.phpVersion(inSocketPath: currentSocket)
            do {
                if let projectID = updated.projectID, let currentVersion, installedVersions.contains(currentVersion) {
                    let transition = try routeRepository.persistFastCGITargetTransition(id: updated.route.id, projectID: projectID, expectedSocket: currentSocket, desiredSocket: desiredSocket)
                    routeIntents[updated.route.id] = transition.intent
                } else {
                    try routeRepository.upsert(updated)
                    routeIntents[updated.route.id] = updated
                }
                changed = true
            } catch {
                issues.append("\(issuePrefix)\(error.localizedDescription)")
            }
        }
        if changed, (await router.status()).state == .running {
            do { try await router.reconcile(routes: servedRoutes) }
            catch { issues.append("Routing: \(error.localizedDescription)") }
        }
        return issues
    }

    func performPHPUpdate(module: PHPModule, params: PHPVersionRequest) async throws -> PHPUpdateResult {
        _ = try? await Task.detached { try module.refreshCatalogIfNeeded() }.value

        try await refusePinnedOrServingUpdateSource(module: module, params: params)
        let outcome = try await Task.detached { try module.update(requestedVersion: params.version, sourceVersion: params.sourceVersion, holdOpenOnSuccess: true) }.value

        let convergence = await convergeAfterPHPUpdate(outcome: outcome, module: module)
        return PHPUpdateResult(outcome: outcome, convergence: convergence.converged, convergenceError: convergence.failure)
    }

    func refusePinnedOrServingUpdateSource(module: PHPModule, params: PHPVersionRequest) async throws {
        guard let source = try? module.updateSourceCandidate(target: params.version, sourceVersion: params.sourceVersion) else { return }
        let overrides = (try? await registry.phpOverrides()) ?? [:]
        if !overrides.isEmpty {
            let projects = (try? await registry.linkedProjects()) ?? []
            let pinned = overrides.compactMap { (id, version) -> String? in
                guard version == source.version else { return nil }
                return projects.first { $0.id == id }?.name ?? id.rawValue.uuidString
            }.sorted()
            if !pinned.isEmpty {
                throw PHPModuleError.invalidUpdateSource("PHP \(source.version) cannot be updated because explicitly pinned projects still require it: \(pinned.joined(separator: ", ")). Change those projects to PHP \(params.version) or the default first, then update again.")
            }
        }

        let sourceSocket = (try? module.status(requestedVersion: source.version))?.socket
        if let sourceSocket {
            let expected = URL(fileURLWithPath: sourceSocket).standardizedFileURL.path
            let stranded = routeIntents.values.compactMap { intent -> String? in
                guard case .fastCGI(let socket, _) = intent.route.target,
                      URL(fileURLWithPath: socket).standardizedFileURL.path == expected,
                      intent.projectID == nil
                else { return nil }
                return intent.route.hostname
            }.sorted()
            if !stranded.isEmpty {
                throw PHPModuleError.invalidUpdateSource("PHP \(source.version) cannot be updated because routes with no owning project still dial it: \(stranded.joined(separator: ", ")). Associate or remove those routes first, then update again.")
            }
        }
    }

    func convergeAfterPHPUpdate(outcome: PHPUpdateOutcome, module: PHPModule) async -> (converged: [String], failure: String?) {

        module.beginPostInstallConvergence(targetVersion: outcome.version)
        var converged: [String] = []
        var failures: [String] = []

        if outcome.wasRunning || outcome.isRunning {
            do { try serviceIntents.set("php:\(outcome.version)", enabled: true); converged.append("intents") }
            catch { failures.append("start intent: \(error.localizedDescription)") }
        }

        if outcome.isDefault {
            failures.append(contentsOf: await reresolvePHPSockets())
            await reconcileInheritedPHPRoutes(failures: &failures)
            if failures.isEmpty { converged.append("routes") }
        }
        var failure = failures.isEmpty ? nil : failures.joined(separator: "; ")
        if failure != nil {
            logger.warning("PHP \(outcome.version, privacy: .public) installed but convergence reported: \(failure!, privacy: .public)")
        }

        if failure == nil, let replaced = outcome.replacedVersion {
            do {

                let pinnedNow = (try? await registry.phpOverrides())?.values.contains(replaced) ?? false
                guard !pinnedNow else {
                    throw PHPModuleError.invalidUpdateSource("PHP \(replaced) became pinned while updating; it was kept installed.")
                }
                try await Task.detached { try module.stop(requestedVersion: replaced) }.value
                try await Task.detached { try module.removeReplacedRuntime(version: replaced) }.value
                try serviceIntents.set("php:\(replaced)", enabled: false)
                converged.append("cleanup")
                let removalIssues = await reresolvePHPSockets()
                if !removalIssues.isEmpty {
                    failures.append(contentsOf: removalIssues)
                    failure = failures.joined(separator: "; ")
                }
            } catch {
                failures.append("cleanup: \(error.localizedDescription)")
                failure = failures.joined(separator: "; ")
                logger.warning("PHP \(outcome.version, privacy: .public) installed but cleanup reported: \(error.localizedDescription, privacy: .public)")
            }
        }

        module.finishPostInstallConvergence(targetVersion: outcome.version, failure: failure)
        return (converged, failure)
    }

    func timingMilliseconds(_ duration: Duration) -> Double {
        let components = duration.components
        return Double(components.seconds) * 1_000 + Double(components.attoseconds) / 1_000_000_000_000_000
    }
}
