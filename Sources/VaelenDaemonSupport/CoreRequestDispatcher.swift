import Foundation
import OSLog
import VaelenCore
import VaelenIPC

func adoptionDocumentRoot(_ path: String, projectRoot: String) -> String? {
    guard !path.split(separator: "/", omittingEmptySubsequences: false).contains("..") else { return nil }
    let root = URL(fileURLWithPath: projectRoot, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    let candidate: URL
    if path.hasPrefix("/") {
        candidate = URL(fileURLWithPath: path, isDirectory: true)
    } else {
        candidate = root.appendingPathComponent(path.isEmpty ? "." : path, isDirectory: true)
    }
    let resolved = candidate.standardizedFileURL.resolvingSymlinksInPath()
    let rootPath = root.path
    let resolvedPath = resolved.path
    guard resolvedPath == rootPath || resolvedPath.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else { return nil }
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: resolvedPath, isDirectory: &isDirectory), isDirectory.boolValue else { return nil }
    return resolvedPath
}

func routeDocumentRoot(_ route: Route) -> String? {
    switch route.target {
    case .fastCGI(_, let root), .staticFiles(let root): root
    case .http: nil
    }
}

func routeTargetDescription(_ target: RouteTarget) -> String {
    switch target {
    case .fastCGI(let socket, _): "fastcgi \(socket)"
    case .staticFiles: "static"
    case .http(let host, let port): "http \(host):\(port)"
    }
}

final class LocalProxyProbeRedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct ParkedProjectCandidate {
    let parentPath: String
    let project: Project
    let framework: ProjectFrameworkInspection
    var childPath: String { project.rootPath.string }
    var hostname: String { project.name + ".test" }
}

struct ProjectReportObservations {
    let phpObservations: [PHPInstalledPackageObservation]
    let phpStatuses: [PHPStatus]
    let phpDefault: String?
    let routes: [RouteIntent]
    let router: RouterStatus
    let runtimeRoutes: [Route]?
    let linkedProjects: [Project]
    let phpOverrides: [ProjectID: String]
    let pendingTransitions: [RouteTargetTransition]
    let mysql: MySQLStatus?
    let mailpit: MailpitStatus?
    let dns: DNSStatus
    let tls: TLSStatus
    let ports: StandardPortsStatus
}

struct ProjectReadinessTestOverride: Sendable {
    let phpPackage: PHPPackage
    let phpStatus: PHPStatus
    let dns: DNSStatus
    let ports: StandardPortsStatus
}

enum ProjectObservationSnapshotFreshness {
    static let lifetime: TimeInterval = 30
    static func isFresh(createdAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(createdAt) >= 0 && now.timeIntervalSince(createdAt) < lifetime
    }
}

