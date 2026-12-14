import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    func createLocalProxy(hostname: String, upstreamURL: String) async throws -> LocalProxyMutationResult {
        guard let localProxyRepository, let routeRepository else { throw LocalProxyError.persistence("Local proxy persistence is unavailable.") }
        let configuration = try LocalProxyConfiguration(hostname: hostname, upstreamURL: upstreamURL)
        guard let upstreamHost = configuration.upstreamURL.host?.trimmingCharacters(in: CharacterSet(charactersIn: "[]")),
              let port = configuration.upstreamURL.port else { throw LocalProxyError.invalidUpstreamURL("The upstream URL is missing its normalized host or port.") }
        let target = RouteTarget.http(host: upstreamHost.lowercased(), port: port)
        var ownerships = try localProxyRepository.list()
        if let existing = routeIntents.values.first(where: { $0.route.hostname == configuration.hostname }) {
            guard let owned = ownerships.first(where: { $0.routeID == existing.route.id }), owned.route == existing.route,
                  existing.projectID == nil, existing.projectPath == nil,
                  existing.route.target == target else {
                throw IPCErrorPayload(code: .invalidRequest, message: "Hostname \(configuration.hostname) is already owned by another route or uses a different upstream. No route was changed.")
            }
            guard owned.phase != .deleting else { throw IPCErrorPayload(code: .invalidRequest, message: "Proxy removal for \(configuration.hostname) is still pending. Retry ‘val proxy remove \(configuration.hostname)’ before creating it again.") }
            if existing.route.tls == .disabled {
                do { try await removeLocalProxy(hostname: configuration.hostname) }
                catch {
                    let detail = (error as? IPCErrorPayload)?.message ?? String(describing: error)
                    throw IPCErrorPayload(code: .invalidRequest, message: "Proxy \(configuration.hostname) could not be switched to HTTPS yet: \(detail) Retry adding it once routing is healthy.")
                }
                ownerships = try localProxyRepository.list()
            } else {
                if owned.phase == .prepared { try localProxyRepository.activate(routeID: owned.routeID, expectedRoute: owned.route) }
                if (await router.status()).state == .running {
                    do { try await router.reconcile(routes: routeIntents.values.map(\.route)) }
                    catch { throw IPCErrorPayload(code: .invalidRequest, message: "Proxy \(configuration.hostname) is saved, but Caddy did not apply it. Start or retry Vaelen routing; the upstream was not started.") }
                }
                let proxy = try await localProxyList().first(where: { $0.routeID == owned.routeID.description }) ?? { throw LocalProxyError.recordMismatch }()
                return LocalProxyMutationResult(proxy: proxy, created: false)
            }
        }
        if let owned = ownerships.first(where: { $0.route.hostname == configuration.hostname }) {
            if owned.phase == .deleting {
                guard try await completeProxyDeletionsIfConverged() else {
                    throw IPCErrorPayload(code: .invalidRequest, message: "Proxy \(configuration.hostname) removal is still pending. Wait for routing to catch up, then add it again.")
                }
            } else {
                guard owned.phase == .prepared, routeIntents[owned.routeID] == nil else { throw LocalProxyError.recordMismatch }
                try localProxyRepository.markDeleting(routeID: owned.routeID, expectedRoute: owned.route)
                try localProxyRepository.removeRecord(routeID: owned.routeID, expectedRoute: owned.route)
            }
        }

        let route = Route(hostname: configuration.hostname, target: target, tls: .local)
        let intent = RouteIntent(route: route)
        try localProxyRepository.createPrepared(route: route, expectedRoute: route)
        try routeRepository.upsert(intent)
        routeIntents[route.id] = intent
        try localProxyRepository.activate(routeID: route.id, expectedRoute: route)
        if (await router.status()).state == .running {
            do { try await router.reconcile(routes: routeIntents.values.map(\.route)) }
            catch { throw IPCErrorPayload(code: .invalidRequest, message: "Proxy \(route.hostname) is saved, but Caddy did not apply it. Start or retry Vaelen routing; the upstream was not started.") }
        }
        let proxy = try await localProxyList().first(where: { $0.routeID == route.id.description }) ?? { throw LocalProxyError.recordMismatch }()
        return LocalProxyMutationResult(proxy: proxy, created: true)
    }

    func removeLocalProxy(hostname: String) async throws {
        guard let localProxyRepository, let routeRepository else { throw LocalProxyError.persistence("Local proxy persistence is unavailable.") }
        let normalizedHostname = try LocalProxyConfiguration(hostname: hostname, upstreamURL: "http://127.0.0.1:1").hostname
        guard let record = try localProxyRepository.list().first(where: { $0.route.hostname == normalizedHostname }) else {
            throw IPCErrorPayload(code: .invalidRequest, message: "No explicitly proxy-owned route exists for \(normalizedHostname). Other route types were not changed.")
        }
        if record.phase != .deleting { try localProxyRepository.markDeleting(routeID: record.routeID, expectedRoute: record.route) }
        if let current = routeIntents[record.routeID] {
            guard current.route == record.route, current.projectID == nil, current.projectPath == nil else { throw LocalProxyError.recordMismatch }
            try routeRepository.remove(id: record.routeID)
            routeIntents.removeValue(forKey: record.routeID)
        } else if record.phase != .deleting {
            throw LocalProxyError.recordMismatch
        }
        let routerState = await router.status()
        if routerState.state == .running {
            do {
                try await router.reconcile(routes: routeIntents.values.map(\.route))
                guard try await completeProxyDeletionsIfConverged() else {
                    throw IPCErrorPayload(code: .invalidRequest, message: "Proxy \(normalizedHostname) is removed from saved routing, but Caddy has not confirmed removal. Retry after checking Caddy.")
                }
            } catch {
                if let error = error as? IPCErrorPayload { throw error }
                throw IPCErrorPayload(code: .invalidRequest, message: "Proxy \(normalizedHostname) is removed from saved routing, but Caddy cleanup is pending. Retry ‘val proxy remove \(normalizedHostname)’ after checking Caddy.")
            }
        } else if routerState.state == .stopped {
            guard try await completeProxyDeletionsIfConverged() else {
                throw IPCErrorPayload(code: .invalidRequest, message: "Proxy \(normalizedHostname) is removed from saved routing, but ownership cleanup is pending. Retry after checking routing state.")
            }
        } else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Proxy \(normalizedHostname) is removed from saved routing, but Caddy is degraded and removal is not confirmed. Retry after checking Caddy.")
        }
    }

    func localProxyList() async throws -> [LocalProxyWire] {
        guard let localProxyRepository else { throw LocalProxyError.persistence("Local proxy persistence is unavailable.") }
        _ = try await completeProxyDeletionsIfConverged()
        let records = try localProxyRepository.list()
        for record in records {
            if let intent = routeIntents[record.routeID] {
                guard intent.route == record.route, intent.projectID == nil, intent.projectPath == nil else { throw LocalProxyError.recordMismatch }
            } else if record.phase != .deleting && record.phase != .prepared {
                throw LocalProxyError.recordMismatch
            }
        }
        let routerStatus = await router.status()
        let observedRoutes: [Route]?
        if routerStatus.state == .running && routerStatus.health == .healthy {
            observedRoutes = try? await router.observedRoutes()
        } else {
            observedRoutes = nil
        }
        var reachability = [RouteID: LocalProxyUpstreamReachability]()
        await withTaskGroup(of: (RouteID, LocalProxyUpstreamReachability).self) { group in
            for record in records {
                group.addTask { (record.routeID, await Self.probeLocalProxyUpstream(record.route)) }
            }
            for await (id, value) in group { reachability[id] = value }
        }
        return records.map { record in
            let observed = observedRoutes?.contains(where: {
                $0.hostname == record.route.hostname && $0.target == record.route.target && $0.tls == record.route.tls
            })
            let caddy: LocalProxyCaddyObservation
            if observedRoutes == nil { caddy = .unavailable }
            else { caddy = observed == true ? .observed : .notObserved }
            return LocalProxyWire(routeID: record.routeID.description, hostname: record.route.hostname,
                upstreamURL: Self.upstreamURL(for: record.route), caddyObservation: caddy,
                upstreamReachability: reachability[record.routeID] ?? .unknown,
                ownershipPhase: LocalProxyOwnershipPhase(rawValue: record.phase.rawValue) ?? .prepared)
        }.sorted { $0.hostname < $1.hostname }
    }

    func completeProxyDeletionsIfConverged() async throws -> Bool {
        guard let localProxyRepository, let routeRepository else { return false }
        let records = try localProxyRepository.list().filter { $0.phase == .deleting }
        guard !records.isEmpty else { return true }
        let persistedRoutes = try routeRepository.all()
        for record in records {
            if let intent = persistedRoutes.first(where: { $0.route.id == record.routeID }) {
                guard intent.route == record.route, intent.projectID == nil, intent.projectPath == nil else {
                    throw LocalProxyError.recordMismatch
                }
            }
        }
        let state = await router.status()
        if state.state == .stopped {
            for record in records where !persistedRoutes.contains(where: { $0.route.id == record.routeID }) {
                try localProxyRepository.removeRecord(routeID: record.routeID, expectedRoute: record.route)
            }
            return try localProxyRepository.list().allSatisfy { $0.phase != .deleting }
        }
        guard state.state == .running && state.health == .healthy, let observed = try? await router.observedRoutes() else { return false }
        for record in records where !persistedRoutes.contains(where: { $0.route.id == record.routeID }) && !observed.contains(where: { $0.hostname == record.route.hostname }) {
            try localProxyRepository.removeRecord(routeID: record.routeID, expectedRoute: record.route)
        }
        return try localProxyRepository.list().allSatisfy { $0.phase != .deleting }
    }

    private static func upstreamURL(for route: Route) -> String {
        guard case .http(let host, let port) = route.target else { return "" }
        let address = host.contains(":") ? "[\(host)]" : host
        return "http://\(address):\(port)/"
    }

    private static func probeLocalProxyUpstream(_ route: Route) async -> LocalProxyUpstreamReachability {
        guard let url = URL(string: upstreamURL(for: route)) else { return .unknown }
        var request = URLRequest(url: url, timeoutInterval: 1)
        request.httpMethod = "HEAD"
        let session = URLSession(configuration: .ephemeral, delegate: LocalProxyProbeRedirectPolicy(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (_, response) = try await session.data(for: request)
            return response is HTTPURLResponse ? .reachable : .unknown
        } catch {
            return .unreachable
        }
    }

    func localProxyErrorMessage(_ error: LocalProxyError) -> String {
        switch error {
        case .invalidHostname(let message), .invalidUpstreamURL(let message): return message
        case .routeNotEligible: return "A local proxy must be an HTTP loopback route ending in .test."
        case .ownershipConflict: return "A proxy ownership record already exists for this exact route. No route was changed."
        case .recordNotFound: return "No exact proxy ownership record exists. Other routes were not changed."
        case .recordMismatch, .invalidRecord: return "Proxy ownership evidence is missing or inconsistent. Core refused to change the route."
        case .persistence(let detail): return "Local proxy persistence failed: \(detail)"
        }
    }
}
