import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    public func reconcilePersistedRoutesOnStartup() async throws {
        let pruneIssues = await pruneRoutesForGoneProjects()
        if !pruneIssues.isEmpty {
            logger.warning("Startup route pruning reported: \(pruneIssues.joined(separator: "; "), privacy: .public)")
        }
        let socketIssues = await reresolvePHPSockets()
        if !socketIssues.isEmpty {
            logger.warning("Startup PHP socket re-resolution reported: \(socketIssues.joined(separator: "; "), privacy: .public)")
        }
        if (await router.status()).state == .running {
            try await router.reconcile(routes: servedRoutes)
        }
        _ = try await completeProxyDeletionsIfConverged()
        let summary = try await reconcileParkedProjectRoutes()
        if !summary.conflicts.isEmpty || !summary.issues.isEmpty {
            logger.warning("Startup park route reconciliation reported conflicts/issues: \((summary.conflicts + summary.issues).joined(separator: "; "), privacy: .public)")
        }
        startParkedProjectRouteMonitoring()
    }

    var servedRoutes: [Route] {
        routeIntents.values.filter { !routesExcludedForMissingFolders.contains($0.route.id) }.map(\.route)
    }

    func refreshMissingFolderRouteServing(for project: Project) async {
        let paths = CanonicalPathService()
        let projectID = project.id?.rawValue
        let ids = routeIntents.values.filter { intent in
            (projectID != nil && intent.projectID == projectID)
                || intent.projectPath.map { paths.canonicalize($0).string == project.rootPath.string } == true
        }.map(\.route.id)
        guard !ids.isEmpty else { return }
        let shouldExclude = project.availability != .available
        var changed = false
        for id in ids {
            if shouldExclude, !routesExcludedForMissingFolders.contains(id) {
                routesExcludedForMissingFolders.insert(id); changed = true
            }
            if !shouldExclude, routesExcludedForMissingFolders.contains(id) {
                routesExcludedForMissingFolders.remove(id); changed = true
            }
        }
        if changed, (await router.status()).state == .running {
            try? await router.reconcile(routes: servedRoutes)
        }
    }

    func pruneRoutesForGoneProjects() async -> [String] {
        guard let routeRepository else { return [] }
        let linked = (try? await registry.linkedProjects()) ?? []
        let parked = (try? await registry.parkedPaths()) ?? []
        let parkOwnedIDs = Set(((try? routeRepository.parkRouteOwnerships()) ?? []).map(\.routeID))
        let paths = CanonicalPathService()
        let linkedByID = Dictionary(uniqueKeysWithValues: linked.compactMap { project in project.id.map { ($0.rawValue, project) } })
        let linkedByPath = Dictionary(uniqueKeysWithValues: linked.map { ($0.rootPath.string, $0) })
        routesExcludedForMissingFolders.removeAll()
        var issues = [String]()
        for intent in routeIntents.values.sorted(by: { $0.route.hostname < $1.route.hostname }) {
            let linkedProject = intent.projectID.flatMap { linkedByID[$0] }
                ?? intent.projectPath.flatMap { linkedByPath[paths.canonicalize($0).string] }
            if let linkedProject {
                if linkedProject.availability != .available {
                    routesExcludedForMissingFolders.insert(intent.route.id)
                    issues.append("Excluded route \(intent.route.hostname) while its project folder is unavailable")
                }
                continue
            }
            if parkOwnedIDs.contains(intent.route.id) { continue }
            let drop: Bool
            if intent.projectID != nil {
                drop = true
            } else if let projectPath = intent.projectPath {
                let canonical = paths.canonicalize(projectPath)
                if paths.availability(of: canonical) != .available {
                    drop = true
                } else if parked.contains(where: { canonical.string == $0.rootPath.string || canonical.string.hasPrefix($0.rootPath.string.hasSuffix("/") ? $0.rootPath.string : $0.rootPath.string + "/") }) {
                    drop = false
                } else {
                    drop = true
                }
            } else {
                drop = false
            }
            guard drop else { continue }
            do {
                try routeRepository.remove(id: intent.route.id)
                routeIntents.removeValue(forKey: intent.route.id)
                if let proxies = localProxyRepository, let record = (try? proxies.list())?.first(where: { $0.routeID == intent.route.id }) {
                    try? proxies.markDeleting(routeID: intent.route.id, expectedRoute: record.route)
                    try? proxies.removeRecord(routeID: intent.route.id, expectedRoute: record.route)
                }
                issues.append("Dropped route \(intent.route.hostname) for a gone project")
            } catch {
                issues.append("\(intent.route.hostname): could not drop route for a gone project: \(error.localizedDescription)")
            }
        }
        return issues
    }

    func removeRoutes(forProjectID projectID: UUID, projectPath: String) async throws {
        guard let routeRepository else { return }
        let paths = CanonicalPathService()
        let canonicalPath = paths.canonicalize(projectPath).string
        let parked = (try? await registry.parkedPaths()) ?? []
        let underParkedRoot = parked.contains { root in
            let rootPath = root.rootPath.string
            return canonicalPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/")
        }
        let parkOwnedIDs: Set<RouteID> = underParkedRoot ? Set(((try? routeRepository.parkRouteOwnerships()) ?? []).filter { $0.childPath == canonicalPath }.map(\.routeID)) : []
        if underParkedRoot {
            try routeRepository.disassociateProject(projectID: projectID)
            for (routeID, intent) in Array(routeIntents) where intent.projectID == projectID && parkOwnedIDs.contains(routeID) {
                routeIntents[routeID] = RouteIntent(route: intent.route, projectPath: intent.projectPath)
                routesExcludedForMissingFolders.remove(routeID)
            }
        }
        let ids = routeIntents.values.filter { intent in
            !parkOwnedIDs.contains(intent.route.id)
                && (intent.projectID == projectID
                    || intent.projectPath.map { paths.canonicalize($0).string == canonicalPath } == true)
        }.map(\.route.id)
        for id in ids {
            try routeRepository.remove(id: id)
            routeIntents.removeValue(forKey: id)
            routesExcludedForMissingFolders.remove(id)
            if let proxies = localProxyRepository, let record = (try? proxies.list())?.first(where: { $0.routeID == id }) {
                try? proxies.markDeleting(routeID: id, expectedRoute: record.route)
                try? proxies.removeRecord(routeID: id, expectedRoute: record.route)
            }
        }
        if !ids.isEmpty, (await router.status()).state == .running {
            try await router.reconcile(routes: servedRoutes)
        }
    }

    public func reconcileParkedProjectRoutes() async throws -> ParkRouteReconciliationSummary {
        guard let routeRepository else {
            return .init(issues: ["Route persistence is unavailable; parked paths were not reconciled."])
        }
        let parkedPaths = try await registry.parkedPaths()
        let parkedByPath = Dictionary(uniqueKeysWithValues: parkedPaths.map { ($0.rootPath.string, $0) })
        let discovery = ProjectDiscovery()
        let linkedAndDiscovered = try await registry.projectsList()
        var candidates = [ParkedProjectCandidate]()
        var completeParents = Set<String>()
        var recognizedPathsByParent = [String: Set<String>]()
        var issues = [String]()

        for parked in parkedPaths {
            do {
                let discovered = try discovery.discoverDirectChildren(under: parked)
                completeParents.insert(parked.rootPath.string)
                var childPaths = Set<String>()
                for detected in discovered {
                    let project = linkedAndDiscovered.first(where: { $0.rootPath == detected.rootPath }) ?? detected
                    let framework = ProjectFrameworkDetector().inspect(root: URL(fileURLWithPath: project.rootPath.string, isDirectory: true))
                    childPaths.insert(project.rootPath.string)
                    candidates.append(.init(parentPath: parked.rootPath.string, project: project, framework: framework))
                }
                recognizedPathsByParent[parked.rootPath.string] = childPaths
            } catch {

                issues.append("Could not completely scan \(parked.rootPath.string); its park-owned routes were left unchanged: \(error)")
                logger.error("Parked project scan failed for \(parked.rootPath.string, privacy: .public): \(String(describing: error), privacy: .public)")
            }
        }

        let ownerships = try routeRepository.parkRouteOwnerships()
        var staleOwnerships = [ParkRouteOwnership]()
        for ownership in ownerships {
            let parentIsParked = parkedByPath[ownership.parentPath] != nil
            if parentIsParked && !completeParents.contains(ownership.parentPath) { continue }
            let childStillRecognized = recognizedPathsByParent[ownership.parentPath]?.contains(ownership.childPath) == true
            if !parentIsParked || !childStillRecognized {
                staleOwnerships.append(ownership)
            }
        }

        let currentRoutes = routeIntents.values.sorted { $0.route.hostname < $1.route.hostname }
        let staleIDs = Set(staleOwnerships.map(\.routeID))
        let parkOwnedRouteIDs = Set(ownerships.filter { !staleIDs.contains($0.routeID) }.map(\.routeID))
        var ownershipByChild = Dictionary(grouping: ownerships, by: { "\($0.parentPath)\u{0}\($0.childPath)" })
        var additions = [RouteIntent]()
        var addedHosts = [String]()
        var conflicts = [String]()
        let candidateGroups = Dictionary(grouping: candidates, by: { $0.hostname.lowercased() })

        func documentRoot(of route: Route) -> String? {
            switch route.target {
            case .fastCGI(_, let root), .staticFiles(let root): return URL(fileURLWithPath: root).standardizedFileURL.resolvingSymlinksInPath().path
            case .http: return nil
            }
        }
        func upgradeParkRouteTLS(_ intent: RouteIntent) {
            let desiredTLS: TLSMode = secureSitesByDefault ? .local : .disabled
            guard intent.route.tls != desiredTLS else { return }
            let upgraded = RouteIntent(route: Route(id: intent.route.id, hostname: intent.route.hostname, target: intent.route.target, tls: desiredTLS), projectID: intent.projectID, projectPath: intent.projectPath)
            do {
                try routeRepository.upsert(upgraded)
                routeIntents[upgraded.route.id] = upgraded
            } catch {
                issues.append("Could not apply the Secure with HTTPS setting to \(intent.route.hostname): \(error)")
            }
        }

        func routesForChild(_ candidate: ParkedProjectCandidate) -> [RouteIntent] {
            return currentRoutes.filter { intent in
                if let id = candidate.project.id?.rawValue, intent.projectID == id { return true }
                if let path = intent.projectPath,
                   URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath().path == candidate.childPath { return true }

                return false
            }
        }

        for (hostKey, group) in candidateGroups.sorted(by: { $0.key < $1.key }) {
            let currentOwners = group.compactMap { candidate in
                ownershipByChild["\(candidate.parentPath)\u{0}\(candidate.childPath)"]?.first
            }.filter { !staleIDs.contains($0.routeID) && routeIntents[$0.routeID] != nil }
            let explicitRoutes = group.flatMap(routesForChild)
            let hasExistingHost = currentRoutes.contains { $0.route.hostname.lowercased() == hostKey && !staleIDs.contains($0.route.id) }
            let existingClaim = !currentOwners.isEmpty || !explicitRoutes.isEmpty || hasExistingHost

            if group.count > 1 && !existingClaim {
                let locations = group.map { $0.childPath }.sorted().joined(separator: ", ")
                conflicts.append("\(hostKey) is requested by multiple parked children (\(locations)); all new claims were skipped.")
                continue
            }

            for candidate in group {
                let key = "\(candidate.parentPath)\u{0}\(candidate.childPath)"
                let childOwners = ownershipByChild[key] ?? []
                if let owner = childOwners.first(where: { !staleIDs.contains($0.routeID) }), let intent = routeIntents[owner.routeID] {
                    upgradeParkRouteTLS(intent)
                    continue
                }
                if !routesForChild(candidate).isEmpty {
                    for intent in routesForChild(candidate) where parkOwnedRouteIDs.contains(intent.route.id) {
                        upgradeParkRouteTLS(intent)
                    }
                    continue
                }
                if group.count == 1,
                   let relativeRoot = candidate.framework.suggestedDocumentRoot,
                   let existingForHost = currentRoutes.first(where: { $0.route.hostname.caseInsensitiveCompare(candidate.hostname) == .orderedSame }),
                   let existingRoot = documentRoot(of: existingForHost.route) {
                    let expectedRoot = URL(fileURLWithPath: candidate.childPath)
                        .appendingPathComponent(relativeRoot)
                        .standardizedFileURL.resolvingSymlinksInPath().path

                    if existingRoot == expectedRoot { continue }
                }
                if group.count > 1 {
                    conflicts.append("\(candidate.hostname) for \(candidate.childPath) conflicts with another parked child; skipped.")
                    continue
                }
                if let routeConflict = currentRoutes.first(where: { $0.route.hostname.caseInsensitiveCompare(candidate.hostname) == .orderedSame && !staleIDs.contains($0.route.id) }) {
                    let ownerPath = routeConflict.projectPath ?? documentRoot(of: routeConflict.route) ?? "an existing route"
                    conflicts.append("\(candidate.hostname) for \(candidate.childPath) is already routed to \(ownerPath); skipped without changing that route.")
                    continue
                }
                guard let relativeRoot = candidate.framework.suggestedDocumentRoot else {
                    issues.append("\(candidate.childPath) is recognized as \(candidate.framework.framework), but has no supported document-root plan; no route was created.")
                    continue
                }
                let documentRoot = URL(fileURLWithPath: candidate.childPath).appendingPathComponent(relativeRoot).standardizedFileURL.path
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: documentRoot, isDirectory: &isDirectory), isDirectory.boolValue else {
                    issues.append("The planned document root for \(candidate.childPath) is unavailable (\(documentRoot)); no route was created.")
                    continue
                }
                let frameworkName = candidate.framework.framework.lowercased()
                let target: RouteTarget
                if candidate.framework.composerPHPRequirement != nil || frameworkName.contains("php") || frameworkName.contains("laravel") || frameworkName.contains("wordpress") {
                    let report = try await projectEnvironmentReport(for: candidate.project)
                    guard report.observed.php.fpmHealth == "healthy", let socket = report.observed.php.fpmSocket else {
                        issues.append("PHP for \(candidate.childPath) is not healthy/available; no route was created.")
                        continue
                    }
                    target = .fastCGI(socketPath: socket, documentRoot: documentRoot)
                } else {
                    target = .staticFiles(documentRoot: documentRoot)
                }
                let validated: Route
                do { validated = try Route(hostname: candidate.hostname, target: target, tls: secureSitesByDefault ? .local : .disabled).validated() }
                catch {
                    conflicts.append("\(candidate.hostname) is not a valid host for \(candidate.childPath); skipped: \(error)")
                    continue
                }
                let intent = RouteIntent(route: validated, projectID: nil, projectPath: candidate.childPath)
                additions.append(intent)
                addedHosts.append(validated.hostname)
            }
        }

        for intent in additions {
            guard let candidate = candidates.first(where: { $0.hostname.caseInsensitiveCompare(intent.route.hostname) == .orderedSame && routesForChild($0).isEmpty }) else { continue }
            do {
                try routeRepository.insertParkOwnedRoute(intent, parentPath: candidate.parentPath, childPath: candidate.childPath)
                routeIntents[intent.route.id] = intent
                ownershipByChild["\(candidate.parentPath)\u{0}\(candidate.childPath)"] = [.init(routeID: intent.route.id, parentPath: candidate.parentPath, childPath: candidate.childPath)]
            } catch {
                issues.append("Could not persist park ownership for \(intent.route.hostname): \(error)")
                addedHosts.removeAll(where: { $0 == intent.route.hostname })
            }
        }

        let removableOwnerships = staleOwnerships.filter { ownership in
            guard let current = routeIntents[ownership.routeID] else { return true }
            return current.projectID == nil && current.projectPath.map({ URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }) == Optional(ownership.childPath)
        }
        let desiredRoutes = routeIntents.values.filter { !routesExcludedForMissingFolders.contains($0.route.id) && !Set(removableOwnerships.map(\.routeID)).contains($0.route.id) }.map(\.route)
        var providerReady = false
        let routerStatus = await router.status()
        if routerStatus.state == .running, routerStatus.health == .healthy {
            do {
                let observed = try await router.observedRoutes()
                if observed.sorted(by: { $0.hostname < $1.hostname }) != desiredRoutes.sorted(by: { $0.hostname < $1.hostname }) {
                    try await router.reconcile(routes: desiredRoutes)
                }
                providerReady = true
            } catch {
                issues.append("Park routes are saved, but routing could not apply the current plan: \(error)")
            }
        } else {

            providerReady = true
            if !additions.isEmpty || !removableOwnerships.isEmpty {
                issues.append("Routing is not healthy; parked route changes are saved for the next router start.")
            }
        }

        var removedHosts = [String]()
        if providerReady, !staleOwnerships.isEmpty {
            do {
                let removed = try routeRepository.removeParkOwnedRoutes(staleOwnerships)
                for intent in removed {
                    routeIntents.removeValue(forKey: intent.route.id)
                    removedHosts.append(intent.route.hostname)
                }
            } catch {
                issues.append("The provider applied stale-route removals but ownership cleanup did not persist; Core will retry: \(error)")
            }
        }
        return .init(added: addedHosts.sorted(), removed: removedHosts.sorted(), conflicts: conflicts.sorted(), issues: issues.sorted())
    }

    public func startParkedProjectRouteMonitoring(intervalSeconds: UInt64 = 5) {
        guard parkRouteMonitorTask == nil else { return }
        parkRouteMonitorTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: intervalSeconds * 1_000_000_000) }
                catch { break }
                guard let self else { break }
                do {
                    let summary = try await self.reconcileParkedProjectRoutes()
                    if !summary.conflicts.isEmpty || !summary.issues.isEmpty {
                        self.logger.warning("Park route reconciliation reported conflicts/issues: \((summary.conflicts + summary.issues).joined(separator: "; "), privacy: .public)")
                    }
                } catch {
                    self.logger.error("Park route reconciliation failed without deleting existing routes: \(String(describing: error), privacy: .public)")
                }
            }
        }
    }

    func removeParkOwnedRoutes(parentPath: String) async throws -> ParkRouteReconciliationSummary {
        guard let routeRepository else { return .init(issues: ["Route persistence is unavailable; no park routes were removed."]) }
        let ownerships = try routeRepository.parkRouteOwnerships().filter { $0.parentPath == parentPath }
        let removable = ownerships.filter { ownership in
            guard let intent = routeIntents[ownership.routeID] else { return true }
            return intent.projectID == nil && intent.projectPath.map({ URL(fileURLWithPath: $0).standardizedFileURL.resolvingSymlinksInPath().path }) == Optional(ownership.childPath)
        }
        let preserved = ownerships.filter { !removable.contains($0) }
        let removeIDs = Set(removable.map(\.routeID))
        let desiredRoutes = routeIntents.values.filter { !routesExcludedForMissingFolders.contains($0.route.id) && !removeIDs.contains($0.route.id) }.map(\.route)
        let status = await router.status()
        if status.state == .running {
            guard status.health == .healthy else { throw IPCErrorPayload(code: .invalidRequest, message: "Unpark was not completed because routing is unhealthy; the parent remains parked and its routes are unchanged.") }
            do { try await router.reconcile(routes: desiredRoutes) }
            catch { throw IPCErrorPayload(code: .invalidRequest, message: "Unpark was not completed because owned routes could not be removed: \(error). The parent remains parked.") }
        }

        for ownership in preserved { try routeRepository.removeParkOwnership(routeID: ownership.routeID) }
        let removed = try routeRepository.removeParkOwnedRoutes(removable)
        for intent in removed { routeIntents.removeValue(forKey: intent.route.id) }
        return .init(removed: removed.map(\.route.hostname).sorted())
    }

    func refreshParkRouteMonitor() async {
        parkRouteMonitorTask?.cancel()
        parkRouteMonitorTask = nil
        startParkedProjectRouteMonitoring()
    }
}
