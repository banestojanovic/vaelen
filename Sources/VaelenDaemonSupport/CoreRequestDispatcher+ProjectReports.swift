import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    func resolveProject(selector: String?, workingDirectory: String) async throws -> Project {
        let projects = try await registry.projectsList()
        let pathService = CanonicalPathService()
        guard let selector, !selector.isEmpty else {
            let current = pathService.canonicalize(workingDirectory).string
            guard let project = projects.first(where: { $0.rootPath.string == current }) else { throw ProjectRegistryError.projectNotFound }
            return project
        }
        if let uuid = UUID(uuidString: selector), let project = projects.first(where: { $0.id?.rawValue == uuid }) { return project }
        if selector.hasPrefix("/") || selector.hasPrefix("~") || selector.contains("/") {
            let path = pathService.canonicalize(selector, relativeTo: workingDirectory).string
            guard let project = projects.first(where: { $0.rootPath.string == path }) else { throw ProjectRegistryError.projectNotFound }
            return project
        }
        let matches = projects.filter { $0.name == selector || $0.id?.description == selector }
        guard matches.count == 1, let project = matches.first else {
            if matches.count > 1 { throw ProjectRegistryError.projectNameAmbiguous }
            throw ProjectRegistryError.projectNotFound
        }
        return project
    }

    func phpExecutableResolution(workingDirectory: String) async throws -> PHPResolveResult {
        let module = try phpModule()
        let paths = CanonicalPathService()
        let current = paths.canonicalize(workingDirectory).string
        let linked = try await registry.linkedProjects().filter { $0.availability == .available }
        let project = linked
            .filter { candidate in
                let root = candidate.rootPath.string
                return current == root || current.hasPrefix(root.hasSuffix("/") ? root : root + "/")
            }
            .max { $0.rootPath.string.count < $1.rootPath.string.count }

        let override: String?
        if let project, let id = project.id { override = try await registry.phpOverride(for: id) }
        else { override = nil }
        guard let version = override ?? module.defaultVersion() else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Vaelen has no default PHP runtime. Install and select a PHP version first.")
        }
        guard let observation = module.packageObservations().first(where: { $0.version == version }),
              observation.eligibility == .eligible,
              let package = observation.package,
              FileManager.default.isExecutableFile(atPath: package.cliPath) else {
            throw IPCErrorPayload(code: .invalidRequest, message: "PHP \(version) is selected but its managed executable is unavailable. Repair the runtime in Vaelen and try again.")
        }
        return PHPResolveResult(version: version, cliPath: try module.executable(requestedVersion: version), projectName: project?.name, cliIniPath: module.cliIniPath(version: version))
    }

    func collectProjectReportObservations() async throws -> ProjectReportObservations {
        let phpObservations = php?.packageObservations() ?? []
        let phpPackages = phpObservations.filter { $0.eligibility == .eligible }.compactMap(\.package)
        let phpStatuses = phpPackages.compactMap { try? php?.status(requestedVersion: $0.version) }.compactMap { $0 }
        async let routerStatus = router.status()
        async let observedRoutes = try? await router.observedRoutes()
        async let linkedProjects = registry.linkedProjects()
        async let dnsStatus = dns.status()
        async let tlsStatus = tls.status()
        async let portsStatus = ports.status()
        let routerValue = await routerStatus
        let runtimeRoutesValue = await observedRoutes
        let linkedProjectsValue = try await linkedProjects
        let dnsValue = await dnsStatus
        let portsValue = await portsStatus
        async let phpOverrides = registry.phpOverrides()
        let phpOverridesValue = try await phpOverrides
        let pendingTransitions = try routeRepository?.pendingTransitions() ?? []
        let readiness = projectReadinessTestOverride
        return ProjectReportObservations(
            phpObservations: readiness.map { [.init(package: $0.phpPackage, version: $0.phpPackage.version, eligibility: .eligible)] } ?? phpObservations,
            phpStatuses: readiness.map { [$0.phpStatus] } ?? phpStatuses,
            phpDefault: readiness?.phpPackage.version ?? php?.defaultVersion(),
            routes: routeIntents.values.sorted { $0.route.hostname < $1.route.hostname },
            router: routerValue,
            runtimeRoutes: runtimeRoutesValue,
            linkedProjects: linkedProjectsValue,
            phpOverrides: phpOverridesValue,
            pendingTransitions: pendingTransitions,
            mysql: mysql?.status(),
            mailpit: mailpit?.status(),
            dns: readiness?.dns ?? dnsValue,
            tls: await tlsStatus,
            ports: readiness?.ports ?? portsValue
        )
    }

    func projectEnvironmentReport(for project: Project) async throws -> ProjectEnvironmentReport {
        try await projectEnvironmentReport(for: project, observations: try await collectProjectReportObservations())
    }

    func projectEnvironmentReport(for project: Project, observations: ProjectReportObservations) async throws -> ProjectEnvironmentReport {
        let phpObservations = observations.phpObservations
        let phpPackages = phpObservations.filter { $0.eligibility == .eligible }.compactMap(\.package)
        let phpMissingExtensions = Dictionary(phpObservations.compactMap { observation -> (String, [String])? in
            guard let version = observation.version, !observation.missingExtensions.isEmpty else { return nil }
            return (version, observation.missingExtensions)
        }, uniquingKeysWith: { _, latest in latest })
        let invalidPHPVersions = phpObservations.filter { $0.eligibility != .eligible }.compactMap(\.version)
        let phpStatuses = observations.phpStatuses
        let routerStatus = observations.router
        let runtimeRoutes = observations.runtimeRoutes
        let linkedProjects = observations.linkedProjects
        let pendingTransitions = observations.pendingTransitions
        let override = project.id.flatMap { observations.phpOverrides[$0] }
        let report = await Task.detached(priority: .utility) {
            ProjectEnvironmentInspector().inspect(
                project: project,
                routes: observations.routes,
                phpPackages: phpPackages,
                phpStatuses: phpStatuses,
                phpDefault: observations.phpDefault,
                phpOverride: override,
                mysql: observations.mysql,
                mailpit: observations.mailpit,
                router: routerStatus,
                dns: observations.dns,
                tls: observations.tls,
                standardPorts: observations.ports,
                invalidPHPVersions: invalidPHPVersions,
                registeredProjects: linkedProjects, runtimeRoutes: runtimeRoutes, pendingTransitions: pendingTransitions, phpMissingExtensions: phpMissingExtensions
            )
        }.value
        if let routeRepository, let projectID = project.id?.rawValue, runtimeRoutes != nil, routerStatus.state == .running, routerStatus.health == .healthy, report.observed.php.fpmHealth == "healthy", let resolvedVersion = report.observed.php.resolvedVersion, let desiredSocket = report.observed.php.fpmSocket {
            for transition in pendingTransitions where transition.projectID == projectID && transition.desiredSocket == desiredSocket && transition.desiredRoute.target.fastCGISocket == desiredSocket {
                guard linkedProjects.contains(where: { $0.id?.rawValue == projectID }), let target = report.routeTargets.first(where: { $0.routeID == transition.routeID }), target.disposition == .satisfied, target.resolvedPHPVersion == resolvedVersion, let runtime = runtimeRoutes?.first(where: { $0.hostname == transition.desiredRoute.hostname }), (try? routeProviderFingerprint(runtime)) == transition.desiredProviderFingerprint else { continue }
                try routeRepository.completeFastCGITargetTransition(id: transition.routeID, projectID: projectID, desiredRoute: transition.desiredRoute)
            }
        }
        await refreshMissingFolderRouteServing(for: project)
        guard let spec = report.projectSpec, spec.version == 2 else { return report }
        let bindings = spec.services.map { binding -> ProjectServiceBindingObservation in
            return (try? projectServiceBindings.observation(binding, projectID: project.id)) ?? ProjectServiceBindingObservation(binding: binding, packageIdentifier: nil, endpoint: nil, dataDirectory: nil, health: "unavailable", claimed: false)
        }
        var nodeState: String?
        var selectedNodeVersion: String?
        if let requirement = spec.node, let projectID = project.id {
            let candidates = NodeRelease.reviewed.map(\.version).filter { $0.description == requirement.value || $0.description.hasPrefix(requirement.value + ".") }.sorted { $0.description > $1.description }
            let records = try await registry.nodeRecords()
            let snapshot = node.validationSnapshot(records: records, including: candidates)
            selectedNodeVersion = candidates.first(where: { (try? snapshot.package($0)) != nil })?.description
            if let selectedNodeVersion, let version = try? NodeVersion(selectedNodeVersion) {
                nodeState = records.first(where: { $0.id == projectID })?.pin == version ? "selected" : "available"
            } else { nodeState = "missing" }
        } else if spec.node != nil {
            nodeState = "unsupported"
        }
        return ProjectEnvironmentReport(identity: report.identity, desired: report.desired, configured: report.configured, observed: report.observed, derived: report.derived, secret: report.secret, diagnostics: report.diagnostics, routeTargets: report.routeTargets, projectSpec: report.projectSpec, serviceBindings: bindings, nodeRequirementState: nodeState, nodeRequirementVersion: selectedNodeVersion)
    }

    func assessedServiceInstanceInventory() throws -> ServiceInstanceInventorySnapshot {
        try projectServiceBindings.inventorySnapshot()
    }

    func assessedHealth(for record: ServiceInstanceRecord) -> String {
        projectServiceBindings.assessedHealth(for: record)
    }

    func bindingEligible(record: ServiceInstanceRecord, health: String) -> Bool {
        projectServiceBindings.isEligible(record: record, health: health)
    }

    func projectPHPSelection(_ project: Project) async throws -> ProjectPHPSelection {
        let report = try await projectEnvironmentReport(for: project)
        return projectPHPSelection(project, observed: report.observed.php)
    }

    func nodeCommand(_ request: NodeCommandRequest) async throws -> NodeCommandSnapshot {
        var installed: NodePackageIdentity?
        switch request.action {
        case .install:
            guard let version = request.version, request.selector == nil else { throw IPCErrorPayload(code: .invalidRequest, message: "Node install requires one exact version.") }
            guard !nodeInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "A Node installation is already in progress.") }
            nodeInstallInFlight = true
            defer { nodeInstallInFlight = false }
            let manager = node
            installed = try await Task.detached { try manager.install(version) }.value
        case .isolate, .useDefault:
            guard (request.action == .isolate) == (request.version != nil) else { throw IPCErrorPayload(code: .invalidRequest, message: "Choose an exact Node version or Use Default.") }
        case .list, .isolated:
            guard request.version == nil, request.selector == nil else { throw IPCErrorPayload(code: .invalidRequest, message: "Node listing does not take a project or version.") }
        }
        let records = try await registry.nodeRecords()
        let manager = node
        let validation = await Task.detached {
            manager.validationSnapshot(records: records, including: request.version.map { [$0] } ?? [])
        }.value
        var responseRecords = records
        if request.action == .isolate || request.action == .useDefault {
            let projectID: ProjectID
            if let selector = request.selector {
                let project = try await resolveProject(selector: selector, workingDirectory: request.workingDirectory)
                guard project.registrationKind == .linked, let id = project.id else { throw ProjectRegistryError.projectNotFound }
                projectID = id
            } else {
                guard let project = NodeProjectBoundary.select(records, workingDirectory: request.workingDirectory) else { throw ProjectRegistryError.projectNotFound }
                projectID = project.id
            }
            if let version = request.version { _ = try validation.package(version) }
            try await registry.setNodeOverride(request.version, for: projectID)
            responseRecords = records.map { record in
                record.id == projectID ? NodeProjectRecord(id: record.id, name: record.name, path: record.path, pin: request.version) : record
            }
        }
        let selectedRecords = responseRecords
        var selections = await Task.detached { validation.selections(selectedRecords) }.value
        if request.action == .isolated { selections = selections.filter { $0.pinnedVersion != nil } }
        let installedPackages = NodeRelease.reviewed.compactMap { try? validation.package($0.version) }
        return .init(releases: NodeRelease.reviewed, selections: selections, installedPackages: installedPackages, installedPackage: installed)
    }

    func projectPHPSelection(_ project: Project, observed: ProjectObservedPHP) -> ProjectPHPSelection {
        .init(project: .init(project), overrideVersion: observed.overrideVersion, defaultVersion: observed.defaultVersion, effectiveVersion: observed.resolvedVersion, observedVersion: observed.resolvedState == PHPFPMState.running.rawValue ? observed.resolvedVersion : nil, available: observed.resolutionState == .resolved)
    }

    func phpCatalog(_ module: PHPModule) async throws -> PHPRuntimeCatalog {
        let catalog = try module.runtimeCatalog()
        let projects = try await registry.linkedProjects()
        var usage = Dictionary(uniqueKeysWithValues: catalog.installedVersions.map { ($0.version, PHPProjectUsage(version: $0.version)) })
        for project in projects {
            guard let id = project.id else { continue }
            let override = try await registry.phpOverride(for: id)
            let version = override ?? catalog.defaultVersion
            guard let version, var value = usage[version] else { continue }
            if override == nil { value = PHPProjectUsage(version: version, explicit: value.explicit, inherited: value.inherited + 1) }
            else { value = PHPProjectUsage(version: version, explicit: value.explicit + 1, inherited: value.inherited) }
            usage[version] = value
        }
        return catalog.withProjectUsage(Array(usage.values))
    }

    func phpConfigurationWire(_ value: PHPConfigurationSnapshot) -> PHPConfigurationResult {
        let defaults = value.defaultSettings
        return PHPConfigurationResult(
            defaultSettings: PHPSettingsValues(uploadLimitMB: defaults.uploadLimitMB, memoryLimitMB: defaults.memoryLimitMB, maxExecutionTimeSeconds: defaults.maxExecutionTimeSeconds, maxInputVariables: defaults.maxInputVariables, postLimitMB: defaults.postLimitMB, xdebugMode: defaults.xdebugMode, xdebugClientPort: defaults.xdebugClientPort),
            versions: value.versions.map { item in
                let settings = item.settings
                return PHPVersionConfiguration(version: item.version, settings: PHPSettingsValues(uploadLimitMB: settings.uploadLimitMB, memoryLimitMB: settings.memoryLimitMB, maxExecutionTimeSeconds: settings.maxExecutionTimeSeconds, maxInputVariables: settings.maxInputVariables, postLimitMB: settings.postLimitMB, xdebugMode: settings.xdebugMode, xdebugClientPort: settings.xdebugClientPort), inheritsDefault: item.inheritsDefault, cliIniPath: item.cliIniPath, fpmIniPath: item.fpmIniPath, fpmConfigurationPath: item.fpmConfigurationPath, fpmRunning: item.fpmRunning, xdebugAvailable: item.xdebugAvailable, xdebugEnabled: item.xdebugEnabled)
            },
            directory: value.directory,
            affectedVersions: value.affectedVersions
        )
    }
}