public actor CoreRequestDispatcher {
    struct ProjectDevProcessKey: Hashable {
        let projectID: ProjectID
        let command: ProjectDevProcessCommand
    }
    struct ProjectDevProcessLaunchKey: Hashable {
        let projectIdentity: String
        let command: ProjectDevProcessCommand
    }
    struct ProjectDevProcessLaunch: Sendable {
        let id: UUID
        let task: Task<ProjectDevProcessSession, Error>
    }
    struct ProjectAdoptionSession {
        let createdAt: Date
        let project: ProjectEnvironmentIdentity
        let preview: ProjectAdoptionPreview
        let routes: [RouteIntent]
        let instances: ServiceInstanceInventorySnapshot
    }
    let runtime: CoreRuntime
    let registry: ProjectRegistry
    let php: PHPModule?
    let node: NodePackageManager
    var nodeInstallInFlight = false
    var minioInstallInFlight = false
    var typesenseInstallInFlight = false
    var mongoDBInstallInFlight = false
    var postgresqlInstallInFlight = false
    var valkeyInstallInFlight = false
    var cloudflareTunnelStartInFlight = false
    var cloudflareTunnelStopInFlight = false
    let mysql: MySQLModule?
    let mailpit: MailpitModule?
    let caddy: CaddyModule?
    let meilisearch: MeilisearchModule?
    let mariaDB: MariaDBModule?
    let minio: MinIOModule?
    let typesense: TypesenseModule?
    let mongoDB: MongoDBModule?
    let cloudflareTunnel: CloudflareTunnelModule?
    let router: any Router
    let routeRepository: RouteIntentRepository?
    let localProxyRepository: LocalProxyRepository?
    let dns: DNSCapability
    let tls: TLSCapability
    let ports: StandardPortsCapability
    let logs: CoreLogCatalog
    let serviceIntents: ServiceIntentStore
    let serviceInstances: ServiceInstanceRepository?
    let projectServiceBindings: ProjectServiceBindings
    let postgresql: PostgreSQLServiceModule?
    let valkey: ValkeyServiceModule?
    let compiledSites: CompiledSiteSupervisor?
    let rust: RustToolchainManager?
    let go: GoToolchainManager?
    let laravelCLI: LaravelCLIManager
    let shutdownTimingLogger = Logger(subsystem: "dev.vaelen.daemon", category: "shutdown-timing")
    var restorationStarted = false
    var restorationTask: Task<Void, Never>?
    var routeIntents: [RouteID: RouteIntent]
    var routesExcludedForMissingFolders: Set<RouteID> = []
    var parkRouteMonitorTask: Task<Void, Never>?
    var shutdownBegun = false
    var parentExitRequested = false
    struct ServiceDataBackupPreview {
        let expiresAt: Date
        let bundlePath: String
        let bundleDigest: String
        let target: ServiceInstanceRecord
        let targetDigest: String
        let recoveryPath: String
    }
    var serviceDataBackupPreviews: [String: ServiceDataBackupPreview] = [:]
    var serviceDataBackupInFlight = false
    var serviceDataConflictingMutationsInFlight = 0
    var shutdownTask: Task<CoreShutdownResponse, Never>?
    var shutdownRunInFlight = false
    var phpPackageOperationsInFlight = 0
    var projectObservationSnapshots: [UUID: (createdAt: Date, observations: ProjectReportObservations)] = [:]
    var projectAdoptionSessions: [UUID: ProjectAdoptionSession] = [:]
    var projectReadinessTestOverride: ProjectReadinessTestOverride?
    var projectDevProcesses: [ProjectDevProcessKey: ProjectDevProcessSession] = [:]
    var profileProcesses: [ProjectID: Process] = [:]
    struct ProfileRecording {
        let process: Process
        let appPort: Int
        let profilerPort: Int
        let logURL: URL
        let root: URL
        let startedAt: Date
    }
    var profileRecordings: [ProjectID: ProfileRecording] = [:]
    var profileURLs: [ProjectID: String] = [:]
    var profileDurations: [ProjectID: Int] = [:]
    var profileFinishing = Set<ProjectID>()
    var profileStopTasks: [ProjectID: Task<Void, Never>] = [:]
    var goAvailableCache: (createdAt: Date, versions: [String])?
    var lastAuxRestartPort: [ProjectID: Int] = [:]
    var lastShutdownResponse: CoreShutdownResponse?
    var lastPHPDefaultSwitchTimings: [String: Double] = [:]
    var projectDevProcessLaunches: [ProjectDevProcessLaunchKey: ProjectDevProcessLaunch] = [:]
    var stoppingProjectIDs = Set<ProjectID>()
    var stoppingProjectPaths = Set<String>()
    func setProjectReadinessTestOverride(_ value: ProjectReadinessTestOverride?) { projectReadinessTestOverride = value }
    let logger = Logger(subsystem: "dev.vaelen.daemon", category: "registry")
    let standardPortsLogger = Logger(subsystem: "dev.vaelen.daemon", category: "standard-ports")

    public init(runtime: CoreRuntime, registry: ProjectRegistry, php: PHPModule? = nil, node: NodePackageManager = .init(), mysql: MySQLModule? = nil, mailpit: MailpitModule? = nil, caddy: CaddyModule? = nil, meilisearch: MeilisearchModule? = nil, mariaDB: MariaDBModule? = nil, minio: MinIOModule? = nil, typesense: TypesenseModule? = nil, mongoDB: MongoDBModule? = nil, cloudflareTunnel: CloudflareTunnelModule? = nil, postgresql: PostgreSQLServiceModule? = nil, valkey: ValkeyServiceModule? = nil, router: any Router = InMemoryRouter(), routeRepository: RouteIntentRepository? = nil, localProxyRepository: LocalProxyRepository? = nil, dns: DNSCapability = DNSCapability(), tls: TLSCapability = TLSCapability(), ports: StandardPortsCapability = StandardPortsCapability(), serviceIntents: ServiceIntentStore? = nil, serviceInstances: ServiceInstanceRepository? = nil, compiledSites: CompiledSiteSupervisor? = nil, rust: RustToolchainManager? = nil, go: GoToolchainManager? = nil, laravelCLI: LaravelCLIManager = .init(), logs: CoreLogCatalog = CoreLogCatalog(layout: VaelenFilesystemLayout())) throws {
        self.node = node
        self.runtime = runtime; self.registry = registry; self.php = php; self.mysql = mysql; self.mailpit = mailpit; self.caddy = caddy; self.meilisearch = meilisearch; self.mariaDB = mariaDB; self.minio = minio; self.typesense = typesense; self.mongoDB = mongoDB; self.cloudflareTunnel = cloudflareTunnel; self.postgresql = postgresql; self.valkey = valkey; self.router = router; self.routeRepository = routeRepository; self.localProxyRepository = localProxyRepository; self.dns = dns; self.tls = tls; self.ports = ports; self.logs = logs; self.serviceIntents = serviceIntents ?? ServiceIntentStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-service-intents-\(UUID().uuidString).json")); self.serviceInstances = serviceInstances
        self.projectServiceBindings = ProjectServiceBindings(repository: serviceInstances, mysql: mysql, postgresql: postgresql, valkey: valkey, mailpit: mailpit)
        self.compiledSites = compiledSites; self.rust = rust; self.go = go; self.laravelCLI = laravelCLI
        var persistedRoutes = try routeRepository?.all() ?? []
        if let localProxyRepository {
            guard let routeRepository else { throw LocalProxyError.persistence("Proxy ownership requires the durable Core route repository.") }
            for record in try localProxyRepository.list() {
                let current = persistedRoutes.first { $0.route.id == record.routeID }
                switch record.phase {
                case .active:
                    guard current?.route == record.route, current?.projectID == nil, current?.projectPath == nil else { throw LocalProxyError.recordMismatch }
                case .prepared:
                    if let current {
                        guard current.route == record.route, current.projectID == nil, current.projectPath == nil else { throw LocalProxyError.recordMismatch }
                        try localProxyRepository.activate(routeID: record.routeID, expectedRoute: record.route)
                    } else {
                        try localProxyRepository.markDeleting(routeID: record.routeID, expectedRoute: record.route)
                        try localProxyRepository.removeRecord(routeID: record.routeID, expectedRoute: record.route)
                    }
                case .deleting:
                    if let current {
                        guard current.route == record.route, current.projectID == nil, current.projectPath == nil else { throw LocalProxyError.recordMismatch }
                        try routeRepository.remove(id: record.routeID)
                        persistedRoutes.removeAll { $0.route.id == record.routeID }
                    }
                }
            }
        }
        _ = try routeRepository?.pendingTransitions()
        self.routeIntents = Dictionary(uniqueKeysWithValues: persistedRoutes.map { ($0.route.id, $0) })
        compiledSites?.setRouteSink { [weak self] projectID, port, body in
            await self?.applyCompiledRouteUpdate(projectID: projectID, port: port, compileErrorBody: body) ?? false
        }
    }

    public func dispatch(_ request: IPCRequest, handshaken: Bool) async -> (response: IPCResponse, handshaken: Bool) {
        if request.knownMethod == .shutdown {
            guard !serviceDataBackupInFlight else {
                return (.init(id: request.id, error: .init(code: .invalidRequest, message: "A service data backup is in progress. Retry shutdown after it finishes.")), handshaken)
            }
            guard handshaken else {
                return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Handshake is required before shutdown.")), false)
            }
            var stopServices = true
            if case .shutdown(let shutdownParams) = request.params { stopServices = shutdownParams.stopServices }
            shutdownBegun = true
            return (.init(id: request.id, result: .shutdown(await performShutdownOnce(stopServices: stopServices))), true)
        }
        if (shutdownBegun || parentExitRequested) && request.knownMethod != .status && request.knownMethod != .handshake && request.knownMethod != .phpOperation {
            return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Core shutdown is in progress. Retry after cleanup completes.")), handshaken)
        }
        return await dispatchRequest(request, handshaken: handshaken)
    }

    func dispatchRequest(_ request: IPCRequest, handshaken: Bool) async -> (response: IPCResponse, handshaken: Bool) {
        guard request.protocolVersion == ProtocolVersion.v1.rawValue else {
            return (.init(id: request.id, error: .init(code: .protocolIncompatible, message: "Client and Core protocol versions are incompatible.", details: ["clientProtocolVersion": "\(request.protocolVersion)", "coreProtocolVersion": "1"])), handshaken)
        }
        guard let method = request.knownMethod else {
            return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Unknown Core method: \(request.method).")), handshaken)
        }
        if method == .handshake {
            guard let params = request.params, let handshake = try? params.decode(HandshakeParams.self), let schema = handshake.client.schemaCompatibilityVersion else {
                return (.init(id: request.id, error: .init(code: .coreIncompatible, message: "The client does not provide the required Core compatibility identity.")), false)
            }
            guard schema == VaelenBuildInfo.schemaCompatibilityVersion else {
                return (.init(id: request.id, error: .init(code: .coreIncompatible, message: "The client uses an incompatible command schema.", details: ["clientSchemaCompatibilityVersion": "\(schema)", "coreSchemaCompatibilityVersion": "\(VaelenBuildInfo.schemaCompatibilityVersion)"])), false)
            }
            return (.init(id: request.id, result: .handshake(.init(protocolVersion: VaelenBuildInfo.protocolVersion.rawValue, coreVersion: runtime.status.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity))), true)
        }
        guard handshaken else {
            return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Handshake is required before other requests.")), false)
        }
        if (shutdownBegun || parentExitRequested) && method != .status && method != .handshake && method != .phpOperation {
            return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Core shutdown is in progress. Retry after cleanup completes.")), handshaken)
        }
        let isBackup = method == .serviceDataBackup
        let isConflictingMutation = !isBackup && conflictsWithServiceDataBackup(method, params: request.params)
        if isBackup {
            guard !serviceDataBackupInFlight, serviceDataConflictingMutationsInFlight == 0 else {
                return (.init(id: request.id, error: .init(code: .invalidRequest, message: "A conflicting service mutation, backup or restore is in progress. Retry after it finishes.")), handshaken)
            }
            serviceDataBackupInFlight = true
        } else if isConflictingMutation {
            guard !serviceDataBackupInFlight else {
                return (.init(id: request.id, error: .init(code: .invalidRequest, message: "A service data backup or restore is in progress. Retry this mutation after it finishes.")), handshaken)
            }
            serviceDataConflictingMutationsInFlight += 1
        }
        defer {
            if isBackup { serviceDataBackupInFlight = false }
            if isConflictingMutation { serviceDataConflictingMutationsInFlight -= 1 }
        }
        if requiresStartupRecoveryBarrier(method, params: request.params), let restorationTask {
            await restorationTask.value
        }
        if (shutdownBegun || parentExitRequested) && method != .status && method != .handshake && method != .phpOperation {
            return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Core shutdown is in progress. Retry after cleanup completes.")), handshaken)
        }
        do {
            switch method {
            case .nodeCommand:
                let params = try request.params?.decode(NodeCommandParams.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Node parameters are required.") }()
                return (.init(id: request.id, result: .nodeCommand(.init(try await nodeCommand(params.nodeRequest)))), true)
            case .status:

                if let restorationTask { await restorationTask.value }
                let savedIntents = try? serviceIntents.enabledServices()
                let issues = serviceIntents.failures()
                return (.init(id: request.id, result: .status(.init(core: runtime.status, protocolVersion: 1, serviceIssues: issues, serviceIntents: savedIntents, postgresqlPackageInstalled: postgresql?.packageInstalled() ?? false, valkeyPackageInstalled: valkey?.packageInstalled() ?? false))), true)
            case .shutdown:
                fatalError("shutdown is handled before provider dispatch")
            case .serviceInstances:
                guard projectServiceBindings.isAvailable else { throw IPCErrorPayload(code: .internalError, message: "Service instance inventory is unavailable.") }
                let entries = try assessedServiceInstanceInventory().entries.map { entry in
                    let health = assessedHealth(for: entry.record)
                    let eligible = bindingEligible(record: entry.record, health: health)
                    return ServiceInstanceInventoryEntryWire(entry, assessedHealth: health, eligibleForProjectBinding: eligible)
                }
                return (.init(id: request.id, result: .serviceInstances(.init(entries: entries))), true)
            case .serviceDataBackup:
                let params = try request.params?.decode(ServiceDataBackupRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Service data backup parameters are required.") }()
                let result = try await serviceDataBackup(params)
                return (.init(id: request.id, result: .serviceDataBackup(result)), true)
            case .serviceInstanceLifecycle:
                let params = try request.params?.decode(ServiceInstanceLifecycleRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Service instance lifecycle parameters are required.") }()
                let name = try ProjectInstanceName(params.name)
                if params.kind == .valkey {
                    guard let valkey else { throw IPCErrorPayload(code: .internalError, message: "Valkey lifecycle is unavailable because no verified package root was injected.") }
                    let id = ServiceInstanceID(kind: .valkey, name: name)
                    switch params.action {
                    case .create:
                        if !valkey.packageInstalled() { _ = try await installValkey(valkey) }
                        try valkey.create(id: id, port: params.port ?? (try serviceInstances?.instance(id))?.endpoint.portNumbers.first ?? ValkeyServiceModule.availableLoopbackPort())
                    case .status: break
                    case .start:
                        try valkey.start(id: id)
                        try serviceIntents.set("valkey:\(name.value)", enabled: true)
                        try serviceIntents.clearFailure("valkey:\(name.value)")
                    case .stop:
                        try valkey.stop(id: id)
                        try serviceIntents.set("valkey:\(name.value)", enabled: false)
                    case .remove:
                        try valkey.remove(id: id)
                        try serviceIntents.set("valkey:\(name.value)", enabled: false)
                        try serviceIntents.clearFailure("valkey:\(name.value)")
                        return (.init(id: request.id, result: .serviceInstanceLifecycle(.init(instance: nil, health: "removed", pid: nil))), true)
                    }
                    let observed = try valkey.status(id: id)
                    return (.init(id: request.id, result: .serviceInstanceLifecycle(.init(instance: observed.record.map(ServiceInstanceRecordWire.init), health: observed.health, pid: observed.pid))), true)
                }
                guard params.kind == .postgresql, let postgresql else { throw IPCErrorPayload(code: .internalError, message: "PostgreSQL lifecycle is unavailable because no verified package root was injected.") }
                let id = ServiceInstanceID(kind: .postgresql, name: name)
                switch params.action {
                case .create:
                    if !postgresql.packageInstalled() { _ = try await installPostgreSQL(postgresql) }
                    try postgresql.create(id: id, port: params.port ?? PostgreSQLServiceModule.availableLoopbackPort())
                case .status: break
                case .start:
                    try postgresql.start(id: id)
                    try serviceIntents.set("postgresql:\(name.value)", enabled: true)
                    try serviceIntents.clearFailure("postgresql:\(name.value)")
                case .stop:
                    try postgresql.stop(id: id)
                    try serviceIntents.set("postgresql:\(name.value)", enabled: false)
                case .remove:
                    try postgresql.remove(id: id)
                    try serviceIntents.set("postgresql:\(name.value)", enabled: false)
                    try serviceIntents.clearFailure("postgresql:\(name.value)")
                    return (.init(id: request.id, result: .serviceInstanceLifecycle(.init(instance: nil, health: "removed", pid: nil))), true)
                }
                let observed = try postgresql.status(id: id)
                return (.init(id: request.id, result: .serviceInstanceLifecycle(.init(instance: observed.record.map(ServiceInstanceRecordWire.init), health: observed.health, pid: observed.pid))), true)
            case .projectLink:
                let params = try request.params?.decode(LinkProjectRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Link parameters are required.") }()
                let mutation = try await registry.linkWithCreation(path: params.path, workingDirectory: params.workingDirectory, name: params.name)
                let project = mutation.project
                if let routeRepository, let projectID = project.id?.rawValue {
                    let parkedIDs = Set(try routeRepository.parkRouteOwnerships().filter { $0.childPath == project.rootPath.string }.map(\.routeID))
                    let projectRoutes = Array(routeIntents.filter { $0.value.projectPath == project.rootPath.string || parkedIDs.contains($0.key) })
                    for (routeID, intent) in projectRoutes {
                        try routeRepository.associateMetadata(id: routeID, projectID: projectID, projectPath: project.rootPath.string)
                        routeIntents[routeID] = RouteIntent(route: intent.route, projectID: projectID, projectPath: project.rootPath.string)
                    }
                }
                logger.info("Project linked: \(project.rootPath.string, privacy: .public)")
                return (.init(id: request.id, result: .projectMutation(.init(project: .init(project), created: mutation.created))), true)
            case .projectUnlink:
                let params = try request.params?.decode(UnlinkProjectRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Unlink parameters are required.") }()
                let linkedBeforeUnlink: Project?
                if let name = params.name {
                    let matches = try await registry.linkedProjects().filter { $0.name == name }
                    linkedBeforeUnlink = matches.count == 1 ? matches[0] : nil
                } else {
                    let path = params.path ?? params.workingDirectory
                    let canonical = CanonicalPathService().canonicalize(path, relativeTo: params.workingDirectory).string
                    let linkedProjects = try await registry.linkedProjects()
                    let routeProjectIDs = Set(routeIntents.values.filter { $0.projectPath == canonical || $0.projectPath == path }.compactMap(\.projectID))
                    linkedBeforeUnlink = linkedProjects.first { project in
                        (project.rootPath.string == canonical || project.rootPath.string == path)
                            || project.id.map { routeProjectIDs.contains($0.rawValue) } == true
                    }
                }
                if let project = linkedBeforeUnlink, let projectID = project.id {
                    stoppingProjectIDs.insert(projectID)
                    stoppingProjectPaths.insert(project.rootPath.string)
                    defer {
                        stoppingProjectIDs.remove(projectID)
                        stoppingProjectPaths.remove(project.rootPath.string)
                    }
                    try await stopProjectDevProcesses(projectID: projectID, projectPath: project.rootPath.string, removeHistory: true)
                    await compiledSites?.unlink(projectID: projectID)
                    if let name = params.name { try await registry.unlink(name: name) }
                    else { try await registry.unlink(path: params.path ?? params.workingDirectory, workingDirectory: params.workingDirectory) }
                    if let linked = linkedBeforeUnlink, let projectID = linked.id?.rawValue {
                        try await removeRoutes(forProjectID: projectID, projectPath: linked.rootPath.string)
                    }
                    logger.info("Project unlinked")
                    return (.init(id: request.id, result: .projectMutation(.init(project: nil, created: false))), true)
                }
                if let name = params.name { try await registry.unlink(name: name) }
                else { try await registry.unlink(path: params.path ?? params.workingDirectory, workingDirectory: params.workingDirectory) }
                if let linked = linkedBeforeUnlink, let projectID = linked.id?.rawValue {
                    try await removeRoutes(forProjectID: projectID, projectPath: linked.rootPath.string)
                }
                logger.info("Project unlinked")
                return (.init(id: request.id, result: .projectMutation(.init(project: nil, created: false))), true)
            case .projectLinks:
                return (.init(id: request.id, result: .projectList(.init(projects: try await registry.linkedProjects().map(ProjectWire.init)))), true)
            case .projectList:
                return (.init(id: request.id, result: .projectList(.init(projects: try await registry.projectsList().map(ProjectWire.init)))), true)
            case .projectObservationSnapshot:
                let observations = try await collectProjectReportObservations()
                let now = Date()
                projectObservationSnapshots = projectObservationSnapshots.filter { ProjectObservationSnapshotFreshness.isFresh(createdAt: $0.value.createdAt, now: now) }
                if projectObservationSnapshots.count >= 8,
                   let oldest = projectObservationSnapshots.min(by: { $0.value.createdAt < $1.value.createdAt })?.key {
                    projectObservationSnapshots.removeValue(forKey: oldest)
                }
                let snapshotID = UUID()
                projectObservationSnapshots[snapshotID] = (now, observations)
                return (.init(id: request.id, result: .projectObservationSnapshot(.init(snapshotID: snapshotID))), true)
            case .projectDevProcess:
                let params = try request.params?.decode(ProjectDevProcessRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project process parameters are required.") }()
                let snapshot = try await projectDevProcess(params)
                return (.init(id: request.id, result: .projectDevProcess(.init(process: snapshot))), true)
            case .rustCommand:
                let params = try request.params?.decode(RustCommandParams.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Rust command parameters are required.") }()
                return (.init(id: request.id, result: .rustCommand(try await rustCommand(params))), true)
            case .goCommand:
                let params = try request.params?.decode(GoCommandParams.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Go command parameters are required.") }()
                return (.init(id: request.id, result: .goCommand(try await goCommand(params))), true)
            case .projectCompiledSite:
                let params = try request.params?.decode(ProjectCompiledSiteParams.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Compiled site parameters are required.") }()
                let result = try await projectCompiledSite(params)
                return (.init(id: request.id, result: .projectCompiledSite(result)), true)
            case .laravelCommand:
                let params = try request.params?.decode(LaravelCommandParams.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Laravel command parameters are required.") }()
                return (.init(id: request.id, result: .laravelCommand(await laravelCommand(params))), true)
            case .projectDatabase:
                let params = try request.params?.decode(ProjectDatabaseRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project database parameters are required.") }()
                let result = try await projectDatabase(params)
                return (.init(id: request.id, result: .projectDatabase(result)), true)
            case .projectEnvironmentFile:
                let params = try request.params?.decode(ProjectEnvironmentFileRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project environment file parameters are required.") }()
                let result = try await projectEnvironmentFile(params)
                return (.init(id: request.id, result: .projectEnvironmentFile(result)), true)
            case .projectStatus, .projectInspect, .projectDoctor:
                let params = try request.params?.decode(ProjectEnvironmentRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project environment parameters are required.") }()
                let project = try await resolveProject(selector: params.selector, workingDirectory: params.workingDirectory)
                let observations: ProjectReportObservations
                if let snapshotID = params.snapshotID {
                    guard let snapshot = projectObservationSnapshots[snapshotID], ProjectObservationSnapshotFreshness.isFresh(createdAt: snapshot.createdAt, now: Date()) else {
                        throw IPCErrorPayload(code: .projectObservationSnapshotExpired, message: "The project observation snapshot expired. Refresh and retry.")
                    }
                    observations = snapshot.observations
                } else {
                    observations = try await collectProjectReportObservations()
                }
                let report = try await projectEnvironmentReport(for: project, observations: observations)
                return (.init(id: request.id, result: .projectEnvironment(.init(report: report))), true)
            case .projectAdoptionPreview:
                let params = try request.params?.decode(ProjectEnvironmentRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project adoption preview parameters are required.") }()
                let project = try await resolveProject(selector: params.selector, workingDirectory: params.workingDirectory)
                let report = try await projectEnvironmentReport(for: project)
                let discovery = ProjectAdoptionPreviewBuilder.discover(at: project.rootPath.string)
                let observed = try? await router.observedRoutes()
                let routes = try routeRepository?.all() ?? Array(routeIntents.values)
                let preview = ProjectAdoptionPreviewBuilder.build(report: report, routes: routes, observedRoutes: observed, unavailableReason: observed == nil ? "Live route observation is unavailable." : nil, discovery: discovery)
                let inventory = try assessedServiceInstanceInventory()
                let id = UUID()
                projectAdoptionSessions = projectAdoptionSessions.filter { ProjectObservationSnapshotFreshness.isFresh(createdAt: $0.value.createdAt, now: Date()) }
                if projectAdoptionSessions.count >= 8, let oldest = projectAdoptionSessions.min(by: { $0.value.createdAt < $1.value.createdAt })?.key { projectAdoptionSessions.removeValue(forKey: oldest) }
                projectAdoptionSessions[id] = ProjectAdoptionSession(createdAt: Date(), project: report.identity, preview: preview, routes: routes, instances: inventory)
                return (.init(id: request.id, result: .projectAdoptionPreview(.init(confirmation: id, preview: preview))), true)
            case .projectAdoptionApply:
                let params = try request.params?.decode(ProjectAdoptionApplyRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project adoption choices are required.") }()
                guard let session = projectAdoptionSessions.removeValue(forKey: params.confirmation), ProjectObservationSnapshotFreshness.isFresh(createdAt: session.createdAt, now: Date()) else {
                    throw IPCErrorPayload(code: .invalidRequest, message: "The adoption review expired or was already used. Run the preview again.")
                }
                let project = try await resolveProject(selector: params.selector, workingDirectory: params.workingDirectory)
                guard ProjectEnvironmentIdentity(project: project) == session.project else { throw IPCErrorPayload(code: .invalidRequest, message: "The project identity changed after review. Run the preview again.") }
                guard params.spec.version == 2, session.preview.manifestState == .absent else { throw IPCErrorPayload(code: .invalidRequest, message: "Adoption can create a new V2 vaelen.yml only. Existing declarations remain unchanged.") }
                guard !session.preview.herdYMLPresent, !session.preview.hasRouteOwnershipConflicts else { throw IPCErrorPayload(code: .invalidRequest, message: "The preview contains unsupported or conflicting evidence. Resolve it and run the preview again.") }
                guard session.preview.php.sources.isEmpty || params.spec.php != nil,
                      session.preview.node.sources.isEmpty || params.spec.node != nil else { throw IPCErrorPayload(code: .invalidRequest, message: "Choose an explicit PHP and Node declaration for each detected runtime requirement.") }
                guard params.webChoiceConfirmed,
                      params.spec.web == nil ? (params.selectedRouteIDs.isEmpty && !params.createRoute) : (params.createRoute ? params.selectedRouteIDs.isEmpty : params.selectedRouteIDs.count == 1) else { throw IPCErrorPayload(code: .invalidRequest, message: "Confirm no web route, one reviewed route, or explicit route creation.") }
                guard let projectID = project.id else { throw IPCErrorPayload(code: .invalidRequest, message: "Link this project before claiming service instances.") }
                let report = try await projectEnvironmentReport(for: project)
                let observed = try? await router.observedRoutes()
                let currentRoutes = try routeRepository?.all() ?? Array(routeIntents.values)
                let discovery = ProjectAdoptionPreviewBuilder.discover(at: project.rootPath.string)
                let currentPreview = ProjectAdoptionPreviewBuilder.build(report: report, routes: currentRoutes, observedRoutes: observed, unavailableReason: observed == nil ? "Live route observation is unavailable." : nil, discovery: discovery)
                guard discovery.issues.isEmpty else { throw IPCErrorPayload(code: .invalidRequest, message: "Runtime discovery contains unsupported evidence. Resolve it and run the preview again.") }
                let inventory = try assessedServiceInstanceInventory()
                guard currentPreview == session.preview, currentRoutes == session.routes, inventory == session.instances else { throw IPCErrorPayload(code: .invalidRequest, message: "Project, route, or service evidence changed after review. Run the preview again.") }
                guard params.selectedRouteIDs.count == Set(params.selectedRouteIDs).count,
                      params.selectedRouteIDs.allSatisfy({ id in session.preview.routes.contains(where: { $0.id == id }) }) else { throw IPCErrorPayload(code: .invalidRequest, message: "Choose only routes listed in the reviewed project preview.") }
                guard projectServiceBindings.isAvailable else { throw IPCErrorPayload(code: .invalidRequest, message: "The service instance catalog is unavailable.") }
                if let web = params.spec.web {
                    guard let host = web.host, let documentRoot = web.documentRoot, let secure = web.secure, web.createRoute == params.createRoute else { throw IPCErrorPayload(code: .invalidRequest, message: "Choose the host, document root, and secure mode, and confirm whether Vaelen may create the route.") }
                    if params.createRoute {
                        let normalizedHost = host.lowercased()
                        let proxies = try localProxyRepository?.list() ?? []
                        guard let observed,
                              observed.allSatisfy({ $0.hostname.lowercased() != normalizedHost }),
                              currentRoutes.allSatisfy({ $0.route.hostname.lowercased() != normalizedHost }),
                              proxies.allSatisfy({ $0.route.hostname.lowercased() != normalizedHost }) else { throw IPCErrorPayload(code: .invalidRequest, message: "The requested host already has a route, proxy owner, or unavailable live-route evidence; no manifest or claim was changed.") }
                    } else {
                        guard let route = session.preview.routes.first(where: { $0.hostname == host }), params.selectedRouteIDs == [route.id] else { throw IPCErrorPayload(code: .invalidRequest, message: "A web host must match the single route that you explicitly selected in the review.") }
                        guard secure == (route.tls != .disabled) else { throw IPCErrorPayload(code: .invalidRequest, message: "The secure setting must match the reviewed route TLS mode.") }
                    }
                    if !params.createRoute, let route = session.preview.routes.first(where: { $0.hostname == host }), let reviewedRoot = route.documentRoot {
                        guard let normalizedRouteRoot = adoptionDocumentRoot(reviewedRoot, projectRoot: project.rootPath.string),
                              let normalizedChoice = adoptionDocumentRoot(documentRoot, projectRoot: project.rootPath.string) else {
                            throw IPCErrorPayload(code: .invalidRequest, message: "The selected route document root must stay within the project.")
                        }
                        guard normalizedRouteRoot == normalizedChoice else { throw IPCErrorPayload(code: .invalidRequest, message: "The document root must match the reviewed route.") }
                    }
                }
                let manifest = URL(fileURLWithPath: project.rootPath.string, isDirectory: true).appendingPathComponent("vaelen.yml")
                var createdManifestBytes: Data?
                do {
                    createdManifestBytes = try ProjectAdoptionManifestWriter.create(spec: params.spec, at: project.rootPath.string, expectedManifest: nil)
                    if !params.spec.services.isEmpty {
                        try projectServiceBindings.adopt(params.spec.services, projectID: projectID)
                    }
                } catch {
                    if let createdManifestBytes, (try? Data(contentsOf: manifest)) == createdManifestBytes { try? FileManager.default.removeItem(at: manifest) }
                    throw IPCErrorPayload(code: .invalidRequest, message: "Adoption could not complete and its new manifest was rolled back: \(error.localizedDescription)")
                }
                return (.init(id: request.id, result: .projectAdoptionApply(.init(identity: session.project, manifestCreated: true, claimedServices: params.spec.services, selectedRoutes: params.selectedRouteIDs))), true)
            case .projectPlan, .projectActivate, .projectDown:
                let params = try request.params?.decode(ProjectEnvironmentRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project reconciliation parameters are required.") }()
                if method == .projectDown {
                    return (.init(id: request.id, result: .projectActivation(.init(execution: try await deactivateProject(params)))), true)
                }
                let project = try await resolveProject(selector: params.selector, workingDirectory: params.workingDirectory)
                guard project.registrationKind == .linked, project.id != nil else { throw IPCErrorPayload(code: .invalidRequest, message: "Project reconciliation requires a registered linked project.") }
                if method == .projectPlan {
                    let report = try await projectEnvironmentReport(for: project)
                    return (.init(id: request.id, result: .projectPlan(.init(plan: ProjectReconciliationPlanner().plan(report: report)))), true)
                }
                return (.init(id: request.id, result: .projectActivation(.init(execution: try await activate(project: project)))), true)
            case .projectPHP:
                let params = try request.params?.decode(ProjectPHPRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project PHP parameters are required.") }()
                let project = try await resolveProject(selector: params.selector, workingDirectory: params.workingDirectory)
                guard project.registrationKind == .linked, let projectID = project.id else { throw IPCErrorPayload(code: .invalidRequest, message: "Only linked projects may select a PHP runtime.") }
                let previous = try await registry.phpOverride(for: projectID)
                if params.version != nil && params.useDefault { throw IPCErrorPayload(code: .invalidRequest, message: "Choose a PHP version or Use Default, not both.") }
                if let version = params.version {
                    let observation = php?.packageObservations().first { $0.version == version }
                    guard observation?.eligibility == .eligible, observation?.package != nil else { throw IPCErrorPayload(code: .invalidRequest, message: "PHP \(version) is not an installed eligible managed runtime.") }
                }
                let mutating = params.version != nil || params.useDefault
                if mutating && phpPackageOperationsInFlight > 0 { throw PHPModuleError.operationInProgress("Finish the current PHP operation before changing a project's PHP selection") }
                if mutating { try await registry.setPHPOverride(params.version, for: projectID) }
                if !mutating { return (.init(id: request.id, result: .projectPHP(try await projectPHPSelection(project))), true) }
                let failureDetail: String?
                do {
                    _ = try await activate(project: project)
                    let verified = try await projectEnvironmentReport(for: project)
                    var problems: [String] = []
                    if verified.observed.php.resolutionState != .resolved {
                        let overrideText = verified.observed.php.overrideVersion ?? "none"
                        let defaultText = verified.observed.php.defaultVersion ?? "none"
                        problems.append("the effective PHP runtime did not resolve (state: \(verified.observed.php.resolvedState), override: \(overrideText), default: \(defaultText))")
                    }
                    if verified.observed.php.fpmHealth != "healthy" {
                        problems.append("PHP-FPM is not healthy (health: \(verified.observed.php.fpmHealth))")
                    }
                    for target in verified.routeTargets where target.disposition != .satisfied {
                        problems.append(target.reason ?? "a project route is not satisfied")
                    }
                    failureDetail = problems.isEmpty ? nil : problems.joined(separator: "; ")
                } catch {
                    failureDetail = error.localizedDescription
                }
                if let failureDetail {
                    let detailSentence = failureDetail.hasSuffix(".") ? String(failureDetail.dropLast()) : failureDetail
                    do {
                        try await registry.setPHPOverride(previous, for: projectID)
                    } catch {
                        throw IPCErrorPayload(code: .invalidRequest, message: "The PHP selection was not verified (\(detailSentence)), and rolling back to the previous selection also failed: \(error.localizedDescription). Run ‘val isolated’ to check the saved selection before retrying.")
                    }
                    throw IPCErrorPayload(code: .invalidRequest, message: "PHP selection was rolled back because \(detailSentence). The previous PHP selection was restored.")
                }
                return (.init(id: request.id, result: .projectPHP(try await projectPHPSelection(project))), true)
            case .projectPHPSelections:
                let projects = try await registry.linkedProjects()
                let overrides = try await registry.phpOverrides()
                let snapshot = php?.selectionSnapshot()
                let inspector = ProjectEnvironmentInspector()
                let selections = projects.filter { $0.availability == .available }.map { project in
                    let observed = inspector.observePHP(
                        phpPackages: snapshot?.packages ?? [],
                        phpStatuses: snapshot?.statuses ?? [],
                        phpDefault: snapshot?.defaultVersion,
                        phpOverride: project.id.flatMap { overrides[$0] },
                        invalidPHPVersions: snapshot?.invalidVersions ?? []
                    )
                    return projectPHPSelection(project, observed: observed)
                }
                return (.init(id: request.id, result: .projectPHPSelections(.init(selections: selections))), true)
            case .pathPark:
                let params = try request.params?.decode(ParkPathRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Park parameters are required.") }()
                let path = try await registry.parkWithCreation(path: params.path, workingDirectory: params.workingDirectory)
                logger.info("Path parked: \(path.path.rootPath.string, privacy: .public)")
                let summary = try await reconcileParkedProjectRoutes()
                return (.init(id: request.id, result: .parkedPathMutation(.init(path: .init(path.path), created: path.created, reconciliation: summary))), true)
            case .pathUnpark:
                let params = try request.params?.decode(UnparkPathRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Unpark parameters are required.") }()
                let canonical = CanonicalPathService().canonicalize(params.path, relativeTo: params.workingDirectory).string
                let summary = try await removeParkOwnedRoutes(parentPath: canonical)
                try await registry.unpark(path: params.path, workingDirectory: params.workingDirectory)
                await refreshParkRouteMonitor()
                logger.info("Path unparked")
                return (.init(id: request.id, result: .parkedPathMutation(.init(path: nil, created: false, reconciliation: summary))), true)
            case .pathList:
                return (.init(id: request.id, result: .parkedPathList(.init(paths: try await registry.parkedPaths().map(ParkedPathWire.init)))), true)
            case .phpVersions:
                let module = try phpModule(); return (.init(id: request.id, result: .phpVersions(.init(available: (try? module.availableVersions()) ?? [], installed: module.installedVersions().map(PHPPackageWire.init), default: module.defaultVersion()))), true)
            case .phpCatalog:
                let module = try phpModule()
                await Task.detached {
                    try? module.refreshCatalogIfNeeded()
                    module.refreshOfficialReleaseAdvisories(force: false)
                }.value
                return (.init(id: request.id, result: .phpCatalog(.init(catalog: try await phpCatalog(module)))), true)
            case .phpCatalogSnapshot:
                return (.init(id: request.id, result: .phpCatalog(.init(catalog: try await phpCatalog(phpModule())))), true)
            case .phpCatalogCheck:
                let module = try phpModule(); try await Task.detached {
                    let providerCheck = Result { try module.checkCatalogNow() }
                    module.refreshOfficialReleaseAdvisories(force: true)
                    try providerCheck.get()
                }.value; return (.init(id: request.id, result: .phpCatalog(.init(catalog: try await phpCatalog(module)))), true)
            case .phpInstall:
                let module = try phpModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP version is required.") }(); _ = try await withPHPPackageOperation {
                    return try await Task.detached { try module.install(requestedVersion: params.version) }.value
                }; return (.init(id: request.id, result: .phpVersions(.init(available: (try? module.availableVersions()) ?? [], installed: module.installedVersions().map(PHPPackageWire.init), default: module.defaultVersion()))), true)
            case .phpUpdate:
                let module = try phpModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP version is required.") }()

                let result = try await withPHPPackageOperation {
                    try await self.performPHPUpdate(module: module, params: params)
                }
                return (.init(id: request.id, result: .phpUpdateResult(result)), true)
            case .phpRemove:
                let module = try phpModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP version is required.") }();
                var dependencies = [String]()
                for project in try await registry.linkedProjects() { if let id = project.id, try await registry.phpOverride(for: id) == params.version { dependencies.append(project.name) } }
                if !dependencies.isEmpty { throw IPCErrorPayload(code: .invalidRequest, message: "PHP \(params.version) is required by linked project(s): \(dependencies.joined(separator: ", ")). Clear those project overrides first.") }
                try await withPHPPackageOperation { try await Task.detached { try module.remove(requestedVersion: params.version) }.value }
                try serviceIntents.set("php:\(params.version)", enabled: false)
                let socketIssues = await reresolvePHPSockets()
                if !socketIssues.isEmpty { logger.warning("PHP socket re-resolution after removing \(params.version, privacy: .public) reported: \(socketIssues.joined(separator: "; "), privacy: .public)") }
                return (.init(id: request.id, result: .phpVersions(.init(available: (try? module.availableVersions()) ?? [], installed: module.installedVersions().map(PHPPackageWire.init), default: module.defaultVersion()))), true)
            case .phpOperation:
                let module = try phpModule(); return (.init(id: request.id, result: .phpOperation(.init(operation: module.operationState()))), true)
            case .phpDefaultSet:
                let module = try phpModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP version is required.") }()
                let result = try await withPHPPackageOperation { try await self.selectDefaultAndReconcile(module: module, version: params.version) }
                return (.init(id: request.id, result: .phpDefaultSelection(result)), true)
            case .phpUse:
                let module = try phpModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP version is required.") }()
                let exact = try module.resolveEligible(params.version).version
                _ = try await withPHPPackageOperation { try await self.selectDefaultAndReconcile(module: module, version: exact) }
                return (.init(id: request.id, result: .phpVersions(.init(available: (try? module.availableVersions()) ?? [], installed: module.installedVersions().map(PHPPackageWire.init), default: module.defaultVersion()))), true)
            case .phpExec:
                let module = try phpModule(); let params = try request.params?.decode(PHPExecRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP execution parameters are required.") }(); let result = try module.exec(requestedVersion: params.version, workingDirectory: params.workingDirectory, arguments: params.arguments); return (.init(id: request.id, result: .phpExec(.init(exitStatus: result.status, output: result.output))), true)
            case .phpResolve:
                let params = try request.params?.decode(PHPResolveRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP resolution requires the current working directory.") }()
                return (.init(id: request.id, result: .phpResolve(try await phpExecutableResolution(workingDirectory: params.workingDirectory))), true)
            case .phpStart:
                let module = try phpModule()
                let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP version is required.") }()
                let status = try await withPHPPackageOperation {
                    try await Task.detached { try module.start(requestedVersion: params.version) }.value
                }
                if status.state == .running { try serviceIntents.set("php:\(params.version)", enabled: true) }
                return (.init(id: request.id, result: .phpStatus(.init(status: status))), true)
            case .phpStop:
                let module = try phpModule()
                let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP version is required.") }()
                let status = try await withPHPPackageOperation {
                    try await Task.detached { try module.stop(requestedVersion: params.version) }.value
                }
                if status.state == .stopped { try serviceIntents.set("php:\(params.version)", enabled: false) }
                return (.init(id: request.id, result: .phpStatus(.init(status: status))), true)
            case .phpStatus:
                let module = try phpModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP version is required.") }(); return (.init(id: request.id, result: .phpStatus(.init(status: try module.status(requestedVersion: params.version)))), true)
            case .phpConfiguration:
                let module = try phpModule(); return (.init(id: request.id, result: .phpConfiguration(phpConfigurationWire(try module.configuration()))), true)
            case .phpConfigurationUpdate:
                let module = try phpModule(); let params = try request.params?.decode(PHPConfigurationUpdateRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "PHP configuration settings are required.") }()
                let settings = params.settings.map { PHPManagedSettings(uploadLimitMB: $0.uploadLimitMB, memoryLimitMB: $0.memoryLimitMB, maxExecutionTimeSeconds: $0.maxExecutionTimeSeconds, maxInputVariables: $0.maxInputVariables, postLimitMB: $0.postLimitMB, xdebugMode: $0.xdebugMode, xdebugClientPort: $0.xdebugClientPort) }
                if let xdebugEnabled = params.xdebugEnabled {
                    guard settings == nil, let version = params.version else { throw IPCErrorPayload(code: .invalidRequest, message: "An Xdebug update requires one PHP version and no settings changes.") }
                    let snapshot = try await withPHPPackageOperation {
                        try await Task.detached { try module.updateXdebug(version: version, enabled: xdebugEnabled) }.value
                    }
                    return (.init(id: request.id, result: .phpConfiguration(phpConfigurationWire(snapshot))), true)
                }
                let snapshot = try await withPHPPackageOperation {
                    try await Task.detached { try module.updateConfiguration(version: params.version, settings: settings) }.value
                }
                return (.init(id: request.id, result: .phpConfiguration(phpConfigurationWire(snapshot))), true)
            case .mysqlVersions:
                let module = try mysqlModule(); return (.init(id: request.id, result: .mysqlVersions(.init(mysql: .init(available: module.availableVersions(), installed: module.installedVersions().map(MySQLPackageWire.init), default: module.selectedVersion())))), true)
            case .mysqlInstall:
                let module = try mysqlModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MySQL version is required.") }(); _ = try module.install(requestedVersion: params.version); return (.init(id: request.id, result: .mysqlVersions(.init(mysql: .init(available: module.availableVersions(), installed: module.installedVersions().map(MySQLPackageWire.init), default: module.selectedVersion())))), true)
            case .mysqlRemove:
                let module = try mysqlModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MySQL version is required.") }()
                guard module.installedVersions().contains(where: { $0.version == params.version }) else { throw IPCErrorPayload(code: .invalidRequest, message: "Core could not verify ownership of MySQL \(params.version); no service or files were changed.") }
                let singletonID = ServiceInstanceID(kind: .mysql, name: try ProjectInstanceName("default"))
                let installed = try projectServiceBindings.removeSingletonAfterSuccessfulAction(for: singletonID, packageIdentifier: "mysql-\(params.version)") {
                    try serviceIntents.set("mysql", enabled: false)
                    _ = try module.stop()
                    return try module.remove(requestedVersion: params.version)
                }
                return (.init(id: request.id, result: .mysqlVersions(.init(mysql: .init(available: module.availableVersions(), installed: installed.map(MySQLPackageWire.init), default: module.selectedVersion())))), true)
            case .mysqlUse:
                let module = try mysqlModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MySQL version is required.") }(); let singletonID = ServiceInstanceID(kind: .mysql, name: try ProjectInstanceName("default")); _ = try projectServiceBindings.withNoProjectClaims(for: singletonID) { try module.use(params.version) }; return (.init(id: request.id, result: .mysqlVersions(.init(mysql: .init(available: module.availableVersions(), installed: module.installedVersions().map(MySQLPackageWire.init), default: module.selectedVersion())))), true)
            case .mysqlInitialize:
                let module = try mysqlModule(); try module.initialize(); return (.init(id: request.id, result: .mysqlStatus(.init(mysql: module.status()))), true)
            case .mysqlStart:
                let module = try mysqlModule(); try serviceIntents.set("mysql", enabled: true); return (.init(id: request.id, result: .mysqlStatus(.init(mysql: try module.start()))), true)
            case .mysqlStop:
                let module = try mysqlModule(); try serviceIntents.set("mysql", enabled: false); return (.init(id: request.id, result: .mysqlStatus(.init(mysql: try module.stop()))), true)
            case .mysqlStatus:
                let module = try mysqlModule(); return (.init(id: request.id, result: .mysqlStatus(.init(mysql: module.status()))), true)
            case .mailpitVersions:
                let module = try mailpitModule(); return (.init(id: request.id, result: .mailpitVersions(.init(mailpit: .init(available: module.availableVersions(), installed: module.installedVersions().map(MailpitPackageWire.init))))), true)
            case .mailpitInstall:
                let module = try mailpitModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Mailpit version is required.") }(); _ = try module.install(requestedVersion: params.version); return (.init(id: request.id, result: .mailpitVersions(.init(mailpit: .init(available: module.availableVersions(), installed: module.installedVersions().map(MailpitPackageWire.init))))), true)
            case .mailpitRemove:
                let module = try mailpitModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Mailpit version is required.") }()
                guard module.installedVersions().contains(where: { $0.version == params.version }) else { throw IPCErrorPayload(code: .invalidRequest, message: "Core could not verify ownership of Mailpit \(params.version); no service or files were changed.") }
                let singletonID = ServiceInstanceID(kind: .mailpit, name: try ProjectInstanceName("default"))
                let installed = try projectServiceBindings.removeSingletonAfterSuccessfulAction(for: singletonID, packageIdentifier: "mailpit-\(params.version)") {
                    try serviceIntents.set("mailpit", enabled: false)
                    _ = try module.stop()
                    return try module.remove(requestedVersion: params.version)
                }
                return (.init(id: request.id, result: .mailpitVersions(.init(mailpit: .init(available: module.availableVersions(), installed: installed.map(MailpitPackageWire.init))))), true)
            case .mailpitStart:
                let module = try mailpitModule(); try serviceIntents.set("mailpit", enabled: true); return (.init(id: request.id, result: .mailpitStatus(.init(mailpit: try module.start()))), true)
            case .mailpitStop:
                let module = try mailpitModule(); try serviceIntents.set("mailpit", enabled: false); return (.init(id: request.id, result: .mailpitStatus(.init(mailpit: try module.stop()))), true)
            case .mailpitStatus:
                let module = try mailpitModule(); return (.init(id: request.id, result: .mailpitStatus(.init(mailpit: module.status()))), true)
            case .caddyVersions:
                let module = try caddyModule(); return (.init(id: request.id, result: .caddyVersions(.init(caddy: .init(available: module.availableVersions(), installed: module.installedVersions().map(CaddyPackageWire.init))))), true)
            case .caddyInstall:
                let module = try caddyModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Caddy version is required.") }()
                do { _ = try module.install(requestedVersion: params.version) } catch let error as CaddyModuleError { throw IPCErrorPayload(code: .invalidRequest, message: caddyInstallErrorMessage(error)) }
                return (.init(id: request.id, result: .caddyVersions(.init(caddy: .init(available: module.availableVersions(), installed: module.installedVersions().map(CaddyPackageWire.init))))), true)
            case .postgresqlInstall:
                guard let postgresql else { throw IPCErrorPayload(code: .internalError, message: "PostgreSQL package installation is unavailable because no verified package root was injected.") }
                let packageIdentifier = try await installPostgreSQL(postgresql); return (.init(id: request.id, result: .postgresqlInstall(.init(packageIdentifier: packageIdentifier))), true)
            case .valkeyInstall:
                guard let valkey else { throw IPCErrorPayload(code: .internalError, message: "Valkey package installation is unavailable because no verified package root was injected.") }
                let packageIdentifier = try await installValkey(valkey); return (.init(id: request.id, result: .postgresqlInstall(.init(packageIdentifier: packageIdentifier))), true)
            case .meilisearchInstall:
                let module = try meilisearchModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Meilisearch version is required.") }(); _ = try module.install(requestedVersion: params.version); return (.init(id: request.id, result: .meilisearchStatus(.init(meilisearch: module.status()))), true)
            case .meilisearchRemove:
                let module = try meilisearchModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Meilisearch version is required.") }()
                guard module.installedVersions().contains(where: { $0.version == params.version }) else { throw IPCErrorPayload(code: .invalidRequest, message: "Core could not verify ownership of Meilisearch \(params.version); no service or files were changed.") }
                _ = try module.stop()
                _ = try module.remove(requestedVersion: params.version)
                return (.init(id: request.id, result: .meilisearchStatus(.init(meilisearch: module.status()))), true)
            case .meilisearchStart:
                let module = try meilisearchModule(); return (.init(id: request.id, result: .meilisearchStatus(.init(meilisearch: try module.start()))), true)
            case .meilisearchStop:
                let module = try meilisearchModule(); return (.init(id: request.id, result: .meilisearchStatus(.init(meilisearch: try module.stop()))), true)
            case .meilisearchStatus:
                let module = try meilisearchModule(); return (.init(id: request.id, result: .meilisearchStatus(.init(meilisearch: module.status()))), true)
            case .mariaDBInstall:
                let module = try mariaDBModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MariaDB version is required.") }(); _ = try module.install(requestedVersion: params.version); return (.init(id: request.id, result: .mariaDBStatus(.init(mariadb: module.status()))), true)
            case .mariaDBRemove:
                let module = try mariaDBModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MariaDB version is required.") }()
                guard module.installedVersions().contains(where: { $0.version == params.version }) else { throw IPCErrorPayload(code: .invalidRequest, message: "Core could not verify ownership of MariaDB \(params.version); no service or files were changed.") }
                _ = try module.stop(); _ = try module.remove(requestedVersion: params.version)
                return (.init(id: request.id, result: .mariaDBStatus(.init(mariadb: module.status()))), true)
            case .mariaDBStart:
                let module = try mariaDBModule(); return (.init(id: request.id, result: .mariaDBStatus(.init(mariadb: try module.start()))), true)
            case .mariaDBStop:
                let module = try mariaDBModule(); return (.init(id: request.id, result: .mariaDBStatus(.init(mariadb: try module.stop()))), true)
            case .mariaDBStatus:
                let module = try mariaDBModule(); return (.init(id: request.id, result: .mariaDBStatus(.init(mariadb: module.status()))), true)
            case .minioInstall:
                let module = try minioModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MinIO version is required.") }(); _ = try await installMinIO(module, version: params.version); return (.init(id: request.id, result: .minioStatus(.init(minio: module.status()))), true)
            case .minioRemove:
                guard !minioInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the MinIO source build to finish before removing the package.") }
                let module = try minioModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MinIO version is required.") }()
                guard module.installedVersions().contains(where: { $0.version == params.version }) else { throw IPCErrorPayload(code: .invalidRequest, message: "Core could not verify ownership of MinIO \(params.version); no service or files were changed.") }
                _ = try module.stop(); _ = try module.remove(requestedVersion: params.version)
                return (.init(id: request.id, result: .minioStatus(.init(minio: module.status()))), true)
            case .minioStart:
                guard !minioInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the MinIO source build to finish before starting the service.") }
                let module = try minioModule(); return (.init(id: request.id, result: .minioStatus(.init(minio: try module.start()))), true)
            case .minioStop:
                guard !minioInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the MinIO source build to finish before stopping the service.") }
                let module = try minioModule(); return (.init(id: request.id, result: .minioStatus(.init(minio: try module.stop()))), true)
            case .minioStatus:
                let module = try minioModule(); return (.init(id: request.id, result: .minioStatus(.init(minio: module.status()))), true)
            case .typesenseInstall:
                let module = try typesenseModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Typesense version is required.") }(); _ = try await installTypesense(module, version: params.version); return (.init(id: request.id, result: .typesenseStatus(.init(typesense: module.status()))), true)
            case .typesenseRemove:
                guard !typesenseInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the Typesense download to finish before removing the package.") }
                let module = try typesenseModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Typesense version is required.") }()
                guard module.installedVersions().contains(where: { $0.version == params.version }) else { throw IPCErrorPayload(code: .invalidRequest, message: "Core could not verify ownership of Typesense \(params.version); no service or files were changed.") }
                _ = try module.stop(); _ = try module.remove(requestedVersion: params.version)
                return (.init(id: request.id, result: .typesenseStatus(.init(typesense: module.status()))), true)
            case .typesenseStart:
                guard !typesenseInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the Typesense download to finish before starting the service.") }
                let module = try typesenseModule(); return (.init(id: request.id, result: .typesenseStatus(.init(typesense: try module.start()))), true)
            case .typesenseStop:
                guard !typesenseInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the Typesense download to finish before stopping the service.") }
                let module = try typesenseModule(); return (.init(id: request.id, result: .typesenseStatus(.init(typesense: try module.stop()))), true)
            case .typesenseStatus:
                let module = try typesenseModule(); return (.init(id: request.id, result: .typesenseStatus(.init(typesense: module.status()))), true)
            case .mongoDBInstall:
                let module = try mongoDBModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MongoDB version is required.") }(); _ = try await installMongoDB(module, version: params.version); return (.init(id: request.id, result: .mongoDBStatus(.init(mongodb: module.status()))), true)
            case .mongoDBRemove:
                guard !mongoDBInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the MongoDB download to finish before removing the package.") }
                let module = try mongoDBModule(); let params = try request.params?.decode(PHPVersionRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "MongoDB version is required.") }()
                guard module.installedVersions().contains(where: { $0.version == params.version }) else { throw IPCErrorPayload(code: .invalidRequest, message: "Core could not verify ownership of MongoDB \(params.version); no service or files were changed.") }
                _ = try module.stop(); _ = try module.remove(requestedVersion: params.version)
                return (.init(id: request.id, result: .mongoDBStatus(.init(mongodb: module.status()))), true)
            case .mongoDBStart:
                guard !mongoDBInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the MongoDB download to finish before starting the service.") }
                let module = try mongoDBModule(); return (.init(id: request.id, result: .mongoDBStatus(.init(mongodb: try module.start()))), true)
            case .mongoDBStop:
                guard !mongoDBInstallInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for the MongoDB download to finish before stopping the service.") }
                let module = try mongoDBModule(); return (.init(id: request.id, result: .mongoDBStatus(.init(mongodb: try module.stop()))), true)
            case .mongoDBStatus:
                let module = try mongoDBModule(); return (.init(id: request.id, result: .mongoDBStatus(.init(mongodb: module.status()))), true)
            case .cloudflareTunnelStart:
                guard !cloudflareTunnelStartInFlight, !cloudflareTunnelStopInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "A Cloudflare Quick Tunnel operation is already in progress.") }
                let module = try cloudflareTunnelModule()
                let params = try request.params?.decode(CloudflareTunnelStartRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Project and route details are required to share a site.") }()
                cloudflareTunnelStartInFlight = true
                defer { cloudflareTunnelStartInFlight = false }
                guard let intent = routeIntents[params.routeID], intent.projectPath == params.projectPath, let projectID = intent.projectID,
                      let project = try await registry.linkedProject(id: ProjectID(rawValue: projectID)), project.rootPath.string == params.projectPath,
                      project.availability == .available else { throw IPCErrorPayload(code: .invalidRequest, message: "This route is not owned by the selected available project.") }
                let report = try await projectEnvironmentReport(for: project)
                guard let origin = report.usableSiteURL, origin.host?.caseInsensitiveCompare(intent.route.hostname) == .orderedSame else {
                    throw IPCErrorPayload(code: .invalidRequest, message: "The selected project site is not currently healthy and ready to share.")
                }
                let tunnel = try await Task.detached(priority: .userInitiated) { try module.start(projectPath: params.projectPath, origin: origin, allowedEmails: params.allowedEmails) }.value
                return (.init(id: request.id, result: .cloudflareTunnelStatus(.init(tunnel: tunnel))), true)
            case .cloudflareTunnelStop:
                guard !cloudflareTunnelStartInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Wait for Cloudflare Quick Tunnel startup to finish before stopping it.") }
                guard !cloudflareTunnelStopInFlight else { throw IPCErrorPayload(code: .invalidRequest, message: "Cloudflare Quick Tunnel shutdown is already in progress.") }
                let module = try cloudflareTunnelModule()
                cloudflareTunnelStopInFlight = true
                defer { cloudflareTunnelStopInFlight = false }
                let tunnel = try await Task.detached(priority: .userInitiated) { try module.stop() }.value
                return (.init(id: request.id, result: .cloudflareTunnelStatus(.init(tunnel: tunnel))), true)
            case .cloudflareTunnelStatus:
                let module = try cloudflareTunnelModule()
                return (.init(id: request.id, result: .cloudflareTunnelStatus(.init(tunnel: module.status()))), true)
            case .routingStatus:
                return (.init(id: request.id, result: .routingStatus(.init(router: await router.status()))), true)
            case .routingStart:
                try serviceIntents.set("caddy", enabled: true); try await router.start(); try await router.reconcile(routes: servedRoutes); _ = try await completeProxyDeletionsIfConverged(); return (.init(id: request.id, result: .routingStatus(.init(router: await router.status()))), true)
            case .routingStop:
                try serviceIntents.set("caddy", enabled: false); try await router.stop(); return (.init(id: request.id, result: .routingStatus(.init(router: await router.status()))), true)
            case .routeList:
                return (.init(id: request.id, result: .routeList(.init(routes: routeIntents.values.sorted { $0.route.hostname < $1.route.hostname }))), true)
            case .localProxyList:
                return (.init(id: request.id, result: .localProxyList(.init(proxies: try await localProxyList()))), true)
            case .localProxyAdd:
                guard let params = try request.params?.decode(LocalProxyCreateRequest.self) else { throw IPCErrorPayload(code: .invalidRequest, message: "Proxy hostname and upstream URL are required.") }
                return (.init(id: request.id, result: .localProxyMutation(try await createLocalProxy(hostname: params.hostname, upstreamURL: params.upstreamURL))), true)
            case .localProxyRemove:
                guard let params = try request.params?.decode(LocalProxyRemoveRequest.self) else { throw IPCErrorPayload(code: .invalidRequest, message: "A proxy hostname is required.") }
                try await removeLocalProxy(hostname: params.hostname)
                return (.init(id: request.id, result: .localProxyList(.init(proxies: try await localProxyList()))), true)
            case .routeObservedList:
                let status = await router.status()
                guard status.state == .running, status.health == .healthy else {
                    return (.init(id: request.id, result: .routeObservedList(.init(observedRoutes: nil, unavailableReason: "Router is not observed healthy."))), true)
                }
                do {
                    let observed = try await router.observedRoutes()
                    return (.init(id: request.id, result: .routeObservedList(.init(observedRoutes: observed.sorted { $0.hostname < $1.hostname }))), true)
                } catch {
                    return (.init(id: request.id, result: .routeObservedList(.init(observedRoutes: nil, unavailableReason: "Router routes could not be observed."))), true)
                }
            case .routeAdd:
                guard let repository = routeRepository else { throw IPCErrorPayload(code: .internalError, message: "Route persistence is unavailable.") }
                let intent = try request.params?.decode(RouteIntent.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Route parameters are required.") }()
                let validated = try intent.route.validated()
                var projectPath = intent.projectPath
                if let projectID = intent.projectID {
                    guard let project = try await registry.linkedProject(id: ProjectID(rawValue: projectID)) else { throw IPCErrorPayload(code: .invalidRequest, message: "Route project identity is not a registered M1 project.") }
                    projectPath = projectPath ?? project.rootPath.string
                }
                let normalized = RouteIntent(route: validated, projectID: intent.projectID, projectPath: projectPath)
                let proxyOwnerships = try localProxyRepository?.list() ?? []
                if proxyOwnerships.contains(where: { $0.routeID == validated.id }) {
                    throw IPCErrorPayload(code: .invalidRequest, message: "This route is explicitly owned by a local proxy. Manage it with ‘val proxy’.")
                }
                if proxyOwnerships.contains(where: { $0.route.hostname == validated.hostname }) {
                    throw IPCErrorPayload(code: .invalidRequest, message: "Hostname \(validated.hostname) has a pending local-proxy ownership record; resolve that proxy operation before adding another route.")
                }
                if let conflict = routeIntents.values.first(where: { $0.route.id != validated.id && $0.route.hostname == validated.hostname }) {
                    throw IPCErrorPayload(code: .invalidRequest, message: "Hostname \(validated.hostname) is already owned by route \(conflict.route.id); no route was changed.")
                }
                try repository.upsert(normalized); routeIntents[validated.id] = normalized
                if (await router.status()).state == .running { try await router.reconcile(routes: servedRoutes) }
                return (.init(id: request.id, result: .routeMutation(normalized)), true)
            case .routeRemove:
                guard let repository = routeRepository else { throw IPCErrorPayload(code: .internalError, message: "Route persistence is unavailable.") }
                let params = try request.params?.decode(RouteRemoveRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Route ID is required.") }()
                guard routeIntents[params.id] != nil else { throw RouterError.routeNotFound(params.id) }
                if try localProxyRepository?.list().contains(where: { $0.routeID == params.id }) == true {
                    throw IPCErrorPayload(code: .invalidRequest, message: "Route \(params.id) is explicitly owned by a local proxy; remove it with ‘val proxy remove <hostname>’.")
                }
                try repository.remove(id: params.id); routeIntents.removeValue(forKey: params.id)
                if (await router.status()).state == .running { try await router.reconcile(routes: servedRoutes) }
                return (.init(id: request.id, result: .routeList(.init(routes: routeIntents.values.sorted { $0.route.hostname < $1.route.hostname }))), true)
            case .routeProjectAssociationAttach:
                guard let repository = routeRepository else { throw IPCErrorPayload(code: .internalError, message: "Route persistence is unavailable.") }
                let params = try request.params?.decode(RouteProjectAssociationRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Route association parameters are required.") }()
                guard let intent = routeIntents[params.routeID] else { throw IPCErrorPayload(code: .invalidRequest, message: "The requested route does not exist.") }
                if try localProxyRepository?.list().contains(where: { $0.routeID == params.routeID }) == true {
                    throw IPCErrorPayload(code: .invalidRequest, message: "A local-proxy route cannot be associated with a project.")
                }
                guard let project = try await registry.linkedProject(id: params.projectID) else { throw IPCErrorPayload(code: .invalidRequest, message: "Route association requires a registered linked project.") }
                if intent.projectID == params.projectID.rawValue {
                    return (.init(id: request.id, result: .routeAssociation(.init(route: intent, state: .satisfied))), true)
                }
                guard intent.projectID == nil else { throw IPCErrorPayload(code: .invalidRequest, message: "The route is already associated with another project.") }
                let report = try await projectEnvironmentReport(for: project)
                guard report.observed.route.associationState == .safelyAssociable else {
                    throw IPCErrorPayload(code: .invalidRequest, message: report.observed.route.mutationAuthorityReason)
                }
                guard report.observed.route.hostname == intent.route.hostname || report.observed.route.hostname == nil else {
                    throw IPCErrorPayload(code: .invalidRequest, message: "The requested route is not the route identified by the current project evidence.")
                }
                let path = project.rootPath.string
                try repository.associateMetadata(id: params.routeID, projectID: params.projectID.rawValue, projectPath: path)
                let associated = RouteIntent(route: intent.route, projectID: params.projectID.rawValue, projectPath: path)
                routeIntents[params.routeID] = associated
                return (.init(id: request.id, result: .routeAssociation(.init(route: associated, state: .associated))), true)
            case .routePHPTargetUpdate:
                let params = try request.params?.decode(RoutePHPTargetUpdateRequest.self) ?? { throw IPCErrorPayload(code: .invalidRequest, message: "Route target update parameters are required.") }()
                let result = try await updatePHPTarget(projectID: params.projectID, routeID: params.routeID, expectedCurrentSocket: params.expectedCurrentSocket)
                return (.init(id: request.id, result: .routePHPTargetUpdate(result)), true)
            case .dnsStatus:
                let value = await dns.status()
                return (.init(id: request.id, result: .dnsStatus(.init(dns: value))), true)
            case .dnsInstall:
                let params = try request.params?.decode(DNSInstallRequest.self) ?? .init()
                try serviceIntents.set("dns", enabled: true); return (.init(id: request.id, result: .dnsStatus(.init(dns: try await dns.install(takeover: params.takeover)))), true)
            case .dnsRemove:
                try serviceIntents.set("dns", enabled: false); return (.init(id: request.id, result: .dnsStatus(.init(dns: try await dns.remove()))), true)
            case .tlsStatus:
                return (.init(id: request.id, result: .tlsStatus(.init(tls: await tls.status()))), true)
            case .tlsInstall:
                return (.init(id: request.id, result: .tlsStatus(.init(tls: try await tls.install()))), true)
            case .tlsRemove:
                return (.init(id: request.id, result: .tlsStatus(.init(tls: try await tls.remove()))), true)
            case .tlsTrustLocalCA:
                return (.init(id: request.id, result: .tlsTrust(.init(result: try await tls.trustLocalCA()))), true)
            case .tlsRemoveLocalCATrust:
                return (.init(id: request.id, result: .tlsTrust(.init(result: try await tls.removeLocalCATrust()))), true)
            case .portsStatus:
                return (.init(id: request.id, result: .portsStatus(.init(ports: await ports.status()))), true)
            case .logsCatalog:
                return (.init(id: request.id, result: .logsCatalog(.init(logs: logs.list()))), true)
            case .logsTail:
                guard case .logsTail(let params)? = request.params else { throw IPCErrorPayload(code: .invalidRequest, message: "A log ID and line count are required.") }
                return (.init(id: request.id, result: .logsTail(.init(tail: try logs.tail(id: params.id, lines: params.lines)))), true)
            case .logsFollow:
                guard case .logsTail(let params)? = request.params else { throw IPCErrorPayload(code: .invalidRequest, message: "A log ID and line count are required.") }
                return (.init(id: request.id, result: .logsTail(.init(tail: try logs.follow(id: params.id, lines: params.lines, cursor: params.cursor)))), true)
            case .logsProjectSources:
                guard case .logsProjectSources(let params)? = request.params else { throw IPCErrorPayload(code: .invalidRequest, message: "A project path is required.") }
                let project = try await projectForLogSource(path: params.projectPath)
                let framework = ProjectFrameworkDetector().inspect(root: project.rootPath.url).framework
                let isLaravel = framework == "Laravel" || framework.hasPrefix("Laravel ")
                let entries = try logs.projectSources(projectPath: project.rootPath.string, projectName: project.name, laravel: isLaravel)
                return (.init(id: request.id, result: .projectLogs(.init(projectLogs: entries))), true)
            case .logsProjectSource:
                guard case .logsProjectSource(let params)? = request.params else { throw IPCErrorPayload(code: .invalidRequest, message: "A project path and relative log path are required.") }
                let project = try await projectForLogSource(path: params.projectPath)
                let entry = try logs.projectSource(projectPath: project.rootPath.string, projectName: project.name, relativePath: params.relativePath)
                return (.init(id: request.id, result: .projectLogSource(.init(source: entry))), true)
            case .logsProjectTail:
                guard case .logsProjectTail(let params)? = request.params else { throw IPCErrorPayload(code: .invalidRequest, message: "A project path, relative log path, and line count are required.") }
                let project = try await projectForLogSource(path: params.projectPath)
                return (.init(id: request.id, result: .logsTail(.init(tail: try logs.projectTail(projectPath: project.rootPath.string, relativePath: params.relativePath, lines: params.lines)))), true)
            case .logsProjectFollow:
                guard case .logsProjectTail(let params)? = request.params else { throw IPCErrorPayload(code: .invalidRequest, message: "A project path, relative log path, and line count are required.") }
                let project = try await projectForLogSource(path: params.projectPath)
                return (.init(id: request.id, result: .logsTail(.init(tail: try logs.projectFollow(projectPath: project.rootPath.string, relativePath: params.relativePath, lines: params.lines, cursor: params.cursor)))), true)
            case .portsInstall:
                standardPortsLogger.info("IPC ports.install entered; persisting desired Standard Ports state ON")
                try serviceIntents.set("standard-ports", enabled: true)
                let status = try await ports.install()
                standardPortsLogger.info("IPC ports.install completed; status=\(status.state.rawValue, privacy: .public)")
                return (.init(id: request.id, result: .portsStatus(.init(ports: status))), true)
            case .portsRemove:
                try serviceIntents.set("standard-ports", enabled: false); return (.init(id: request.id, result: .portsStatus(.init(ports: try await ports.remove()))), true)
            case .handshake:
                fatalError("handled above")
            }
        } catch let error as PHPModuleError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as MySQLModuleError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as MailpitModuleError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as MeilisearchModuleError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as MariaDBModuleError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as MinIOModuleError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as TypesenseModuleError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as MongoDBModuleError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as ProjectRegistryError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as IPCErrorPayload {
            return (.init(id: request.id, error: error), true)
        } catch let error as CoreLogError {
            switch error {
            case .unknownLog(let id): return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Unknown Vaelen log ID '\(id)'. Run 'val logs' to list supported logs.")), true)
            case .invalidLineCount: return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Line count must be between 1 and \(CoreLogCatalog.maxLines).")), true)
            case .missing(let id): return (.init(id: request.id, error: .init(code: .logMissing, message: "Log '\(id)' is missing.")), true)
            case .unreadable(let id): return (.init(id: request.id, error: .init(code: .logUnreadable, message: "Log '\(id)' is unreadable.")), true)
            case .unsafePath(let id): return (.init(id: request.id, error: .init(code: .logUnsafePath, message: "Log '\(id)' resolves outside its approved source directory.")), true)
            }
        } catch let error as StandardPortsError {
            standardPortsLogger.error("IPC Standard Ports request returned an error payload: \(String(describing: error), privacy: .public)")
            switch error {
            case .helperUnavailable: return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Standard Local Ports require approval in Vaelen.app.")), true)
            case .authorizationRequired(let detail): return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Standard Ports authorization failed: \(detail)")), true)
            case .externalConflict(let detail): return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Standard Ports conflict: \(detail)")), true)
            case .ownershipMismatch: return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Standard Ports ownership mismatch: external state changed.")), true)
            case .incomplete(let detail): return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Standard Ports are incomplete and cannot be repaired automatically: \(detail)")), true)
            case .backendUnavailable: return (.init(id: request.id, error: .init(code: .invalidRequest, message: "Standard Ports require the backend router to be running.")), true)
            case .unavailable(let detail): return (.init(id: request.id, error: .init(code: .internalError, message: "Standard Ports are unavailable: \(detail)")), true)
            }
        } catch let error as TLSError {
            return (.init(id: request.id, error: map(error)), true)
        } catch let error as LocalProxyError {
            return (.init(id: request.id, error: .init(code: .invalidRequest, message: localProxyErrorMessage(error))), true)
        } catch let error as PostgreSQLServiceError {
            return (.init(id: request.id, error: .init(code: .invalidRequest, message: error.errorDescription ?? "PostgreSQL operation failed.")), true)
        } catch let error as ValkeyServiceError {
            return (.init(id: request.id, error: .init(code: .invalidRequest, message: error.errorDescription ?? "Valkey operation failed.")), true)
        } catch {
            logger.error("Registry operation failed: \(String(describing: error), privacy: .public)")
            return (.init(id: request.id, error: .init(code: .internalError, message: "Core operation failed: \(error)")), true)
        }
    }

    func updatePHPTarget(projectID: ProjectID, routeID: RouteID, expectedCurrentSocket: String) async throws -> RoutePHPTargetUpdateResult {
        guard let repository = routeRepository, let project = try await registry.linkedProject(id: projectID), project.registrationKind == .linked else { throw IPCErrorPayload(code: .invalidRequest, message: "Route target convergence requires a linked project.") }
        let report = try await projectEnvironmentReport(for: project)
        guard let observation = report.routeTargets.first(where: { $0.routeID == routeID }) else { throw IPCErrorPayload(code: .invalidRequest, message: "The route is not an eligible durable FastCGI route for this project.") }
        guard observation.persistedSocket == expectedCurrentSocket else { throw IPCErrorPayload(code: .invalidRequest, message: "The route target plan is stale; the persisted socket changed.") }
        if observation.disposition == .satisfied {
            return .init(observation: observation, state: .satisfied)
        }
        guard observation.disposition == .actionable || observation.disposition == .pending, let desiredSocket = observation.desiredSocket else { throw IPCErrorPayload(code: .invalidRequest, message: observation.reason ?? "Route target convergence is blocked.") }
        let currentIntent = routeIntents[routeID]
        guard currentIntent != nil else { throw IPCErrorPayload(code: .invalidRequest, message: "The route disappeared before target convergence.") }
        if currentIntent?.route.target.fastCGISocket != desiredSocket {
            guard observation.disposition == .actionable else { throw IPCErrorPayload(code: .invalidRequest, message: "The pending transition is not valid for the current route state.") }
            let updated = try repository.persistFastCGITargetTransition(id: routeID, projectID: projectID.rawValue, expectedSocket: observation.persistedSocket, desiredSocket: desiredSocket).intent
            routeIntents[routeID] = updated
        }
        do {
            guard (await router.status()).state == .running, (await router.status()).health == .healthy else { throw RouterError.notRunning }
            try await router.reconcile(routes: servedRoutes)
            let verifiedReport = try await projectEnvironmentReport(for: project)
            guard let verified = verifiedReport.routeTargets.first(where: { $0.routeID == routeID }), verified.disposition == .satisfied else {
                return .init(observation: verifiedReport.routeTargets.first(where: { $0.routeID == routeID }) ?? observation, state: .pending)
            }
            return .init(observation: verified, state: .updated)
        } catch {
            let pendingReport = try await projectEnvironmentReport(for: project)
            let pendingObservation = pendingReport.routeTargets.first(where: { $0.routeID == routeID }) ?? observation
            return .init(observation: pendingObservation, state: .pending)
        }
    }

    func map(_ error: MySQLModuleError) -> IPCErrorPayload {
        switch error {
        case .unsupportedVersion, .unsupportedArchitecture, .packageMissing, .notInitialized, .alreadyInitialized, .partialInitialization, .instanceVersionMismatch, .credentialsUnavailable:
            return .init(code: .invalidRequest, message: "MySQL operation rejected: \(error)")
        case .portConflict(let port): return .init(code: .invalidRequest, message: "MySQL port conflict on 127.0.0.1:\(port); external processes were not modified.")
        case .processIdentityMismatch: return .init(code: .invalidRequest, message: "MySQL process identity could not be verified; no process was signaled.")
        default: return .init(code: .internalError, message: "MySQL operation failed: \(error)")
        }
    }

    func projectForLogSource(path: String) async throws -> Project {
        let projects = try await registry.projectsList()
        guard let project = projects.first(where: { $0.rootPath.string == path && $0.availability == .available }) else {
            throw CoreLogError.unsafePath(path)
        }
        return project
    }

    func map(_ error: MailpitModuleError) -> IPCErrorPayload {
        switch error {
        case .unsupportedVersion, .packageMissing: return .init(code: .invalidRequest, message: "Mailpit operation rejected: \(error)")
        case .portConflict(let port): return .init(code: .invalidRequest, message: "Mailpit port conflict on 127.0.0.1:\(port); external processes were not modified.")
        case .processIdentityMismatch: return .init(code: .invalidRequest, message: "Mailpit process identity could not be verified; no process was signaled.")
        case .unhealthy(let detail): return .init(code: .invalidRequest, message: "Mailpit is unhealthy: \(detail)")
        default: return .init(code: .internalError, message: "Mailpit operation failed: \(error)")
        }
    }

    func map(_ error: MariaDBModuleError) -> IPCErrorPayload {
        switch error {
        case .unsupportedVersion, .unsupportedSystem, .packageMissing, .partialInitialization: return .init(code: .invalidRequest, message: "MariaDB operation rejected: \(error)")
        case .portConflict(let port): return .init(code: .invalidRequest, message: "MariaDB port conflict on 127.0.0.1:\(port); external processes were not modified.")
        case .processIdentityMismatch: return .init(code: .invalidRequest, message: "MariaDB process identity could not be verified; no process was signaled.")
        default: return .init(code: .internalError, message: "MariaDB operation failed: \(error)")
        }
    }
    func map(_ error: MeilisearchModuleError) -> IPCErrorPayload {
        switch error {
        case .unsupportedVersion, .packageMissing: return .init(code: .invalidRequest, message: "Meilisearch operation rejected: \(error)")
        case .portConflict(let port): return .init(code: .invalidRequest, message: "Meilisearch port conflict on 127.0.0.1:\(port); external processes were not modified.")
        case .processIdentityMismatch: return .init(code: .invalidRequest, message: "Meilisearch process identity could not be verified; no process was signaled.")
        case .unhealthy(let detail): return .init(code: .invalidRequest, message: "Meilisearch is unhealthy: \(detail)")
        default: return .init(code: .internalError, message: "Meilisearch operation failed: \(error)")
        }
    }
    func map(_ error: TypesenseModuleError) -> IPCErrorPayload {
        switch error {
        case .unsupportedVersion, .packageMissing: return .init(code: .invalidRequest, message: "Typesense operation rejected: \(error)")
        case .portConflict(let port): return .init(code: .invalidRequest, message: "Typesense port conflict on 127.0.0.1:\(port); external processes were not modified.")
        case .processIdentityMismatch: return .init(code: .invalidRequest, message: "Typesense process identity could not be verified; no process was signaled.")
        case .unhealthy(let detail): return .init(code: .invalidRequest, message: "Typesense is unhealthy: \(detail)")
        default: return .init(code: .internalError, message: "Typesense operation failed: \(error)")
        }
    }
    func map(_ error: MongoDBModuleError) -> IPCErrorPayload {
        switch error {
        case .unsupportedVersion, .packageMissing: return .init(code: .invalidRequest, message: "MongoDB operation rejected: \(error)")
        case .portConflict(let port): return .init(code: .invalidRequest, message: "MongoDB port conflict on 127.0.0.1:\(port); external processes were not modified.")
        case .processIdentityMismatch: return .init(code: .invalidRequest, message: "MongoDB process identity could not be verified; no process was signaled.")
        case .unhealthy(let detail): return .init(code: .invalidRequest, message: "MongoDB is unhealthy: \(detail)")
        default: return .init(code: .internalError, message: "MongoDB operation failed: \(error)")
        }
    }
    func map(_ error: MinIOModuleError) -> IPCErrorPayload {
        switch error {
        case .unsupportedVersion, .unsupportedSystem, .packageMissing: return .init(code: .invalidRequest, message: "MinIO operation rejected: \(error)")
        case .portConflict(let port): return .init(code: .invalidRequest, message: "MinIO port conflict on 127.0.0.1:\(port); external processes were not modified.")
        case .processIdentityMismatch: return .init(code: .invalidRequest, message: "MinIO process identity could not be verified; no process was signaled.")
        case .unhealthy(let detail): return .init(code: .invalidRequest, message: "MinIO is unhealthy: \(detail)")
        default: return .init(code: .internalError, message: "MinIO operation failed: \(error)")
        }
    }

    func map(_ error: TLSError) -> IPCErrorPayload {
        switch error {
        case .ownershipMismatch: return .init(code: .tlsIdentityMismatch, message: error.localizedDescription)
        case .keyCertificateMismatch: return .init(code: .tlsKeyCertificateMismatch, message: error.localizedDescription)
        case .trustProvenanceUnavailable: return .init(code: .tlsOwnershipUnavailable, message: error.localizedDescription)
        case .trustSettingsMismatch: return .init(code: .tlsRemovalBlocked, message: error.localizedDescription)
        case .trustSettingsUnsupported: return .init(code: .tlsTrustSettingsUnsupported, message: error.localizedDescription)
        case .trustObservationFailed: return .init(code: .tlsObservationFailed, message: error.localizedDescription)
        case .trustRemovalUnverified, .keychain, .certificate, .unavailable, .unsupportedHostname:
            return .init(code: .tlsTrustOperationFailed, message: error.localizedDescription)
        }
    }

    func map(_ error: ProjectRegistryError) -> IPCErrorPayload {
        switch error {
        case .pathUnavailable(.notDirectory): return .init(code: .pathNotDirectory, message: "The path is not a directory.")
        case .pathUnavailable(.missing): return .init(code: .pathNotFound, message: "The path does not exist.")
        case .pathUnavailable(.unreadable): return .init(code: .pathUnreadable, message: "The path is not readable.")
        case .pathUnavailable: return .init(code: .pathNotFound, message: "The path is unavailable.")
        case .projectNotFound: return .init(code: .projectNotFound, message: "Project registration was not found.")
        case .projectNameAmbiguous: return .init(code: .projectNameAmbiguous, message: "Project name is ambiguous.")
        case .projectNameConflict: return .init(code: .projectNameConflict, message: "Project name is already in use.")
        case .invalidName: return .init(code: .invalidRequest, message: "Project name is invalid.")
        case .parkedPathNotFound: return .init(code: .parkedPathNotFound, message: "Parked path was not found.")
        }
    }
}
