import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    func applyCompiledRouteUpdate(projectID: ProjectID, port: Int?, compileErrorBody: String?) async -> Bool {
        var updatedIntents: [RouteIntent] = []
        var changed = false
        var switched = false
        for (routeID, intent) in routeIntents where intent.projectID == projectID.rawValue {
            guard case .http(let host, let existingPort) = intent.route.target else { continue }
            guard let updatedRoute = try? Route(id: intent.route.id, hostname: intent.route.hostname, target: .http(host: host, port: port ?? existingPort), tls: intent.route.tls, compileErrorBody: compileErrorBody).validated() else { continue }
            let updated = RouteIntent(route: updatedRoute, projectID: intent.projectID, projectPath: intent.projectPath)
            updatedIntents.append(updated)
            if updated != intent { changed = true }
            if let port, existingPort != port { switched = true }
            _ = routeID
        }
        guard changed else { return true }
        let allRoutes = routeIntents.values.map(\.route).filter { route in !updatedIntents.contains { $0.route.id == route.id } } + updatedIntents.map(\.route)
        if (await router.status()).state == .running {
            do {
                try await router.reconcile(routes: allRoutes)
            } catch {
                return false
            }
        }
        for updated in updatedIntents {
            routeIntents[updated.route.id] = updated
            try? routeRepository?.upsert(updated)
        }
        if switched, compileErrorBody == nil, let port {
            await restartCompiledAuxAfterSwitch(projectID: projectID, port: port)
        }
        return true
    }

    func compiledReclaimProjects() async -> [CompiledReclaimProject] {
        (try? await registry.linkedProjects())
            .map { projects in
                projects.compactMap { project -> CompiledReclaimProject? in
                    guard let id = project.id, let kind = project.siteKind else { return nil }
                    return CompiledReclaimProject(id: id, name: project.name, path: project.rootPath.string, kind: kind)
                }
            } ?? []
    }

    func laravelCommand(_ params: LaravelCommandParams) async -> LaravelCommandResult {
        switch params.laravelAction {
        case .inspect:
            return .init(installed: laravelCLI.isInstalled, version: laravelCLI.installedVersion(), executablePath: laravelCLI.isInstalled ? laravelCLI.executableURL.path : nil)
        case .install:
            do {
                let version = try await Task.detached { try self.laravelCLI.ensureInstalled() }.value
                return .init(installed: true, version: version, executablePath: laravelCLI.executableURL.path)
            } catch {
                return .init(installed: laravelCLI.isInstalled, version: laravelCLI.installedVersion(), executablePath: laravelCLI.isInstalled ? laravelCLI.executableURL.path : nil, detail: error.localizedDescription)
            }
        }
    }

    func rustSnapshot(detail: String? = nil) async -> CompiledToolchainSnapshot {
        guard let rust else { return .init(language: .rust, installed: [], defaultVersion: nil, available: [], cacheSizeBytes: nil, detail: detail ?? "Rust toolchain management is unavailable in this Core.") }
        var available = rust.availableToolchains()
        let installed = rust.installedToolchains()
        for project in await compiledReclaimProjects() where project.kind == .rust {
            if let required = rust.requiredChannel(at: URL(fileURLWithPath: project.path, isDirectory: true)), !installed.contains(required), !available.contains(required) {
                available.append(required)
            }
        }
        let cacheSize = await Task.detached { GoToolchainManager.directorySize(rust.sharedTargetDirectoryURL) }.value
        return .init(language: .rust, installed: installed, defaultVersion: rust.defaultToolchain(), available: available, cacheSizeBytes: cacheSize, detail: detail)
    }

    func rustCommand(_ params: RustCommandParams) async throws -> RustCommandResult {
        guard let rust else { return .init(rustToolchain: await rustSnapshot()) }
        do {
            switch params.rustAction {
            case .inspect:
                return .init(rustToolchain: await rustSnapshot())
            case .install:
                guard let version = params.version else { return .init(rustToolchain: await rustSnapshot(detail: "Choose a Rust toolchain to install.")) }
                try await Task.detached { try rust.ensureInstalled(version) }.value
                return .init(rustToolchain: await rustSnapshot())
            case .remove:
                guard let version = params.version else { return .init(rustToolchain: await rustSnapshot(detail: "Choose a Rust toolchain to remove.")) }
                if await compiledSites?.isToolchainInUse(kind: .rust, version: version) == true {
                    return .init(rustToolchain: await rustSnapshot(detail: "Rust \(version) is in use by a running or building site. Stop that site first."))
                }
                try await Task.detached { try rust.remove(version) }.value
                return .init(rustToolchain: await rustSnapshot())
            case .setDefault:
                guard let version = params.version else { return .init(rustToolchain: await rustSnapshot(detail: "Choose a Rust toolchain to make default.")) }
                try await Task.detached { try rust.setDefault(version) }.value
                return .init(rustToolchain: await rustSnapshot())
            case .reclaimPreview:
                let items = await reclaimItems(kind: .rust)
                return .init(rustToolchain: await rustSnapshot(), reclaimItems: items)
            case .reclaim:
                let removed = await performReclaim(ids: params.ids ?? [], kind: .rust)
                return .init(rustToolchain: await rustSnapshot(), removedTitles: removed)
            }
        } catch {
            return .init(rustToolchain: await rustSnapshot(detail: error.localizedDescription))
        }
    }

    func goSnapshot(detail: String? = nil) async -> CompiledToolchainSnapshot {
        guard let go else { return .init(language: .go, installed: [], defaultVersion: nil, available: [], cacheSizeBytes: nil, detail: detail ?? "Go toolchain management is unavailable in this Core.") }
        let installed = go.installedVersions()
        var available: [String]
        if let cache = goAvailableCache, Date().timeIntervalSince(cache.createdAt) < 300 {
            available = cache.versions
        } else {
            available = await Task.detached { (try? go.availableVersions()) ?? [] }.value
            if !available.isEmpty { goAvailableCache = (Date(), available) }
        }
        for project in await compiledReclaimProjects() where project.kind == .go {
            if let required = go.requiredSpec(at: URL(fileURLWithPath: project.path, isDirectory: true)).exact, !installed.contains(required), !available.contains(required) {
                available.insert(required, at: 0)
            }
        }
        let cacheSize = await Task.detached { go.cacheSizeBytes() }.value
        return .init(language: .go, installed: installed, defaultVersion: go.defaultVersion(), available: available, cacheSizeBytes: cacheSize, detail: detail)
    }

    func goCommand(_ params: GoCommandParams) async throws -> GoCommandResult {
        guard let go else { return .init(goToolchain: await goSnapshot()) }
        do {
            switch params.goAction {
            case .inspect:
                return .init(goToolchain: await goSnapshot())
            case .install:
                guard let version = params.version else { return .init(goToolchain: await goSnapshot(detail: "Choose a Go version to install.")) }
                try await Task.detached { try go.ensureInstalled(version) }.value
                return .init(goToolchain: await goSnapshot())
            case .remove:
                guard let version = params.version else { return .init(goToolchain: await goSnapshot(detail: "Choose a Go version to remove.")) }
                if await compiledSites?.isToolchainInUse(kind: .go, version: version) == true {
                    return .init(goToolchain: await goSnapshot(detail: "Go \(version) is in use by a running or building site. Stop that site first."))
                }
                try await Task.detached { try go.remove(version) }.value
                return .init(goToolchain: await goSnapshot())
            case .setDefault:
                guard let version = params.version else { return .init(goToolchain: await goSnapshot(detail: "Choose a Go version to make default.")) }
                try await Task.detached { try go.setDefault(version) }.value
                return .init(goToolchain: await goSnapshot())
            case .reclaimPreview:
                let items = await reclaimItems(kind: .go)
                return .init(goToolchain: await goSnapshot(), reclaimItems: items)
            case .reclaim:
                let removed = await performReclaim(ids: params.ids ?? [], kind: .go)
                return .init(goToolchain: await goSnapshot(), removedTitles: removed)
            }
        } catch {
            return .init(goToolchain: await goSnapshot(detail: error.localizedDescription))
        }
    }

    func reclaimItems(kind: CompiledSiteKind) async -> [CompiledReclaimItem] {
        guard let compiledSites else { return [] }
        let projects = await compiledReclaimProjects()
        let all = await compiledSites.reclaimPreview(projects: projects)
        let idsForKind = Set(projects.filter { $0.kind == kind }.map { $0.id.rawValue.uuidString })
        return all.filter { item in
            if item.id == "shared:\(kind.rawValue)" { return true }
            for prefix in ["site:", "build:"] where item.id.hasPrefix(prefix) {
                return idsForKind.contains(String(item.id.dropFirst(prefix.count)))
            }
            return false
        }
    }

    func performReclaim(ids: [String], kind: CompiledSiteKind) async -> [String] {
        guard let compiledSites else { return [] }
        let projects = await compiledReclaimProjects()
        let allowed = Set((await reclaimItems(kind: kind)).map(\.id))
        let filtered = ids.filter { allowed.contains($0) }
        return await compiledSites.performReclaim(ids: filtered, projects: projects)
    }
}
