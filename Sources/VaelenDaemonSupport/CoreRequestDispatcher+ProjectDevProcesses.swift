import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    func projectDevProcess(_ request: ProjectDevProcessRequest) async throws -> ProjectDevProcessSnapshot {
        let requestedPath = CanonicalPathService().canonicalize(request.workingDirectory).string
        if request.action == .start {
            let project = try await resolveProject(selector: request.selector, workingDirectory: request.workingDirectory)
            guard project.registrationKind == .linked, project.availability == .available, let projectID = project.id else {
                throw ProjectDevProcessError.unavailable("Link an available project folder before starting project commands.")
            }
            if request.command == .laravelDev, let compiledSites {
                _ = await compiledSites.stop(projectID: projectID)
            }
            let launchKey = ProjectDevProcessLaunchKey(projectIdentity: "id:\(projectID.rawValue.uuidString.lowercased())", command: request.command)
            guard !stoppingProjectPaths.contains(requestedPath), !stoppingProjectPaths.contains(project.rootPath.string), !stoppingProjectIDs.contains(projectID) else {
                throw ProjectDevProcessError.unavailable("This project is stopping. Retry after project cleanup completes.")
            }
            let launch: ProjectDevProcessLaunch
            if let existing = projectDevProcessLaunches[launchKey] {
                launch = existing
            } else {
                let id = UUID()
                let task = Task { try await self.launchProjectDevProcess(request, project: project, requestedPath: requestedPath) }
                launch = ProjectDevProcessLaunch(id: id, task: task)
                projectDevProcessLaunches[launchKey] = launch
            }
            do {
                let session = try await launch.task.value
                recordProjectDevProcessLaunch(session, launchKey: launchKey, launchID: launch.id)
                return session.snapshot()
            } catch {
                if projectDevProcessLaunches[launchKey]?.id == launch.id { projectDevProcessLaunches.removeValue(forKey: launchKey) }
                throw error
            }
        }
        if request.action == .stop {
            stoppingProjectPaths.insert(requestedPath)
            defer { stoppingProjectPaths.remove(requestedPath) }
            let project = try? await resolveProject(selector: request.selector, workingDirectory: request.workingDirectory)
            let requestedProjectID = project?.id ?? request.selector.flatMap(UUID.init(uuidString:)).map(ProjectID.init(rawValue:))
            if let requestedProjectID { stoppingProjectIDs.insert(requestedProjectID) }
            defer { if let requestedProjectID { stoppingProjectIDs.remove(requestedProjectID) } }
            if let requestedProjectID {
                let launchKey = ProjectDevProcessLaunchKey(projectIdentity: "id:\(requestedProjectID.rawValue.uuidString.lowercased())", command: request.command)
                if let launch = projectDevProcessLaunches[launchKey] {
                    do {
                        let pendingSession = try await launch.task.value
                        let stopped = pendingSession.stop()
                        projectDevProcesses[ProjectDevProcessKey(projectID: requestedProjectID, command: request.command)] = pendingSession
                        if projectDevProcessLaunches[launchKey]?.id == launch.id { projectDevProcessLaunches.removeValue(forKey: launchKey) }
                        guard stopped else { return pendingSession.snapshot() }
                    } catch {
                        if projectDevProcessLaunches[launchKey]?.id == launch.id { projectDevProcessLaunches.removeValue(forKey: launchKey) }
                    }
                }
            }
            let session = requestedProjectID.flatMap { projectDevProcesses[ProjectDevProcessKey(projectID: $0, command: request.command)] }
                ?? projectDevProcesses.values.first { $0.projectPath == requestedPath && $0.command == request.command }
            guard let session else { return stoppedProjectDevProcessSnapshot(requestedPath, name: URL(fileURLWithPath: requestedPath).lastPathComponent, command: request.command) }
            guard session.stop() else { return session.snapshot() }
            return session.snapshot()
        }
        let project = try await resolveProject(selector: request.selector, workingDirectory: request.workingDirectory)
        guard project.registrationKind == .linked, let projectID = project.id else {
            throw ProjectDevProcessError.unavailable("Link this project before inspecting its commands.")
        }
        let key = ProjectDevProcessKey(projectID: projectID, command: request.command)
        let resolvedLaunchKey = ProjectDevProcessLaunchKey(projectIdentity: "id:\(projectID.rawValue.uuidString.lowercased())", command: request.command)
        if let launch = projectDevProcessLaunches[resolvedLaunchKey] {
            let session = try await launch.task.value
            recordProjectDevProcessLaunch(session, launchKey: resolvedLaunchKey, launchID: launch.id)
        }
        return projectDevProcesses[key]?.snapshot() ?? stoppedProjectDevProcess(project, command: request.command)
    }

    func projectEnvironmentFile(_ request: ProjectEnvironmentFileRequest) async throws -> ProjectEnvironmentFileResult {
        let project = try await resolveProject(selector: request.selector, workingDirectory: request.workingDirectory)
        guard project.registrationKind == .linked, project.availability == .available else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Link an available project folder before editing its .env file.")
        }
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        let store = ProjectEnvironmentFileStore()
        do {
            let snapshot: ProjectEnvironmentFileSnapshot
            switch request.fileAction {
            case .inspect:
                snapshot = try store.inspect(projectRoot: root, projectName: project.name)
            case .save:
                guard let contents = request.contents, let revision = request.expectedRevision else {
                    throw ProjectEnvironmentFileError.confirmationRequired
                }
                snapshot = try store.save(projectRoot: root, projectName: project.name, contents: contents, expectedRevision: revision, confirmed: request.confirmed)
            }
            return ProjectEnvironmentFileResult(fileSnapshot: snapshot)
        } catch {
            throw IPCErrorPayload(code: .invalidRequest, message: error.localizedDescription)
        }
    }

    func recordProjectDevProcessLaunch(_ session: ProjectDevProcessSession, launchKey: ProjectDevProcessLaunchKey, launchID: UUID) {
        guard projectDevProcessLaunches[launchKey]?.id == launchID else { return }
        projectDevProcesses[ProjectDevProcessKey(projectID: session.projectID, command: session.command)] = session
        projectDevProcessLaunches.removeValue(forKey: launchKey)
    }

    func launchProjectDevProcess(_ request: ProjectDevProcessRequest, project: Project, requestedPath: String) async throws -> ProjectDevProcessSession {
        guard let projectID = project.id else { throw ProjectDevProcessError.unavailable("Link an available project folder before starting project commands.") }
        guard !stoppingProjectIDs.contains(projectID), !stoppingProjectPaths.contains(project.rootPath.string), !stoppingProjectPaths.contains(requestedPath) else {
            throw ProjectDevProcessError.unavailable("This project is stopping. Retry after project cleanup completes.")
        }
        let key = ProjectDevProcessKey(projectID: projectID, command: request.command)
        if let existing = projectDevProcesses[key] {
            let snapshot = existing.snapshot()
            if snapshot.state == .running { return existing }
            if existing.child.hasLiveOwnedDescendants {
                throw ProjectDevProcessError.unavailable("A child process from the previous run is still alive. Stop it before starting another run.")
            }
            projectDevProcesses.removeValue(forKey: key)
        }
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true).standardizedFileURL
        guard root.resolvingSymlinksInPath().standardizedFileURL.path == project.rootPath.string else {
            throw ProjectDevProcessError.unavailable("The project folder now resolves through a symbolic link. Relink it before starting a command.")
        }
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: root.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw ProjectDevProcessError.unavailable("The project folder is unavailable.")
        }
        let launch = try await projectDevProcessLaunch(request.command, project: project)
        guard !shutdownBegun, !parentExitRequested, !stoppingProjectIDs.contains(projectID), !stoppingProjectPaths.contains(root.path), !stoppingProjectPaths.contains(requestedPath) else {
            throw ProjectDevProcessError.unavailable("This project is stopping. Retry after project cleanup completes.")
        }
        let (child, outputHandle) = try OwnedProjectProcess.launch(
            executable: URL(fileURLWithPath: launch.executable),
            arguments: launch.arguments,
            workingDirectory: root,
            environment: launch.environment,
            label: "\(project.name) · \(request.command.title)"
        )
        return ProjectDevProcessSession(projectID: projectID, projectName: project.name, projectPath: root.path, command: request.command, workingDirectory: root.path, child: child, outputHandle: outputHandle, commandLineOverride: launch.commandLineOverride)
    }

    func nodeResolution(project: Project) async throws -> (executable: String, npmScript: String, useNPMExecutable: Bool) {
        let environment = ProcessInfo.processInfo.environment
        let records = try await registry.nodeRecords()
        let manager = node
        let resolution = try await Task.detached(priority: .utility) {
            try manager.resolution(records: records, workingDirectory: project.rootPath.string)
        }.value
        switch resolution {
        case .managed(let identity, let executable):
            let npmScript = manager.packagesURL.appendingPathComponent(identity.version.description, isDirectory: true)
                .appendingPathComponent("lib/node_modules/npm/bin/npm-cli.js").path
            return (executable, npmScript, false)
        case .invocationPATH:
            let searchPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            guard let resolvedNode = Self.findExecutable(named: "node", searchPath: searchPath) else {
                throw ProjectDevProcessError.unavailable("No project Node selection is available and Node could not be resolved from the Core PATH.")
            }
            let siblingNPM = URL(fileURLWithPath: resolvedNode).deletingLastPathComponent().appendingPathComponent("npm").path
            guard FileManager.default.isExecutableFile(atPath: siblingNPM) else {
                throw ProjectDevProcessError.unavailable("The selected Node installation has no matching npm executable.")
            }
            return (resolvedNode, siblingNPM, true)
        }
    }

    func compiledBinaryLaunch(project: Project, info: CompiledSiteInfo?, arguments: [String]) async throws -> (executable: String, arguments: [String], environment: [String: String], commandLineOverride: String?) {
        guard let compiledSites, let projectID = project.id, let kind = project.siteKind else {
            throw ProjectDevProcessError.unavailable("Compiled site supervision is unavailable in this Core.")
        }
        let artifact = await compiledSites.compiledArtifactURL(projectID: projectID)
        guard FileManager.default.isExecutableFile(atPath: artifact.path) else {
            throw ProjectDevProcessError.unavailable("Start the site once so Vaelen builds \(info?.binaryName ?? project.name), then start this command.")
        }
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        let display = "\(info?.binaryName ?? project.name) \(arguments.joined(separator: " "))"
        return (artifact.path, arguments, compiledToolchainEnvironment(kind: kind, projectRoot: root), display)
    }

    func projectDevProcessLaunch(_ command: ProjectDevProcessCommand, project: Project) async throws -> (executable: String, arguments: [String], environment: [String: String], commandLineOverride: String?) {
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        var environment = ProcessInfo.processInfo.environment
        let info = CompiledSiteDetector.inspect(root: root)
        let isLaravel = info?.isLaravel == true
        switch command {
        case .vite:
            let scriptName = isLaravel ? "dev:vite" : "dev"
            let packageFile = root.appendingPathComponent("package.json")
            guard let packageData = try? Data(contentsOf: packageFile),
                  let package = try? JSONSerialization.jsonObject(with: packageData) as? [String: Any],
                  let scripts = package["scripts"] as? [String: Any],
                  let devScript = scripts[scriptName] as? String, !devScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw ProjectDevProcessError.unavailable(isLaravel ? "This project has no package.json scripts.dev:vite command." : "This project has no package.json scripts.dev command.")
            }
            let resolution = try await nodeResolution(project: project)
            let nodeDirectory = URL(fileURLWithPath: resolution.executable).deletingLastPathComponent().path
            let priorPath = environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
            environment["PATH"] = nodeDirectory + ":" + priorPath
            environment["NODE"] = resolution.executable
            let override = isLaravel ? "npm run dev:vite" : nil
            return resolution.useNPMExecutable
                ? (resolution.npmScript, ["run", scriptName], environment, override)
                : (resolution.executable, [resolution.npmScript, "run", scriptName], environment, override)
        case .queueWorker where project.siteKind != nil:
            return try await compiledBinaryLaunch(project: project, info: info, arguments: ["queue:work"])
        case .queueWorker:
            let artisan = root.appendingPathComponent("artisan")
            guard FileManager.default.fileExists(atPath: artisan.path) else {
                throw ProjectDevProcessError.unavailable("This project has no artisan command.")
            }
            guard let php else { throw ProjectDevProcessError.unavailable("The managed PHP runtime is unavailable.") }
            let phpVersion: String?
            if let projectID = project.id, let override = try await registry.phpOverride(for: projectID) { phpVersion = override }
            else { phpVersion = php.defaultVersion() }
            guard let phpVersion else { throw ProjectDevProcessError.unavailable("Select or install a PHP version before starting a queue worker.") }
            let commandLine = try php.commandLine(requestedVersion: phpVersion, arguments: ["artisan", "queue:work"])
            environment["PHP_INI_SCAN_DIR"] = ""
            return (commandLine.executable, commandLine.arguments, environment, nil)
        case .scheduleWorker:
            guard project.siteKind != nil else { throw ProjectDevProcessError.unavailable("The scheduler is available for Laravel Rust and Go projects.") }
            return try await compiledBinaryLaunch(project: project, info: info, arguments: ["schedule:work"])
        case .reverbServer:
            guard project.siteKind != nil else { throw ProjectDevProcessError.unavailable("Reverb is available for Laravel Rust and Go projects.") }
            if isLaravel { applyReverbEnvironment(project: project) }
            return try await compiledBinaryLaunch(project: project, info: info, arguments: ["reverb:start"])
        case .laravelDev:
            guard let kind = project.siteKind else { throw ProjectDevProcessError.unavailable("Laravel Dev is available for Rust and Go projects.") }
            if !laravelCLI.isInstalled {
                _ = try await Task.detached { try self.laravelCLI.ensureInstalled() }.value
            }
            let resolution = try await nodeResolution(project: project)
            var devEnvironment = compiledToolchainEnvironment(kind: kind, projectRoot: root)
            let nodeDirectory = URL(fileURLWithPath: resolution.executable).deletingLastPathComponent().path
            devEnvironment["PATH"] = nodeDirectory + ":" + (devEnvironment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            devEnvironment["NODE"] = resolution.executable
            return (laravelCLI.executableURL.path, ["dev"], devEnvironment, "laravel dev")
        }
    }

    private static func findExecutable(named name: String, searchPath: String) -> String? {
        for directory in searchPath.split(separator: ":", omittingEmptySubsequences: false) where !directory.isEmpty {
            let candidate = URL(fileURLWithPath: String(directory), isDirectory: true).appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
        }
        return nil
    }

    func stoppedProjectDevProcess(_ project: Project, command: ProjectDevProcessCommand) -> ProjectDevProcessSnapshot {
        .init(projectName: project.name, projectPath: project.rootPath.string, command: command, commandLine: command.commandLine, workingDirectory: project.rootPath.string, state: .stopped, output: "")
    }

    func stoppedProjectDevProcessSnapshot(_ path: String, name: String, command: ProjectDevProcessCommand) -> ProjectDevProcessSnapshot {
        .init(projectName: name, projectPath: path, command: command, commandLine: command.commandLine, workingDirectory: path, state: .stopped, output: "")
    }

    func stopProjectDevProcesses(projectID: ProjectID, projectPath: String, removeHistory: Bool = false) async throws -> Int {
        let launches = Array(projectDevProcessLaunches)
        for (launchKey, launch) in launches {
            do {
                let session = try await launch.task.value
                projectDevProcesses[ProjectDevProcessKey(projectID: session.projectID, command: session.command)] = session
            } catch {}
            if projectDevProcessLaunches[launchKey]?.id == launch.id { projectDevProcessLaunches.removeValue(forKey: launchKey) }
        }
        var stopped = 0
        let sessions = projectDevProcesses.filter { $0.key.projectID == projectID }
        var failures = [String]()
        for (key, session) in sessions {
            let snapshot = session.snapshot()
            var mayRemoveHistory = removeHistory
            if snapshot.state == .running || session.child.hasLiveOwnedDescendants {
                if session.stop() { stopped += 1 }
                else {
                    mayRemoveHistory = false
                    failures.append("\(session.command.title) could not be stopped and verified.")
                }
            }
            if mayRemoveHistory { projectDevProcesses.removeValue(forKey: key) }
        }
        if !failures.isEmpty { throw ProjectDevProcessError.stopFailed(failures.joined(separator: " ")) }
        return stopped
    }

    func stopAllProjectDevProcesses() async throws -> Int {
        let launches = Array(projectDevProcessLaunches)
        for (launchKey, launch) in launches {
            do {
                let session = try await launch.task.value
                projectDevProcesses[ProjectDevProcessKey(projectID: session.projectID, command: session.command)] = session
            } catch {}
            if projectDevProcessLaunches[launchKey]?.id == launch.id { projectDevProcessLaunches.removeValue(forKey: launchKey) }
        }
        var stopped = 0
        var failures = [String]()
        for session in projectDevProcesses.values {
            let snapshot = session.snapshot()
            if snapshot.state == .running || session.child.hasLiveOwnedDescendants {
                if session.stop() { stopped += 1 }
                else { failures.append("\(session.projectName) · \(session.command.title) could not be stopped and verified.") }
            }
        }
        if !failures.isEmpty { throw ProjectDevProcessError.stopFailed(failures.joined(separator: " ")) }
        return stopped
    }

    func deactivateProject(_ request: ProjectEnvironmentRequest) async throws -> ProjectReconciliationExecutionResult {
        let requestedPath = CanonicalPathService().canonicalize(request.workingDirectory).string
        let requestedID = request.selector.flatMap(UUID.init(uuidString:)).map(ProjectID.init(rawValue:))
        stoppingProjectPaths.insert(requestedPath)
        if let requestedID { stoppingProjectIDs.insert(requestedID) }
        defer {
            stoppingProjectPaths.remove(requestedPath)
            if let requestedID { stoppingProjectIDs.remove(requestedID) }
        }
        let project = try await resolveProject(selector: request.selector, workingDirectory: request.workingDirectory)
        guard project.registrationKind == .linked, let projectID = project.id else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Project reconciliation requires a registered linked project.")
        }
        stoppingProjectPaths.insert(project.rootPath.string)
        stoppingProjectIDs.insert(projectID)
        defer {
            stoppingProjectPaths.remove(project.rootPath.string)
            stoppingProjectIDs.remove(projectID)
        }
        return try await deactivate(project: project)
    }

    func deactivate(project: Project) async throws -> ProjectReconciliationExecutionResult {
        let planner = ProjectReconciliationPlanner()
        let initial = planner.plan(report: try await projectEnvironmentReport(for: project))
        let fresh = try await projectEnvironmentReport(for: project)
        let finalInitial = planner.plan(report: fresh)
        guard let projectID = project.id else {
            return .init(initialPlan: initial, operations: [.init(operationID: "project.down", state: .failed, message: "Project service claims are unavailable.", verified: false)], finalPlan: finalInitial, state: .failed)
        }
        do { _ = try await stopProjectDevProcesses(projectID: projectID, projectPath: project.rootPath.string) }
        catch {
            return .init(initialPlan: initial, operations: [.init(operationID: "project.down.processes", state: .failed, message: "Project commands could not be stopped: \(error.localizedDescription)", verified: false)], finalPlan: finalInitial, state: .failed)
        }
        await compiledSites?.stop(projectID: projectID)
        let summary: ProjectServiceReleaseSummary
        do { summary = try projectServiceBindings.releaseProjectClaims(projectID: projectID) }
        catch { return .init(initialPlan: initial, operations: [.init(operationID: "project.down", state: .failed, message: "Project service claims could not be released: \(error.localizedDescription)", verified: false)], finalPlan: finalInitial, state: .failed) }
        let finalPlan = planner.plan(report: try await projectEnvironmentReport(for: project))
        let state: ProjectReconciliationExecutionState = summary.failed ? (summary.releasedBindingCount > 0 ? .partial : .failed) : .succeeded
        return .init(initialPlan: initial, operations: summary.operations, finalPlan: finalPlan, state: state)
    }

    func activate(project: Project) async throws -> ProjectReconciliationExecutionResult {
        let planner = ProjectReconciliationPlanner()
        let initialReport = try await projectEnvironmentReport(for: project)
        let initialPlan = planner.plan(report: initialReport)
        let freshReport = try await projectEnvironmentReport(for: project)
        let freshPlan = planner.plan(report: freshReport)
        var results = [ProjectReconciliationOperationResult]()
        var startedMailpit = false
        var startedPHP = false
        var selectedPHPVersion: String?
        var serviceClaimsReconciled = freshReport.projectSpec?.version != 2

        if let projectID = project.id, let spec = freshReport.projectSpec, spec.version == 2,
           projectServiceBindings.isAvailable {
            do {
                try projectServiceBindings.prepareActivation(projectID: projectID, desired: spec.services, observations: freshReport.serviceBindings ?? [])
                serviceClaimsReconciled = true
            } catch {
                results.append(.init(operationID: "service.claims.reconcile", state: .failed, message: "Desired service claims were not reconciled; retired ownership was retained where stop could not be verified: \(error.localizedDescription)", verified: false))
            }
        }

        for operation in freshPlan.operations {
            guard operation.disposition != .satisfied else {
                results.append(.init(operationID: operation.id, state: .satisfied, message: "Already satisfied; no mutation performed.", verified: true))
                continue
            }
            guard operation.disposition == .actionable || operation.disposition == .pending else {
                results.append(.init(operationID: operation.id, state: .blocked, message: operation.reason ?? "Operation is not executable in M8 Slice 1.", verified: false))
                continue
            }
            guard let current = freshPlan.operations.first(where: { $0.id == operation.id }), current.disposition == .actionable || current.disposition == .pending else {
                results.append(.init(operationID: operation.id, state: .skipped, message: "The plan became stale before execution; no mutation performed.", verified: false))
                continue
            }
            switch operation.id {
            case "mailpit.start":
                guard let mailpit else {
                    results.append(.init(operationID: operation.id, state: .failed, message: "Mailpit module is unavailable.", verified: false)); continue
                }
                do {
                    _ = try mailpit.start()
                    startedMailpit = true
                    results.append(.init(operationID: operation.id, state: .succeeded, message: "Mailpit start requested; final health verification follows.", verified: false))
                } catch {
                    results.append(.init(operationID: operation.id, state: .failed, message: "Mailpit start failed; actual state was re-observed.", verified: false))
                }
            case "php.fpm.start":
                guard let php, let version = selectedPHPVersion ?? freshReport.observed.php.resolvedVersion else {
                    results.append(.init(operationID: operation.id, state: .failed, message: "The desired PHP runtime is unavailable at execution time.", verified: false)); continue
                }
                do {
                    _ = try php.start(requestedVersion: version)
                    startedPHP = true
                    results.append(.init(operationID: operation.id, state: .succeeded, message: "PHP-FPM start requested; final socket and readiness verification follows.", verified: false))
                } catch {
                    results.append(.init(operationID: operation.id, state: .failed, message: "PHP-FPM start failed; actual state was re-observed.", verified: false))
                }
            case "route.create":
                let routeReport = try await projectEnvironmentReport(for: project)
                guard let projectID = project.id, let repository = routeRepository,
                      routeReport.projectSpec == freshReport.projectSpec,
                      let spec = routeReport.projectSpec, spec.version == 2,
                      let web = spec.web, web.createRoute,
                      let host = web.host, let declaredRoot = web.documentRoot, let secure = web.secure,
                      let socket = routeReport.observed.php.fpmSocket,
                      routeReport.observed.php.fpmHealth == "healthy",
                      let absoluteRoot = adoptionDocumentRoot(declaredRoot, projectRoot: project.rootPath.string) else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: "Route creation requires complete explicit web intent, a healthy selected PHP-FPM socket, and a document root within the project.", verified: false)); continue
                }
                guard (try? ProjectWebRequirement(host: host, documentRoot: declaredRoot, secure: secure)) != nil,
                      (try? Route(hostname: host, target: .fastCGI(socketPath: socket, documentRoot: absoluteRoot), tls: secure ? .local : .disabled).validated()) != nil else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: "The declared host or FastCGI route intent is invalid.", verified: false)); continue
                }
                let normalizedHost = host.lowercased()
                let persisted = try repository.all()
                let retryIntent = persisted.first { intent in
                    intent.projectID == projectID.rawValue && intent.projectPath == project.rootPath.string &&
                    intent.route.hostname.lowercased() == normalizedHost && intent.route.target == .fastCGI(socketPath: socket, documentRoot: absoluteRoot) &&
                    intent.route.tls == (secure ? .local : .disabled)
                }
                let retryIsReviewed = retryIntent.map { intent in
                    routeReport.routeTargets.count == 1 && routeReport.routeTargets[0].routeID == intent.route.id &&
                    routeReport.routeTargets[0].providerAgreement == .missing && routeReport.routeTargets[0].associationAuthority == .allowed
                } ?? false
                guard (!routeReport.observed.route.intentExists && routeReport.routeTargets.isEmpty) || retryIsReviewed else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: "An existing route does not match the same reviewed, durably owned project intent; no route was changed.", verified: false)); continue
                }
                let proxies = try localProxyRepository?.list() ?? []
                let observed = try? await router.observedRoutes()
                let retryObservationMatches: (Route) -> Bool = { liveRoute in
                    guard let retryIntent, liveRoute.hostname.lowercased() == normalizedHost,
                          liveRoute.tls == retryIntent.route.tls else { return false }
                    guard case .fastCGI(let expectedSocket, let expectedRoot) = retryIntent.route.target,
                          case .fastCGI(let liveSocket, let liveRoot) = liveRoute.target else { return false }
                    return liveSocket == expectedSocket && liveRoot == expectedRoot
                }
                guard routeIntents.values.allSatisfy({ $0.route.id == retryIntent?.route.id || $0.route.hostname.lowercased() != normalizedHost }),
                      proxies.allSatisfy({ $0.route.hostname.lowercased() != normalizedHost }),
                      observed?.allSatisfy({ $0.hostname.lowercased() != normalizedHost || retryObservationMatches($0) }) == true,
                      let latestProject = try await registry.linkedProject(id: projectID),
                      latestProject.rootPath == project.rootPath,
                      try repository.all().allSatisfy({ $0.route.hostname.lowercased() != normalizedHost || $0.route.id == retryIntent?.route.id }) else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: "The requested host now has a route, proxy claim, or unavailable live-route evidence; no route was changed.", verified: false)); continue
                }
                do {
                    let dnsStatus: DNSStatus
                    if let readiness = projectReadinessTestOverride { dnsStatus = readiness.dns } else { dnsStatus = await dns.status() }
                    let routerStatus = await router.status()
                    let tlsStatus = secure ? await tls.status() : nil
                    let portsStatus: StandardPortsStatus
                    if let readiness = projectReadinessTestOverride { portsStatus = readiness.ports } else { portsStatus = await ports.status() }
                    guard normalizedHost.hasSuffix(".test"), dnsStatus.health == "healthy",
                          portsStatus.state == .healthy,
                          routerStatus.state == .running, routerStatus.health == .healthy else {
                        results.append(.init(operationID: operation.id, state: .blocked, message: "Local project routes require the .test host namespace, healthy DNS, healthy standard ports, and a healthy router. No route was changed.", verified: false)); continue
                    }
                    if secure && (tlsStatus?.state != .trusted || tlsStatus?.trustObserved != true) {
                        results.append(.init(operationID: operation.id, state: .blocked, message: "Local HTTPS requires an existing trusted Local CA. No route was changed.", verified: false)); continue
                    }
                }
                let latestProxies = try localProxyRepository?.list() ?? []
                let latestLiveRoutes = try await router.observedRoutes()
                let latestPersistedRoutes = try repository.all()
                guard routeIntents.values.allSatisfy({ $0.route.id == retryIntent?.route.id || $0.route.hostname.lowercased() != normalizedHost }),
                      latestProxies.allSatisfy({ $0.route.hostname.lowercased() != normalizedHost }),
                      latestLiveRoutes.allSatisfy({ $0.hostname.lowercased() != normalizedHost || retryObservationMatches($0) }),
                      latestPersistedRoutes.allSatisfy({ $0.route.hostname.lowercased() != normalizedHost || $0.route.id == retryIntent?.route.id }),
                      let latestProject = try await registry.linkedProject(id: projectID), latestProject.rootPath == project.rootPath else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: "Route ownership, host availability, or linked-project evidence changed before mutation; no route was changed.", verified: false)); continue
                }
                let route = retryIntent?.route ?? Route(hostname: normalizedHost, target: .fastCGI(socketPath: socket, documentRoot: absoluteRoot), tls: secure ? .local : .disabled)
                let intent = RouteIntent(route: route, projectID: projectID.rawValue, projectPath: project.rootPath.string)
                do {
                    if retryIntent == nil { try repository.createIfHostnameAvailable(intent) }
                    routeIntents[route.id] = intent
                    guard (await router.status()).state == .running else { throw RouterError.notRunning }
                    try await router.reconcile(routes: routeIntents.values.map(\.route))
                    let live = try await router.observedRoutes()
                    guard live.contains(where: { observed in
                        guard case .fastCGI(let observedSocket, let observedRoot) = observed.target,
                              case .fastCGI(let expectedSocket, let expectedRoot) = route.target else { return false }
                        return observed.hostname.lowercased() == route.hostname.lowercased() && observedSocket == expectedSocket && observedRoot == expectedRoot && observed.tls == route.tls
                    }), (await router.status()).health == .healthy else { throw RouterError.notRunning }
                    results.append(.init(operationID: operation.id, state: .succeeded, message: "The exact project route was saved and observed live.", verified: true))
                } catch {
                    results.append(.init(operationID: operation.id, state: .failed, message: "The project route intent is retained with durable ownership, but Caddy reconciliation is pending: \(error.localizedDescription)", verified: false))
                }
            case "requirement.php.select":
                let eligibleVersions = php?.packageObservations().filter { $0.eligibility == .eligible && $0.package != nil }.compactMap(\.version) ?? []
                guard let projectID = project.id, let php, let requirement = freshReport.projectSpec?.php,
                      let selected = requirement.resolveInstalledVersion(from: eligibleVersions) else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: "No eligible installed PHP package matches the declared requirement.", verified: false)); continue
                }
                do {
                    try await registry.setPHPOverride(selected, for: projectID)
                    selectedPHPVersion = selected
                    _ = try php.start(requestedVersion: selected)
                    startedPHP = true
                    results.append(.init(operationID: operation.id, state: .succeeded, message: "PHP \(selected) matching the declared requirement was selected and started for this project.", verified: false))
                } catch {
                    results.append(.init(operationID: operation.id, state: .failed, message: "The exact PHP version could not be selected: \(error.localizedDescription)", verified: false))
                }
            case let id where id.hasPrefix("route.php-target.update."):
                continue
            case "requirement.node":
                guard let projectID = project.id, let selectedVersion = freshReport.nodeRequirementVersion, let version = try? NodeVersion(selectedVersion), freshReport.nodeRequirementState == "available" else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: operation.reason ?? "The exact Node runtime is unavailable.", verified: false)); continue
                }
                do {
                    try await registry.setNodeOverride(version, for: projectID)
                    results.append(.init(operationID: operation.id, state: .succeeded, message: "The exact installed Node runtime was selected for this project.", verified: false))
                } catch {
                    results.append(.init(operationID: operation.id, state: .failed, message: "The exact Node runtime could not be selected: \(error.localizedDescription)", verified: false))
                }
            case "route.project-association.attach":
                guard let projectID = project.id, let routeRepository else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: "A unique safely associable durable route could not be verified.", verified: false)); continue
                }
                if let persisted = try? routeRepository.all() { routeIntents = Dictionary(uniqueKeysWithValues: persisted.map { ($0.route.id, $0) }) }
                let currentRouteReport = try await projectEnvironmentReport(for: project)
                let persistedRoutes = try routeRepository.all()
                let candidates = routeIntents.values.filter { $0.route.hostname == currentRouteReport.observed.route.hostname && $0.projectID == nil }
                let persistedHostRoutes = persistedRoutes.filter { $0.route.hostname == currentRouteReport.observed.route.hostname }
                guard candidates.count == 1, let intent = candidates.first,
                      persistedHostRoutes.count == 1,
                      currentRouteReport.observed.route.associationState == .safelyAssociable,
                      currentRouteReport.observed.route.intentExists,
                      currentRouteReport.observed.route.hostname == intent.route.hostname,
                      currentRouteReport.observed.route.documentRoot == routeDocumentRoot(intent.route),
                      currentRouteReport.observed.route.target == routeTargetDescription(intent.route.target),
                      currentRouteReport.observed.route.tls == intent.route.tls,
                      persistedHostRoutes.first == intent,
                      try localProxyRepository?.list().contains(where: { $0.routeID == intent.route.id }) != true else {
                    results.append(.init(operationID: operation.id, state: .blocked, message: "The reviewed route is ambiguous, already owned, or belongs to a local proxy.", verified: false)); continue
                }
                do {
                    try routeRepository.associateMetadata(id: intent.route.id, projectID: projectID.rawValue, projectPath: project.rootPath.string)
                    routeIntents[intent.route.id] = RouteIntent(route: intent.route, projectID: projectID.rawValue, projectPath: project.rootPath.string)
                    results.append(.init(operationID: operation.id, state: .succeeded, message: "The unique reviewed route was durably associated with this project.", verified: true))
                } catch {
                    results.append(.init(operationID: operation.id, state: .failed, message: "The durable route association failed: \(error.localizedDescription)", verified: false))
                }
            case let id where id.hasPrefix("service."):
                guard serviceClaimsReconciled else {
                    results.append(.init(operationID: id, state: .blocked, message: "Service claims were not reconciled after lifecycle preflight.", verified: false)); continue
                }
                guard let projectID = project.id, let binding = freshReport.projectSpec?.services.first(where: { "service.\($0.alias.value)" == id }) else {
                    results.append(.init(operationID: id, state: .blocked, message: operation.reason ?? "This exact service operation is unsupported.", verified: false)); continue
                }
                let instanceID = ServiceInstanceID(kind: binding.kind, name: binding.instance)
                guard let observation = freshReport.serviceBindings?.first(where: { $0.binding.alias == binding.alias }),
                      let record = try projectServiceBindings.record(for: instanceID),
                      let current = freshReport.serviceBindings?.first(where: { $0.binding.alias == binding.alias }), current.binding == binding,
                      current == observation else {
                    results.append(.init(operationID: id, state: .blocked, message: "The exact \(binding.kind.rawValue) catalog observation did not verify before mutation.", verified: false)); continue
                }
                do {
                    try projectServiceBindings.activate(binding, projectID: projectID, record: record, action: operation.action, expected: observation)
                    results.append(.init(operationID: id, state: .succeeded, message: "Exact \(binding.kind.rawValue) instance is claimed and healthy.", verified: true))
                } catch {
                    results.append(.init(operationID: id, state: .failed, message: "\(binding.kind.rawValue) activation failed: \(error.localizedDescription). The project claim was retained for retry.", verified: false))
                }
            default:
                results.append(.init(operationID: operation.id, state: .skipped, message: "This operation is not executable in M9.", verified: false))
            }
        }

        var finalPlan = planner.plan(report: try await projectEnvironmentReport(for: project))
        if startedMailpit, let resultIndex = results.firstIndex(where: { $0.operationID == "mailpit.start" }) {
            let healthy = finalPlan.operations.first(where: { $0.id == "mailpit.start" })?.disposition == .satisfied
            results[resultIndex] = .init(operationID: "mailpit.start", state: healthy ? .succeeded : .failed, message: healthy ? "Mailpit is healthy after activation." : "Mailpit did not verify healthy after activation.", verified: healthy)
        }
        if startedPHP, let resultIndex = results.firstIndex(where: { $0.operationID == "php.fpm.start" }) {
            let healthy = finalPlan.operations.first(where: { $0.id == "php.fpm.start" })?.disposition == .satisfied
            results[resultIndex] = .init(operationID: "php.fpm.start", state: healthy ? .succeeded : .failed, message: healthy ? "PHP-FPM is healthy after activation." : "PHP-FPM did not verify healthy after activation.", verified: healthy)
        }
        for operation in finalPlan.operations where operation.id.hasPrefix("route.php-target.update.") && (operation.disposition == .actionable || operation.disposition == .pending) {
            guard let routeID = UUID(uuidString: String(operation.id.dropFirst("route.php-target.update.".count))), let projectID = project.id else { continue }
            guard let observation = (try await projectEnvironmentReport(for: project)).routeTargets.first(where: { $0.routeID == RouteID(rawValue: routeID) }) else { continue }
            do {
                let result = try await updatePHPTarget(projectID: projectID, routeID: RouteID(rawValue: routeID), expectedCurrentSocket: observation.persistedSocket)
                let state: ProjectReconciliationOperationResultState = result.state == .pending ? .pending : result.state == .satisfied ? .satisfied : .succeeded
                results.append(.init(operationID: operation.id, state: state, message: result.state == .pending ? "Desired route target is persisted; Caddy provider application is pending." : result.state == .satisfied ? "Route target already satisfied; no mutation performed." : "FastCGI route target converged.", verified: result.state != .pending))
            } catch {
                results.append(.init(operationID: operation.id, state: .failed, message: "Route target convergence failed: \(error)", verified: false))
            }
        }
        finalPlan = planner.plan(report: try await projectEnvironmentReport(for: project))
        for index in results.indices where results[index].state == .blocked {
            let operationID = results[index].operationID
            guard operationID.hasPrefix("requirement.web.") || operationID.hasPrefix("route.php-target.update."),
                  finalPlan.operations.first(where: { $0.id == operationID })?.disposition == .satisfied else { continue }
            results[index] = .init(operationID: operationID, state: .satisfied, message: "Final observation proves this route requirement is satisfied.", verified: true)
        }
        let state: ProjectReconciliationExecutionState
        if finalPlan.state == .satisfied && results.allSatisfy({ $0.state == .satisfied || $0.state == .succeeded }) {
            state = .succeeded
        } else if results.contains(where: { $0.state == .succeeded }) {
            state = .partial
        } else if results.contains(where: { $0.state == .failed }) {
            state = .failed
        } else {
            state = .blocked
        }
        return .init(initialPlan: initialPlan, operations: results, finalPlan: finalPlan, state: state)
    }
}
