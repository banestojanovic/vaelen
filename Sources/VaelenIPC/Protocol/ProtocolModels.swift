import Foundation
import VaelenCore

public enum ProtocolVersion: Int, Codable, Sendable {
    case v1 = 1
}

public enum IPCCompatibility {

    public static let schemaVersion = 14
}

public struct ClientIdentity: Codable, Equatable, Sendable {
    public let name: String
    public let version: String
    public let schemaCompatibilityVersion: Int?
    public let buildIdentity: String?
    public init(name: String, version: String, schemaCompatibilityVersion: Int? = nil, buildIdentity: String? = nil) {
        self.name = name; self.version = version; self.schemaCompatibilityVersion = schemaCompatibilityVersion; self.buildIdentity = buildIdentity
    }
}

public struct HandshakeParams: Codable, Equatable, Sendable {
    public let client: ClientIdentity
    public init(client: ClientIdentity) { self.client = client }
}

public struct HandshakeResult: Codable, Equatable, Sendable {
    public let protocolVersion: Int
    public let coreVersion: String
    public let schemaCompatibilityVersion: Int?
    public let buildIdentity: String?
    public init(protocolVersion: Int, coreVersion: String, schemaCompatibilityVersion: Int? = nil, buildIdentity: String? = nil) {
        self.protocolVersion = protocolVersion; self.coreVersion = coreVersion; self.schemaCompatibilityVersion = schemaCompatibilityVersion; self.buildIdentity = buildIdentity
    }
}

public struct CoreStatusResponse: Codable, Equatable, Sendable {
    public let core: CoreRuntimeStatus
    public let protocolVersion: Int
    public let serviceIssues: [String: String]?
    public let serviceIntents: Set<String>?
    public let postgresqlPackageInstalled: Bool
    public let valkeyPackageInstalled: Bool
    public init(core: CoreRuntimeStatus, protocolVersion: Int, serviceIssues: [String: String]? = nil, serviceIntents: Set<String>? = nil, postgresqlPackageInstalled: Bool = false, valkeyPackageInstalled: Bool = false) { self.core = core; self.protocolVersion = protocolVersion; self.serviceIssues = serviceIssues; self.serviceIntents = serviceIntents; self.postgresqlPackageInstalled = postgresqlPackageInstalled; self.valkeyPackageInstalled = valkeyPackageInstalled }

    private enum CodingKeys: String, CodingKey { case core, protocolVersion, serviceIssues, serviceIntents, postgresqlPackageInstalled, valkeyPackageInstalled }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        core = try values.decode(CoreRuntimeStatus.self, forKey: .core)
        protocolVersion = try values.decode(Int.self, forKey: .protocolVersion)
        serviceIssues = try values.decodeIfPresent([String: String].self, forKey: .serviceIssues)
        serviceIntents = try values.decodeIfPresent(Set<String>.self, forKey: .serviceIntents)
        postgresqlPackageInstalled = try values.decodeIfPresent(Bool.self, forKey: .postgresqlPackageInstalled) ?? false
        valkeyPackageInstalled = try values.decodeIfPresent(Bool.self, forKey: .valkeyPackageInstalled) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(core, forKey: .core)
        try values.encode(protocolVersion, forKey: .protocolVersion)
        try values.encodeIfPresent(serviceIssues, forKey: .serviceIssues)
        try values.encodeIfPresent(serviceIntents, forKey: .serviceIntents)
        try values.encode(postgresqlPackageInstalled, forKey: .postgresqlPackageInstalled)
        try values.encode(valkeyPackageInstalled, forKey: .valkeyPackageInstalled)
    }
}

public struct CoreShutdownComponentResult: Codable, Equatable, Sendable {
    public let component: String
    public let succeeded: Bool
    public let detail: String
    public init(component: String, succeeded: Bool, detail: String) { self.component = component; self.succeeded = succeeded; self.detail = detail }
}

public struct CoreShutdownResponse: Codable, Equatable, Sendable {
    public let completed: Bool
    public let components: [CoreShutdownComponentResult]
    public init(components: [CoreShutdownComponentResult]) { self.components = components; self.completed = components.allSatisfy(\.succeeded) }
}

public enum CoreMethod: String, Sendable {
    case nodeCommand = "node.command"
    case handshake = "core.handshake"
    case status = "core.status"
    case shutdown = "core.shutdown"
    case projectLink = "project.link"
    case projectUnlink = "project.unlink"
    case projectLinks = "project.links"
    case projectList = "project.list"
    case projectStatus = "project.status"
    case projectObservationSnapshot = "project.observation-snapshot"
    case projectInspect = "project.inspect"
    case projectAdoptionPreview = "project.adoption.preview"
    case projectAdoptionApply = "project.adoption.apply"
    case projectDoctor = "project.doctor"
    case projectPlan = "project.plan"
    case projectActivate = "project.activate"
    case projectDown = "project.down"
    case projectDevProcess = "project.dev-process"
    case rustCommand = "rust.command"
    case goCommand = "go.command"
    case projectCompiledSite = "project.compiled-site"
    case laravelCommand = "laravel.command"
    case projectDatabase = "project.database"
    case projectEnvironmentFile = "project.environment-file"
    case projectPHP = "project.php"
    case projectPHPSelections = "project.php.selections"
    case pathPark = "path.park"
    case pathUnpark = "path.unpark"
    case pathList = "path.list"
    case phpVersions = "php.versions"
    case phpCatalog = "php.catalog"
    case phpCatalogSnapshot = "php.catalog.snapshot"
    case phpCatalogCheck = "php.catalog.check"
    case phpInstall = "php.install"
    case phpUpdate = "php.update"
    case phpRemove = "php.remove"
    case phpOperation = "php.operation"
    case phpDefaultSet = "php.default.set"
    case phpUse = "php.use"
    case phpExec = "php.exec"
    case phpResolve = "php.resolve"
    case phpStart = "php.start"
    case phpStop = "php.stop"
    case phpStatus = "php.status"
    case phpConfiguration = "php.configuration"
    case phpConfigurationUpdate = "php.configuration.update"
    case mysqlVersions = "mysql.versions"
    case mysqlInstall = "mysql.install"
    case mysqlRemove = "mysql.remove"
    case mysqlUse = "mysql.use"
    case mysqlInitialize = "mysql.initialize"
    case mysqlStart = "mysql.start"
    case mysqlStop = "mysql.stop"
    case mysqlStatus = "mysql.status"
    case mailpitVersions = "mailpit.versions"
    case mailpitInstall = "mailpit.install"
    case mailpitRemove = "mailpit.remove"
    case mailpitStart = "mailpit.start"
    case mailpitStop = "mailpit.stop"
    case mailpitStatus = "mailpit.status"
    case caddyVersions = "caddy.versions"
    case caddyInstall = "caddy.install"
    case postgresqlInstall = "postgresql.install"
    case valkeyInstall = "valkey.install"
    case meilisearchInstall = "meilisearch.install"
    case meilisearchRemove = "meilisearch.remove"
    case meilisearchStart = "meilisearch.start"
    case meilisearchStop = "meilisearch.stop"
    case meilisearchStatus = "meilisearch.status"
    case mariaDBInstall = "mariadb.install"
    case mariaDBRemove = "mariadb.remove"
    case mariaDBStart = "mariadb.start"
    case mariaDBStop = "mariadb.stop"
    case mariaDBStatus = "mariadb.status"
    case minioInstall = "minio.install"
    case minioRemove = "minio.remove"
    case minioStart = "minio.start"
    case minioStop = "minio.stop"
    case minioStatus = "minio.status"
    case typesenseInstall = "typesense.install"
    case typesenseRemove = "typesense.remove"
    case typesenseStart = "typesense.start"
    case typesenseStop = "typesense.stop"
    case typesenseStatus = "typesense.status"
    case mongoDBInstall = "mongodb.install"
    case mongoDBRemove = "mongodb.remove"
    case mongoDBStart = "mongodb.start"
    case mongoDBStop = "mongodb.stop"
    case mongoDBStatus = "mongodb.status"
    case cloudflareTunnelStart = "cloudflareTunnel.start"
    case cloudflareTunnelStop = "cloudflareTunnel.stop"
    case cloudflareTunnelStatus = "cloudflareTunnel.status"
    case routingStatus = "routing.status"
    case routingStart = "routing.start"
    case routingStop = "routing.stop"
    case routeList = "route.list"
    case routeObservedList = "route.observedList"
    case routeAdd = "route.add"
    case routeRemove = "route.remove"
    case routeProjectAssociationAttach = "route.project-association.attach"
    case routePHPTargetUpdate = "route.php-target.update"
    case localProxyList = "localProxy.list"
    case localProxyAdd = "localProxy.add"
    case localProxyRemove = "localProxy.remove"
    case dnsStatus = "dns.status"
    case dnsInstall = "dns.install"
    case dnsRemove = "dns.remove"
    case tlsStatus = "tls.status"
    case tlsInstall = "tls.install"
    case tlsRemove = "tls.remove"
    case tlsTrustLocalCA = "tls.trustLocalCA"
    case tlsRemoveLocalCATrust = "tls.removeLocalCATrust"
    case portsStatus = "ports.status"
    case portsInstall = "ports.install"
    case portsRemove = "ports.remove"
    case logsCatalog = "logs.catalog"
    case logsTail = "logs.tail"
    case logsFollow = "logs.follow"
    case logsProjectSources = "logs.project.sources"
    case logsProjectSource = "logs.project.source"
    case logsProjectTail = "logs.project.tail"
    case logsProjectFollow = "logs.project.follow"
    case serviceInstances = "service.instances"
    case serviceInstanceLifecycle = "service.instance.lifecycle"
    case serviceDataBackup = "service.data.backup"
}

public enum RequestParams: Codable, Equatable, Sendable {
    case nodeCommand(NodeCommandParams)
    case handshake(HandshakeParams)
    case link(LinkProjectRequest)
    case unlink(UnlinkProjectRequest)
    case listProjects(ListProjectsRequest)
    case projectEnvironment(ProjectEnvironmentRequest)
    case projectAdoptionPreview(ProjectEnvironmentRequest)
    case projectAdoptionApply(ProjectAdoptionApplyRequest)
    case projectPHP(ProjectPHPRequest)
    case park(ParkPathRequest)
    case unpark(UnparkPathRequest)
    case phpVersion(PHPVersionRequest)
    case phpExec(PHPExecRequest)
    case phpConfigurationUpdate(PHPConfigurationUpdateRequest)
    case phpResolve(PHPResolveRequest)
    case route(RouteIntent)
    case routeRemove(RouteRemoveRequest)
    case routeAssociation(RouteProjectAssociationRequest)
    case routePHPTargetUpdate(RoutePHPTargetUpdateRequest)
    case localProxyCreate(LocalProxyCreateRequest)
    case localProxyRemove(LocalProxyRemoveRequest)
    case dnsInstall(DNSInstallRequest)
    case logsTail(LogsTailRequest)
    case logsProjectSources(ProjectLogSourcesRequest)
    case logsProjectSource(ProjectLogSourceRequest)
    case logsProjectTail(ProjectLogTailRequest)
    case projectDevProcess(ProjectDevProcessRequest)
    case rustCommand(RustCommandParams)
    case goCommand(GoCommandParams)
    case projectCompiledSite(ProjectCompiledSiteParams)
    case laravelCommand(LaravelCommandParams)
    case projectDatabase(ProjectDatabaseRequest)
    case projectEnvironmentFile(ProjectEnvironmentFileRequest)
    case serviceInstanceLifecycle(ServiceInstanceLifecycleRequest)
    case serviceDataBackup(ServiceDataBackupRequest)
    case cloudflareTunnelStart(CloudflareTunnelStartRequest)
    case shutdown(ShutdownRequest)
    case empty
    case raw(JSONValue)

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .nodeCommand(let value): try value.encode(to: encoder)
        case .handshake(let value): try value.encode(to: encoder)
        case .link(let value): try value.encode(to: encoder)
        case .unlink(let value): try value.encode(to: encoder)
        case .listProjects(let value): try value.encode(to: encoder)
        case .projectEnvironment(let value): try value.encode(to: encoder)
        case .projectAdoptionPreview(let value): try value.encode(to: encoder)
        case .projectAdoptionApply(let value): try value.encode(to: encoder)
        case .projectPHP(let value): try value.encode(to: encoder)
        case .park(let value): try value.encode(to: encoder)
        case .unpark(let value): try value.encode(to: encoder)
        case .phpVersion(let value): try value.encode(to: encoder)
        case .phpExec(let value): try value.encode(to: encoder)
        case .phpConfigurationUpdate(let value): try value.encode(to: encoder)
        case .phpResolve(let value): try value.encode(to: encoder)
        case .route(let value): try value.encode(to: encoder)
        case .routeRemove(let value): try value.encode(to: encoder)
        case .routeAssociation(let value): try value.encode(to: encoder)
        case .routePHPTargetUpdate(let value): try value.encode(to: encoder)
        case .localProxyCreate(let value): try value.encode(to: encoder)
        case .localProxyRemove(let value): try value.encode(to: encoder)
        case .dnsInstall(let value): try value.encode(to: encoder)
        case .logsTail(let value): try value.encode(to: encoder)
        case .logsProjectSources(let value): try value.encode(to: encoder)
        case .logsProjectSource(let value): try value.encode(to: encoder)
        case .logsProjectTail(let value): try value.encode(to: encoder)
        case .projectDevProcess(let value): try value.encode(to: encoder)
        case .rustCommand(let value): try value.encode(to: encoder)
        case .goCommand(let value): try value.encode(to: encoder)
        case .projectCompiledSite(let value): try value.encode(to: encoder)
        case .laravelCommand(let value): try value.encode(to: encoder)
        case .projectDatabase(let value): try value.encode(to: encoder)
        case .projectEnvironmentFile(let value): try value.encode(to: encoder)
        case .serviceInstanceLifecycle(let value): try value.encode(to: encoder)
        case .serviceDataBackup(let value): try value.encode(to: encoder)
        case .cloudflareTunnelStart(let value): try value.encode(to: encoder)
        case .shutdown(let value): try value.encode(to: encoder)
        case .empty: try EmptyParams().encode(to: encoder)
        case .raw(let value): try value.encode(to: encoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let value = try JSONValue(from: decoder)
        if case .object(let fields) = value {
            if fields["nodeRequest"] != nil, let params = try? IPCCodec.decode(NodeCommandParams.self, from: IPCCodec.encode(value)) { self = .nodeCommand(params); return }
            if fields["client"] != nil, let params = try? IPCCodec.decode(HandshakeParams.self, from: IPCCodec.encode(value)) {
                self = .handshake(params); return
            }
            if fields["route"] != nil, let params = try? IPCCodec.decode(RouteIntent.self, from: IPCCodec.encode(value)) {
                self = .route(params); return
            }
            if fields["routeID"] != nil, fields["projectPath"] != nil, let params = try? IPCCodec.decode(CloudflareTunnelStartRequest.self, from: IPCCodec.encode(value)) { self = .cloudflareTunnelStart(params); return }
            if fields["version"] != nil, fields.count == 1, let params = try? IPCCodec.decode(PHPVersionRequest.self, from: IPCCodec.encode(value)) {
                self = .phpVersion(params); return
            }
            if fields["settings"] != nil, let params = try? IPCCodec.decode(PHPConfigurationUpdateRequest.self, from: IPCCodec.encode(value)) {
                self = .phpConfigurationUpdate(params); return
            }
            if case .string(let action)? = fields["action"],
               ["inspect", "list", "copyConnection", "create", "switchDatabase"].contains(action),
               fields["workingDirectory"] != nil,
               let params = try? IPCCodec.decode(ProjectDatabaseRequest.self, from: IPCCodec.encode(value)) { self = .projectDatabase(params); return }
            if fields["fileAction"] != nil, fields["workingDirectory"] != nil, fields["selector"] != nil,
               let params = try? IPCCodec.decode(ProjectEnvironmentFileRequest.self, from: IPCCodec.encode(value)) { self = .projectEnvironmentFile(params); return }
            if fields["command"] != nil, fields["action"] != nil, fields["workingDirectory"] != nil, let params = try? IPCCodec.decode(ProjectDevProcessRequest.self, from: IPCCodec.encode(value)) { self = .projectDevProcess(params); return }
            if fields["compiledAction"] != nil, let params = try? IPCCodec.decode(ProjectCompiledSiteParams.self, from: IPCCodec.encode(value)) { self = .projectCompiledSite(params); return }
            if fields["laravelAction"] != nil, let params = try? IPCCodec.decode(LaravelCommandParams.self, from: IPCCodec.encode(value)) { self = .laravelCommand(params); return }
            if fields["language"] == .string("rust"), let params = try? IPCCodec.decode(RustCommandParams.self, from: IPCCodec.encode(value)) { self = .rustCommand(params); return }
            if fields["language"] == .string("go"), let params = try? IPCCodec.decode(GoCommandParams.self, from: IPCCodec.encode(value)) { self = .goCommand(params); return }
            if fields["workingDirectory"] != nil, fields["selector"] != nil, let params = try? IPCCodec.decode(ProjectPHPRequest.self, from: IPCCodec.encode(value)) { self = .projectPHP(params); return }
            if fields["confirmation"] != nil, let params = try? IPCCodec.decode(ProjectAdoptionApplyRequest.self, from: IPCCodec.encode(value)) { self = .projectAdoptionApply(params); return }
            if fields["workingDirectory"] != nil, fields["selector"] != nil, let params = try? IPCCodec.decode(ProjectEnvironmentRequest.self, from: IPCCodec.encode(value)) { self = .projectAdoptionPreview(params); return }
            if fields["workingDirectory"] != nil, fields.count == 1, let params = try? IPCCodec.decode(PHPResolveRequest.self, from: IPCCodec.encode(value)) { self = .phpResolve(params); return }
            if fields["takeover"] != nil, let params = try? IPCCodec.decode(DNSInstallRequest.self, from: IPCCodec.encode(value)) { self = .dnsInstall(params); return }
            if fields["projectPath"] != nil, fields["relativePath"] != nil, fields["lines"] != nil, let params = try? IPCCodec.decode(ProjectLogTailRequest.self, from: IPCCodec.encode(value)) { self = .logsProjectTail(params); return }
            if fields["projectPath"] != nil, fields["relativePath"] != nil, let params = try? IPCCodec.decode(ProjectLogSourceRequest.self, from: IPCCodec.encode(value)) { self = .logsProjectSource(params); return }
            if fields["projectPath"] != nil, let params = try? IPCCodec.decode(ProjectLogSourcesRequest.self, from: IPCCodec.encode(value)) { self = .logsProjectSources(params); return }
            if fields["id"] != nil, fields["lines"] != nil, let params = try? IPCCodec.decode(LogsTailRequest.self, from: IPCCodec.encode(value)) { self = .logsTail(params); return }
            if fields["backupAction"] != nil, let params = try? IPCCodec.decode(ServiceDataBackupRequest.self, from: IPCCodec.encode(value)) { self = .serviceDataBackup(params); return }
            if fields["action"] != nil, fields["name"] != nil, let params = try? IPCCodec.decode(ServiceInstanceLifecycleRequest.self, from: IPCCodec.encode(value)) { self = .serviceInstanceLifecycle(params); return }
            if fields["routeID"] != nil, fields["projectID"] != nil, let params = try? IPCCodec.decode(RouteProjectAssociationRequest.self, from: IPCCodec.encode(value)) { self = .routeAssociation(params); return }
            if fields["routeID"] != nil, fields["projectID"] != nil, fields["expectedCurrentSocket"] != nil, let params = try? IPCCodec.decode(RoutePHPTargetUpdateRequest.self, from: IPCCodec.encode(value)) { self = .routePHPTargetUpdate(params); return }
            if fields["hostname"] != nil, fields["upstreamURL"] != nil, let params = try? IPCCodec.decode(LocalProxyCreateRequest.self, from: IPCCodec.encode(value)) { self = .localProxyCreate(params); return }
            if fields["hostname"] != nil, fields.count == 1, let params = try? IPCCodec.decode(LocalProxyRemoveRequest.self, from: IPCCodec.encode(value)) { self = .localProxyRemove(params); return }
            if fields["stopServices"] != nil, let params = try? IPCCodec.decode(ShutdownRequest.self, from: IPCCodec.encode(value)) { self = .shutdown(params); return }
        }
        self = .raw(value)
    }

    public func decode<T: Decodable>(_ type: T.Type) throws -> T {
        try IPCCodec.decode(type, from: IPCCodec.encode(self))
    }
}

public struct IPCRequest: Codable, Equatable, Sendable {
    public let id: UUID
    public let protocolVersion: Int
    public let method: String
    public let params: RequestParams?

    public init(id: UUID = UUID(), method: CoreMethod, params: RequestParams? = nil, protocolVersion: Int = ProtocolVersion.v1.rawValue) {
        self.id = id; self.protocolVersion = protocolVersion; self.method = method.rawValue; self.params = params
    }

    public init(id: UUID = UUID(), rawMethod: String, params: RequestParams? = nil, protocolVersion: Int = ProtocolVersion.v1.rawValue) {
        self.id = id; self.protocolVersion = protocolVersion; self.method = rawMethod; self.params = params
    }

    public var knownMethod: CoreMethod? { CoreMethod(rawValue: method) }
}

public enum IPCErrorCode: String, Codable, Sendable {
    case protocolIncompatible = "PROTOCOL_INCOMPATIBLE"
    case coreIncompatible = "CORE_INCOMPATIBLE"
    case invalidRequest = "INVALID_REQUEST"
    case internalError = "INTERNAL_ERROR"
    case projectNotFound = "PROJECT_NOT_FOUND"
    case projectNameAmbiguous = "PROJECT_NAME_AMBIGUOUS"
    case projectNameConflict = "PROJECT_NAME_CONFLICT"
    case projectObservationSnapshotExpired = "PROJECT_OBSERVATION_SNAPSHOT_EXPIRED"
    case pathNotFound = "PATH_NOT_FOUND"
    case pathNotDirectory = "PATH_NOT_DIRECTORY"
    case pathUnreadable = "PATH_UNREADABLE"
    case parkedPathNotFound = "PARKED_PATH_NOT_FOUND"
    case logMissing = "LOG_MISSING"
    case logUnreadable = "LOG_UNREADABLE"
    case logUnsafePath = "LOG_UNSAFE_PATH"
    case tlsOwnershipUnavailable = "TLS_OWNERSHIP_UNAVAILABLE"
    case tlsIdentityMismatch = "TLS_IDENTITY_MISMATCH"
    case tlsKeyCertificateMismatch = "TLS_KEY_CERTIFICATE_MISMATCH"
    case tlsTrustSettingsUnsupported = "TLS_TRUST_SETTINGS_UNSUPPORTED"
    case tlsTrustOperationFailed = "TLS_TRUST_OPERATION_FAILED"
    case tlsRemovalBlocked = "TLS_REMOVAL_BLOCKED"
    case tlsObservationFailed = "TLS_OBSERVATION_FAILED"
}

public struct IPCErrorPayload: Codable, Equatable, Sendable, Error {
    public let code: IPCErrorCode
    public let message: String
    public let details: [String: String]?
    public init(code: IPCErrorCode, message: String, details: [String: String]? = nil) { self.code = code; self.message = message; self.details = details }
}

public struct ProjectWire: Codable, Equatable, Sendable {
    public let id: UUID?
    public let name: String
    public let path: String
    public let registration: String
    public let availability: String
    public let detectedFramework: String?
    public let sources: [String]?
    public let siteKind: String?
    public init(id: UUID?, name: String, path: String, registration: String, availability: String, detectedFramework: String? = nil, sources: [String]? = nil, siteKind: String? = nil) { self.id = id; self.name = name; self.path = path; self.registration = registration; self.availability = availability; self.detectedFramework = detectedFramework; self.sources = sources; self.siteKind = siteKind }
    public init(_ project: Project) { self.init(id: project.id?.rawValue, name: project.name, path: project.rootPath.string, registration: project.registrationKind.rawValue, availability: project.availability.rawValue, detectedFramework: project.detectedFramework, sources: project.visibilitySources?.map(\.rawValue), siteKind: project.siteKind?.rawValue) }

    public static func sortedByRecency(_ projects: [ProjectWire], lastOpened: [String: Double]) -> [ProjectWire] {
        projects.enumerated().sorted { lhs, rhs in
            let leftTime = lastOpened[lhs.element.path] ?? 0
            let rightTime = lastOpened[rhs.element.path] ?? 0
            return leftTime != rightTime ? leftTime > rightTime : lhs.offset < rhs.offset
        }.map(\.element)
    }
}

public struct ProjectPHPRequest: Codable, Equatable, Sendable {
    public let selector: String?
    public let workingDirectory: String
    public let version: String?
    public let useDefault: Bool
    public init(selector: String?, workingDirectory: String, version: String? = nil, useDefault: Bool = false) { self.selector = selector; self.workingDirectory = workingDirectory; self.version = version; self.useDefault = useDefault }
}

public struct ProjectPHPSelection: Codable, Equatable, Sendable {
    public let project: ProjectWire
    public let overrideVersion: String?
    public let defaultVersion: String?
    public let effectiveVersion: String?
    public let observedVersion: String?
    public let available: Bool
    public init(project: ProjectWire, overrideVersion: String?, defaultVersion: String?, effectiveVersion: String?, observedVersion: String?, available: Bool) { self.project = project; self.overrideVersion = overrideVersion; self.defaultVersion = defaultVersion; self.effectiveVersion = effectiveVersion; self.observedVersion = observedVersion; self.available = available }
}

public struct ProjectPHPSelectionsResult: Codable, Equatable, Sendable {
    public let selections: [ProjectPHPSelection]
    public init(selections: [ProjectPHPSelection]) { self.selections = selections }
}

public struct ParkedPathWire: Codable, Equatable, Sendable {
    public let id: UUID
    public let path: String
    public let availability: String
    public init(id: UUID, path: String, availability: String) { self.id = id; self.path = path; self.availability = availability }
    public init(_ path: ParkedPath) { self.init(id: path.id.rawValue, path: path.rootPath.string, availability: path.availability.rawValue) }
}

public struct LinkProjectRequest: Codable, Equatable, Sendable {
    public let path: String
    public let workingDirectory: String
    public let name: String?
    public init(path: String? = nil, workingDirectory: String, name: String? = nil) { self.path = path ?? workingDirectory; self.workingDirectory = workingDirectory; self.name = name }
}

public struct UnlinkProjectRequest: Codable, Equatable, Sendable {
    public let path: String?
    public let name: String?
    public let workingDirectory: String
    public init(path: String? = nil, name: String? = nil, workingDirectory: String) { self.path = path; self.name = name; self.workingDirectory = workingDirectory }
}

public struct ListProjectsRequest: Codable, Equatable, Sendable {
    public init() {}
}

public struct ShutdownRequest: Codable, Equatable, Sendable {
    public let stopServices: Bool

    public init(stopServices: Bool = true) { self.stopServices = stopServices }

    private enum CodingKeys: String, CodingKey { case stopServices }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        stopServices = try values.decodeIfPresent(Bool.self, forKey: .stopServices) ?? true
    }
}

public struct PostgreSQLInstallResult: Codable, Equatable, Sendable {
    public let packageIdentifier: String
    public init(packageIdentifier: String) { self.packageIdentifier = packageIdentifier }
}

public struct ParkPathRequest: Codable, Equatable, Sendable {
    public let path: String
    public let workingDirectory: String
    public init(path: String? = nil, workingDirectory: String) { self.path = path ?? workingDirectory; self.workingDirectory = workingDirectory }
}

public struct UnparkPathRequest: Codable, Equatable, Sendable {
    public let path: String
    public let workingDirectory: String
    public init(path: String? = nil, workingDirectory: String) { self.path = path ?? workingDirectory; self.workingDirectory = workingDirectory }
}

public struct ProjectMutationResult: Codable, Equatable, Sendable {
    public let project: ProjectWire?
    public let created: Bool
    public init(project: ProjectWire?, created: Bool) { self.project = project; self.created = created }
    private enum CodingKeys: String, CodingKey { case project, created }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(project, forKey: .project)
        if project == nil { try container.encodeNil(forKey: .project) }
        try container.encode(created, forKey: .created)
    }
}

public struct ParkedPathMutationResult: Codable, Equatable, Sendable {
    public let path: ParkedPathWire?
    public let created: Bool
    public let reconciliation: ParkRouteReconciliationSummary?
    public init(path: ParkedPathWire?, created: Bool, reconciliation: ParkRouteReconciliationSummary? = nil) { self.path = path; self.created = created; self.reconciliation = reconciliation }
    private enum CodingKeys: String, CodingKey { case path, created, reconciliation }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(path, forKey: .path)
        if path == nil { try container.encodeNil(forKey: .path) }
        try container.encode(created, forKey: .created)
        try container.encodeIfPresent(reconciliation, forKey: .reconciliation)
    }
}

public struct ParkRouteReconciliationSummary: Codable, Equatable, Sendable {
    public let added: [String]
    public let removed: [String]
    public let conflicts: [String]
    public let issues: [String]
    public init(added: [String] = [], removed: [String] = [], conflicts: [String] = [], issues: [String] = []) {
        self.added = added; self.removed = removed; self.conflicts = conflicts; self.issues = issues
    }
}

public struct ProjectListResult: Codable, Equatable, Sendable {
    public let projects: [ProjectWire]
    public init(projects: [ProjectWire]) { self.projects = projects }
}

public struct ProjectEnvironmentResult: Codable, Equatable, Sendable {
    public let report: ProjectEnvironmentReport
    public init(report: ProjectEnvironmentReport) { self.report = report }
}

public struct ProjectAdoptionPreviewResult: Codable, Equatable, Sendable {
    public let confirmation: UUID
    public let preview: ProjectAdoptionPreview
    public init(confirmation: UUID, preview: ProjectAdoptionPreview) { self.confirmation = confirmation; self.preview = preview }
}

public struct ProjectAdoptionApplyRequest: Codable, Equatable, Sendable {
    public let confirmation: UUID
    public let selector: String?
    public let workingDirectory: String
    public let spec: ProjectEnvironmentSpec
    public let selectedRouteIDs: [RouteID]
    public let createRoute: Bool
    public let webChoiceConfirmed: Bool
    public init(confirmation: UUID, selector: String?, workingDirectory: String, spec: ProjectEnvironmentSpec, selectedRouteIDs: [RouteID] = [], createRoute: Bool = false, webChoiceConfirmed: Bool = false) {
        self.confirmation = confirmation; self.selector = selector; self.workingDirectory = workingDirectory; self.spec = spec; self.selectedRouteIDs = selectedRouteIDs; self.createRoute = createRoute; self.webChoiceConfirmed = webChoiceConfirmed
    }
}

public struct ProjectAdoptionApplyResult: Codable, Equatable, Sendable {
    public let identity: ProjectEnvironmentIdentity
    public let manifestCreated: Bool
    public let claimedServices: [ProjectServiceBinding]
    public let selectedRoutes: [RouteID]
    public init(identity: ProjectEnvironmentIdentity, manifestCreated: Bool, claimedServices: [ProjectServiceBinding], selectedRoutes: [RouteID]) {
        self.identity = identity; self.manifestCreated = manifestCreated; self.claimedServices = claimedServices; self.selectedRoutes = selectedRoutes
    }
}

public struct ProjectObservationSnapshotResult: Codable, Equatable, Sendable {
    public let snapshotID: UUID
    public init(snapshotID: UUID) { self.snapshotID = snapshotID }
}

public struct ProjectReconciliationPlanResult: Codable, Equatable, Sendable {
    public let plan: ProjectReconciliationPlan
    public init(plan: ProjectReconciliationPlan) { self.plan = plan }
}

public struct ProjectReconciliationExecutionResponse: Codable, Equatable, Sendable {
    public let execution: ProjectReconciliationExecutionResult
    public init(execution: ProjectReconciliationExecutionResult) { self.execution = execution }
}

public struct ParkedPathListResult: Codable, Equatable, Sendable {
    public let paths: [ParkedPathWire]
    public init(paths: [ParkedPathWire]) { self.paths = paths }
}

public struct PHPVersionRequest: Codable, Equatable, Sendable {
    public let version: String

    public let sourceVersion: String?
    public init(version: String, sourceVersion: String? = nil) { self.version = version; self.sourceVersion = sourceVersion }
}
public struct PHPSettingsValues: Codable, Equatable, Sendable {
    public let uploadLimitMB: Int
    public let memoryLimitMB: Int
    public let maxExecutionTimeSeconds: Int
    public let maxInputVariables: Int
    public let postLimitMB: Int
    public let xdebugMode: String
    public let xdebugClientPort: Int
    public init(uploadLimitMB: Int, memoryLimitMB: Int, maxExecutionTimeSeconds: Int, maxInputVariables: Int, postLimitMB: Int, xdebugMode: String = "debug", xdebugClientPort: Int = 9003) {
        self.uploadLimitMB = uploadLimitMB; self.memoryLimitMB = memoryLimitMB; self.maxExecutionTimeSeconds = maxExecutionTimeSeconds; self.maxInputVariables = maxInputVariables; self.postLimitMB = postLimitMB; self.xdebugMode = xdebugMode; self.xdebugClientPort = xdebugClientPort
    }
    private enum CodingKeys: String, CodingKey { case uploadLimitMB, memoryLimitMB, maxExecutionTimeSeconds, maxInputVariables, postLimitMB, xdebugMode, xdebugClientPort }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        uploadLimitMB = try container.decode(Int.self, forKey: .uploadLimitMB)
        memoryLimitMB = try container.decode(Int.self, forKey: .memoryLimitMB)
        maxExecutionTimeSeconds = try container.decode(Int.self, forKey: .maxExecutionTimeSeconds)
        maxInputVariables = try container.decode(Int.self, forKey: .maxInputVariables)
        postLimitMB = try container.decode(Int.self, forKey: .postLimitMB)
        xdebugMode = try container.decodeIfPresent(String.self, forKey: .xdebugMode) ?? "debug"
        xdebugClientPort = try container.decodeIfPresent(Int.self, forKey: .xdebugClientPort) ?? 9003
    }
}

extension PHPSettingsValues {
    public static let xdebugClientPortFormat = IntegerFormatStyle<Int>.number.grouping(.never)
}
public struct PHPVersionConfiguration: Codable, Equatable, Sendable {
    public let version: String
    public let settings: PHPSettingsValues
    public let inheritsDefault: Bool
    public let cliIniPath: String
    public let fpmIniPath: String
    public let fpmConfigurationPath: String
    public let fpmRunning: Bool
    public let xdebugAvailable: Bool
    public let xdebugEnabled: Bool
    public init(version: String, settings: PHPSettingsValues, inheritsDefault: Bool, cliIniPath: String, fpmIniPath: String, fpmConfigurationPath: String, fpmRunning: Bool, xdebugAvailable: Bool = false, xdebugEnabled: Bool = false) {
        self.version = version; self.settings = settings; self.inheritsDefault = inheritsDefault; self.cliIniPath = cliIniPath; self.fpmIniPath = fpmIniPath; self.fpmConfigurationPath = fpmConfigurationPath; self.fpmRunning = fpmRunning; self.xdebugAvailable = xdebugAvailable; self.xdebugEnabled = xdebugEnabled
    }

    private enum CodingKeys: String, CodingKey { case version, settings, inheritsDefault, cliIniPath, fpmIniPath, fpmConfigurationPath, fpmRunning, xdebugAvailable, xdebugEnabled }

    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(String.self, forKey: .version)
        settings = try values.decode(PHPSettingsValues.self, forKey: .settings)
        inheritsDefault = try values.decode(Bool.self, forKey: .inheritsDefault)
        cliIniPath = try values.decode(String.self, forKey: .cliIniPath)
        fpmIniPath = try values.decode(String.self, forKey: .fpmIniPath)
        fpmConfigurationPath = try values.decode(String.self, forKey: .fpmConfigurationPath)
        fpmRunning = try values.decode(Bool.self, forKey: .fpmRunning)
        xdebugAvailable = try values.decodeIfPresent(Bool.self, forKey: .xdebugAvailable) ?? false
        xdebugEnabled = try values.decodeIfPresent(Bool.self, forKey: .xdebugEnabled) ?? false
    }
}
public struct PHPConfigurationResult: Codable, Equatable, Sendable {
    public let defaultSettings: PHPSettingsValues
    public let versions: [PHPVersionConfiguration]
    public let directory: String
    public let affectedVersions: [String]
    public init(defaultSettings: PHPSettingsValues, versions: [PHPVersionConfiguration], directory: String, affectedVersions: [String] = []) {
        self.defaultSettings = defaultSettings; self.versions = versions; self.directory = directory; self.affectedVersions = affectedVersions
    }
}
public struct PHPConfigurationUpdateRequest: Codable, Equatable, Sendable {
    public let version: String?
    public let settings: PHPSettingsValues?
    public let xdebugEnabled: Bool?
    public init(version: String?, settings: PHPSettingsValues?, xdebugEnabled: Bool? = nil) { self.version = version; self.settings = settings; self.xdebugEnabled = xdebugEnabled }
}
public struct PHPExecRequest: Codable, Equatable, Sendable { public let version: String?; public let workingDirectory: String; public let arguments: [String]; public init(version: String? = nil, workingDirectory: String, arguments: [String]) { self.version = version; self.workingDirectory = workingDirectory; self.arguments = arguments } }
public struct PHPResolveRequest: Codable, Equatable, Sendable { public let workingDirectory: String; public init(workingDirectory: String) { self.workingDirectory = workingDirectory } }
public struct PHPResolveResult: Codable, Equatable, Sendable { public let version: String; public let cliPath: String; public let projectName: String?; public let cliIniPath: String?; public init(version: String, cliPath: String, projectName: String?, cliIniPath: String? = nil) { self.version = version; self.cliPath = cliPath; self.projectName = projectName; self.cliIniPath = cliIniPath } }
public struct PHPPackageWire: Codable, Equatable, Sendable { public let version: String; public let architecture: String; public init(_ package: PHPPackage) { version = package.version; architecture = package.architecture } }
public struct PHPVersionsResult: Codable, Equatable, Sendable { public let available: [String]; public let installed: [PHPPackageWire]; public let `default`: String?; public init(available: [String], installed: [PHPPackageWire], default: String?) { self.available = available; self.installed = installed; self.default = `default` } }
public struct PHPRuntimeCatalogResult: Codable, Equatable, Sendable { public let catalog: PHPRuntimeCatalog; public init(catalog: PHPRuntimeCatalog) { self.catalog = catalog } }

public struct PHPUpdateResult: Codable, Equatable, Sendable {
    public let version: String

    public let replacedVersion: String?
    public let wasDefault: Bool
    public let isDefault: Bool
    public let isRunning: Bool

    public let convergence: [String]

    public let convergenceError: String?
    public init(version: String, replacedVersion: String?, wasDefault: Bool, isDefault: Bool, isRunning: Bool, convergence: [String], convergenceError: String?) {
        self.version = version; self.replacedVersion = replacedVersion; self.wasDefault = wasDefault
        self.isDefault = isDefault; self.isRunning = isRunning; self.convergence = convergence; self.convergenceError = convergenceError
    }
    public init(outcome: PHPUpdateOutcome, convergence: [String], convergenceError: String?) {
        self.init(version: outcome.version, replacedVersion: outcome.replacedVersion, wasDefault: outcome.wasDefault, isDefault: outcome.isDefault, isRunning: outcome.isRunning, convergence: outcome.convergence + convergence, convergenceError: convergenceError)
    }
}
public struct PHPDefaultProjectIssue: Codable, Equatable, Sendable {
    public let projectName: String
    public let message: String
    public init(projectName: String, message: String) { self.projectName = projectName; self.message = message }
}
public struct PHPDefaultSelectionResult: Codable, Equatable, Sendable {
    public let catalog: PHPRuntimeCatalog
    public let projectIssues: [PHPDefaultProjectIssue]
    public let routingIssues: [String]
    public init(catalog: PHPRuntimeCatalog, projectIssues: [PHPDefaultProjectIssue], routingIssues: [String] = []) { self.catalog = catalog; self.projectIssues = projectIssues; self.routingIssues = routingIssues }
}
public struct PHPOperationResult: Codable, Equatable, Sendable {
    public let operation: PHPOperationState?
    public init(operation: PHPOperationState?) { self.operation = operation }
    private enum CodingKeys: String, CodingKey { case operation }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let operation { try container.encode(operation, forKey: .operation) } else { try container.encodeNil(forKey: .operation) }
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        operation = try container.decodeIfPresent(PHPOperationState.self, forKey: .operation)
    }
}
public struct PHPStatusResult: Codable, Equatable, Sendable { public let status: PHPStatus; public init(status: PHPStatus) { self.status = status } }
public struct MySQLPackageWire: Codable, Equatable, Sendable { public let version: String; public let architecture: String; public init(_ package: MySQLPackage) { version = package.version; architecture = package.architecture } }
public struct MySQLVersionsPayload: Codable, Equatable, Sendable { public let available: [String]; public let installed: [MySQLPackageWire]; public let `default`: String?; public init(available: [String], installed: [MySQLPackageWire], default: String?) { self.available = available; self.installed = installed; self.default = `default` } }
public struct MySQLVersionsResult: Codable, Equatable, Sendable { public let mysql: MySQLVersionsPayload; public init(mysql: MySQLVersionsPayload) { self.mysql = mysql } }
public struct MySQLStatusResult: Codable, Equatable, Sendable { public let mysql: MySQLStatus; public init(mysql: MySQLStatus) { self.mysql = mysql } }
public struct MailpitPackageWire: Codable, Equatable, Sendable { public let version: String; public let architecture: String; public init(_ package: MailpitPackage) { version = package.version; architecture = package.architecture } }
public struct MailpitVersionsPayload: Codable, Equatable, Sendable { public let available: [String]; public let installed: [MailpitPackageWire]; public init(available: [String], installed: [MailpitPackageWire]) { self.available = available; self.installed = installed } }
public struct MailpitVersionsResult: Codable, Equatable, Sendable { public let mailpit: MailpitVersionsPayload; public init(mailpit: MailpitVersionsPayload) { self.mailpit = mailpit } }
public struct MailpitStatusResult: Codable, Equatable, Sendable { public let mailpit: MailpitStatus; public init(mailpit: MailpitStatus) { self.mailpit = mailpit } }
public struct CaddyPackageWire: Codable, Equatable, Sendable { public let version: String; public let architecture: String; public init(_ package: CaddyPackage) { version = package.version; architecture = package.architecture } }
public struct CaddyVersionsPayload: Codable, Equatable, Sendable { public let available: [String]; public let installed: [CaddyPackageWire]; public init(available: [String], installed: [CaddyPackageWire]) { self.available = available; self.installed = installed } }
public struct CaddyVersionsResult: Codable, Equatable, Sendable { public let caddy: CaddyVersionsPayload; public init(caddy: CaddyVersionsPayload) { self.caddy = caddy } }
public struct MeilisearchStatusResult: Codable, Equatable, Sendable { public let meilisearch: MeilisearchStatus; public init(meilisearch: MeilisearchStatus) { self.meilisearch = meilisearch } }
public struct MariaDBStatusResult: Codable, Equatable, Sendable { public let mariadb: MariaDBStatus; public init(mariadb: MariaDBStatus) { self.mariadb = mariadb } }
public struct MinIOStatusResult: Codable, Equatable, Sendable { public let minio: MinIOStatus; public init(minio: MinIOStatus) { self.minio = minio } }
public struct TypesenseStatusResult: Codable, Equatable, Sendable { public let typesense: TypesenseStatus; public init(typesense: TypesenseStatus) { self.typesense = typesense } }
public struct MongoDBStatusResult: Codable, Equatable, Sendable { public let mongodb: MongoDBStatus; public init(mongodb: MongoDBStatus) { self.mongodb = mongodb } }
public struct CloudflareTunnelStartRequest: Codable, Equatable, Sendable {
    public let projectPath: String
    public let routeID: RouteID
    public let allowedEmails: [String]
    public init(projectPath: String, routeID: RouteID, allowedEmails: [String] = []) { self.projectPath = projectPath; self.routeID = routeID; self.allowedEmails = allowedEmails }
}
public struct CloudflareTunnelStatusResult: Codable, Equatable, Sendable { public let tunnel: CloudflareTunnelStatus; public init(tunnel: CloudflareTunnelStatus) { self.tunnel = tunnel } }
public struct PHPExecResult: Codable, Equatable, Sendable { public let exitStatus: Int32; public let output: String; public init(exitStatus: Int32, output: String) { self.exitStatus = exitStatus; self.output = output } }
public struct RouterStatusResult: Codable, Equatable, Sendable { public let router: RouterStatus; public init(router: RouterStatus) { self.router = router } }
public struct RouteRemoveRequest: Codable, Equatable, Sendable { public let id: RouteID; public init(id: RouteID) { self.id = id } }
public struct RouteProjectAssociationRequest: Codable, Equatable, Sendable { public let routeID: RouteID; public let projectID: ProjectID; public init(routeID: RouteID, projectID: ProjectID) { self.routeID = routeID; self.projectID = projectID } }
public struct RoutePHPTargetUpdateRequest: Codable, Equatable, Sendable { public let routeID: RouteID; public let projectID: ProjectID; public let expectedCurrentSocket: String; public init(routeID: RouteID, projectID: ProjectID, expectedCurrentSocket: String) { self.routeID = routeID; self.projectID = projectID; self.expectedCurrentSocket = expectedCurrentSocket } }
public struct LocalProxyCreateRequest: Codable, Equatable, Sendable { public let hostname: String; public let upstreamURL: String; public init(hostname: String, upstreamURL: String) { self.hostname = hostname; self.upstreamURL = upstreamURL } }
public struct LocalProxyRemoveRequest: Codable, Equatable, Sendable { public let hostname: String; public init(hostname: String) { self.hostname = hostname } }
public enum LocalProxyCaddyObservation: String, Codable, Equatable, Sendable { case observed, notObserved, unavailable }
public enum LocalProxyUpstreamReachability: String, Codable, Equatable, Sendable { case reachable, unreachable, unknown }
public enum LocalProxyOwnershipPhase: String, Codable, Equatable, Sendable { case prepared, active, deleting }
public struct LocalProxyWire: Codable, Equatable, Sendable {
    public let routeID: String
    public let hostname: String
    public let upstreamURL: String
    public let caddyObservation: LocalProxyCaddyObservation
    public let upstreamReachability: LocalProxyUpstreamReachability
    public let ownershipPhase: LocalProxyOwnershipPhase
    public init(routeID: String, hostname: String, upstreamURL: String, caddyObservation: LocalProxyCaddyObservation, upstreamReachability: LocalProxyUpstreamReachability, ownershipPhase: LocalProxyOwnershipPhase = .active) {
        self.routeID = routeID; self.hostname = hostname; self.upstreamURL = upstreamURL; self.caddyObservation = caddyObservation; self.upstreamReachability = upstreamReachability; self.ownershipPhase = ownershipPhase
    }
}
public struct LocalProxyListResult: Codable, Equatable, Sendable { public let proxies: [LocalProxyWire]; public init(proxies: [LocalProxyWire]) { self.proxies = proxies } }
public struct LocalProxyMutationResult: Codable, Equatable, Sendable { public let proxy: LocalProxyWire; public let created: Bool; public init(proxy: LocalProxyWire, created: Bool) { self.proxy = proxy; self.created = created } }
public enum RouteAssociationMutationState: String, Codable, Equatable, Sendable { case associated, satisfied }
public struct RouteProjectAssociationResult: Codable, Equatable, Sendable { public let route: RouteIntent; public let state: RouteAssociationMutationState; public init(route: RouteIntent, state: RouteAssociationMutationState) { self.route = route; self.state = state } }
public enum RoutePHPTargetMutationState: String, Codable, Equatable, Sendable { case satisfied, updated, pending }
public struct RoutePHPTargetUpdateResult: Codable, Equatable, Sendable { public let observation: ProjectPHPRouteTargetObservation; public let state: RoutePHPTargetMutationState; public init(observation: ProjectPHPRouteTargetObservation, state: RoutePHPTargetMutationState) { self.observation = observation; self.state = state } }
public struct RouteListResult: Codable, Equatable, Sendable { public let routes: [RouteIntent]; public init(routes: [RouteIntent]) { self.routes = routes } }
public struct RouteObservedListResult: Codable, Equatable, Sendable {
    public let observedRoutes: [Route]?
    public let unavailableReason: String?
    public init(observedRoutes: [Route]?, unavailableReason: String? = nil) { self.observedRoutes = observedRoutes; self.unavailableReason = unavailableReason }
}
public struct DNSInstallRequest: Codable, Equatable, Sendable { public let takeover: Bool; public init(takeover: Bool = false) { self.takeover = takeover } }
public struct DNSStatusResult: Codable, Equatable, Sendable { public let dns: DNSStatus; public init(dns: DNSStatus) { self.dns = dns } }
public struct TLSStatusResult: Codable, Equatable, Sendable { public let tls: TLSStatus; public init(tls: TLSStatus) { self.tls = tls } }
public struct TLSTrustResultWire: Codable, Equatable, Sendable { public let result: TLSTrustResult; public init(result: TLSTrustResult) { self.result = result } }
public struct PortsStatusResult: Codable, Equatable, Sendable { public let ports: StandardPortsStatus; public init(ports: StandardPortsStatus) { self.ports = ports } }
public struct LogsTailRequest: Codable, Equatable, Sendable { public let id: String; public let lines: Int; public let cursor: CoreLogCursor?; public init(id: String, lines: Int, cursor: CoreLogCursor? = nil) { self.id = id; self.lines = lines; self.cursor = cursor } }
public struct ProjectLogSourcesRequest: Codable, Equatable, Sendable { public let projectPath: String; public init(projectPath: String) { self.projectPath = projectPath } }
public struct ProjectLogSourceRequest: Codable, Equatable, Sendable { public let projectPath: String; public let relativePath: String; public init(projectPath: String, relativePath: String) { self.projectPath = projectPath; self.relativePath = relativePath } }
public struct ProjectLogTailRequest: Codable, Equatable, Sendable { public let projectPath: String; public let relativePath: String; public let lines: Int; public let cursor: CoreLogCursor?; public init(projectPath: String, relativePath: String, lines: Int, cursor: CoreLogCursor? = nil) { self.projectPath = projectPath; self.relativePath = relativePath; self.lines = lines; self.cursor = cursor } }
public struct ProjectDevProcessRequest: Codable, Equatable, Sendable {
    public let selector: String?
    public let workingDirectory: String
    public let command: ProjectDevProcessCommand
    public let action: ProjectDevProcessAction
    public init(selector: String?, workingDirectory: String, command: ProjectDevProcessCommand, action: ProjectDevProcessAction) {
        self.selector = selector; self.workingDirectory = workingDirectory; self.command = command; self.action = action
    }
}
public struct ProjectDevProcessResult: Codable, Equatable, Sendable {
    public let process: ProjectDevProcessSnapshot
    public init(process: ProjectDevProcessSnapshot) { self.process = process }
}
public enum RustCommandAction: String, Codable, Equatable, Sendable { case inspect, install, remove, setDefault, reclaimPreview, reclaim }
public struct RustCommandParams: Codable, Equatable, Sendable {
    public let language: CompiledSiteKind
    public let rustAction: RustCommandAction
    public let version: String?
    public let ids: [String]?
    public init(rustAction: RustCommandAction, version: String? = nil, ids: [String]? = nil) {
        language = .rust; self.rustAction = rustAction; self.version = version; self.ids = ids
    }
    private enum CodingKeys: String, CodingKey { case language, rustAction, version, ids }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        language = .rust
        rustAction = try container.decode(RustCommandAction.self, forKey: .rustAction)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        ids = try container.decodeIfPresent([String].self, forKey: .ids)
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(language, forKey: .language)
        try container.encode(rustAction, forKey: .rustAction)
        try container.encodeIfPresent(version, forKey: .version)
        try container.encodeIfPresent(ids, forKey: .ids)
    }
}
public struct RustCommandResult: Codable, Equatable, Sendable {
    public let rustToolchain: CompiledToolchainSnapshot
    public let reclaimItems: [CompiledReclaimItem]
    public let removedTitles: [String]
    public init(rustToolchain: CompiledToolchainSnapshot, reclaimItems: [CompiledReclaimItem] = [], removedTitles: [String] = []) {
        self.rustToolchain = rustToolchain; self.reclaimItems = reclaimItems; self.removedTitles = removedTitles
    }
}
public enum GoCommandAction: String, Codable, Equatable, Sendable { case inspect, install, remove, setDefault, reclaimPreview, reclaim }
public struct GoCommandParams: Codable, Equatable, Sendable {
    public let language: CompiledSiteKind
    public let goAction: GoCommandAction
    public let version: String?
    public let ids: [String]?
    public init(goAction: GoCommandAction, version: String? = nil, ids: [String]? = nil) {
        language = .go; self.goAction = goAction; self.version = version; self.ids = ids
    }
    private enum CodingKeys: String, CodingKey { case language, goAction, version, ids }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        language = .go
        goAction = try container.decode(GoCommandAction.self, forKey: .goAction)
        version = try container.decodeIfPresent(String.self, forKey: .version)
        ids = try container.decodeIfPresent([String].self, forKey: .ids)
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(language, forKey: .language)
        try container.encode(goAction, forKey: .goAction)
        try container.encodeIfPresent(version, forKey: .version)
        try container.encodeIfPresent(ids, forKey: .ids)
    }
}
public struct GoCommandResult: Codable, Equatable, Sendable {
    public let goToolchain: CompiledToolchainSnapshot
    public let reclaimItems: [CompiledReclaimItem]
    public let removedTitles: [String]
    public init(goToolchain: CompiledToolchainSnapshot, reclaimItems: [CompiledReclaimItem] = [], removedTitles: [String] = []) {
        self.goToolchain = goToolchain; self.reclaimItems = reclaimItems; self.removedTitles = removedTitles
    }
}
public enum ProjectCompiledSiteAction: String, Codable, Equatable, Sendable { case inspect, start, stop, rebuild, route, runCommand, commandList, configureEnvironment, useManagedDatabase, useManagedRedis, profile, stopProfile, advisories }

public struct AdvisoryFinding: Codable, Equatable, Sendable {
    public let packageName: String
    public let affectedVersion: String
    public let fixedVersions: [String]
    public let advisoryID: String
    public let title: String
    public init(packageName: String, affectedVersion: String, fixedVersions: [String], advisoryID: String, title: String) {
        self.packageName = packageName; self.affectedVersion = affectedVersion; self.fixedVersions = fixedVersions; self.advisoryID = advisoryID; self.title = title
    }
}
public struct ProjectCompiledSiteParams: Codable, Equatable, Sendable {
    public let selector: String?
    public let workingDirectory: String
    public let compiledAction: ProjectCompiledSiteAction
    public let rebuildOnSave: Bool?
    public let hostname: String?
    public let secure: Bool?
    public let commandName: String?
    public let commandArguments: [String]?
    public let databaseKind: String?
    public init(selector: String?, workingDirectory: String, compiledAction: ProjectCompiledSiteAction, rebuildOnSave: Bool? = nil, hostname: String? = nil, secure: Bool? = nil, commandName: String? = nil, commandArguments: [String]? = nil, databaseKind: String? = nil) {
        self.selector = selector; self.workingDirectory = workingDirectory; self.compiledAction = compiledAction; self.rebuildOnSave = rebuildOnSave; self.hostname = hostname; self.secure = secure; self.commandName = commandName; self.commandArguments = commandArguments; self.databaseKind = databaseKind
    }
}
public struct ProjectCompiledSiteResult: Codable, Equatable, Sendable {
    public let compiledSiteMarker: String
    public let compiledSite: CompiledSiteSnapshot?
    public let route: Route?
    public let commandOutput: String?
    public let commandExitCode: Int32?
    public let availableCommands: [String]?
    public let detail: String?
    public let advisories: [AdvisoryFinding]?
    public let profileURL: String?
    public let profileRecording: Bool?
    public init(compiledSite: CompiledSiteSnapshot?, route: Route? = nil, commandOutput: String? = nil, commandExitCode: Int32? = nil, availableCommands: [String]? = nil, detail: String? = nil, advisories: [AdvisoryFinding]? = nil, profileURL: String? = nil, profileRecording: Bool? = nil) {
        compiledSiteMarker = "projectCompiledSite"
        self.compiledSite = compiledSite; self.route = route; self.commandOutput = commandOutput; self.commandExitCode = commandExitCode; self.availableCommands = availableCommands; self.detail = detail; self.advisories = advisories; self.profileURL = profileURL; self.profileRecording = profileRecording
    }
}
public enum LaravelCommandAction: String, Codable, Equatable, Sendable { case inspect, install }
public struct LaravelCommandParams: Codable, Equatable, Sendable {
    public let laravelAction: LaravelCommandAction
    public init(laravelAction: LaravelCommandAction) { self.laravelAction = laravelAction }
}
public struct LaravelCommandResult: Codable, Equatable, Sendable {
    public let laravelMarker: String
    public let installed: Bool
    public let version: String?
    public let executablePath: String?
    public let detail: String?
    public init(installed: Bool, version: String? = nil, executablePath: String? = nil, detail: String? = nil) {
        laravelMarker = "laravelCommand"
        self.installed = installed; self.version = version; self.executablePath = executablePath; self.detail = detail
    }
}
public struct LogsCatalogResult: Codable, Equatable, Sendable { public let logs: [CoreLogEntry]; public init(logs: [CoreLogEntry]) { self.logs = logs } }
public struct ProjectLogsCatalogResult: Codable, Equatable, Sendable { public let projectLogs: [CoreLogEntry]; public init(projectLogs: [CoreLogEntry]) { self.projectLogs = projectLogs } }
public struct ProjectLogSourceResult: Codable, Equatable, Sendable { public let source: CoreLogEntry; public init(source: CoreLogEntry) { self.source = source } }
public struct LogsTailResult: Codable, Equatable, Sendable { public let tail: CoreLogTail; public init(tail: CoreLogTail) { self.tail = tail } }

public enum ServiceInstanceEndpointWire: Codable, Equatable, Sendable {
    case mysql(port: Int), postgresql(port: Int), redis(port: Int), valkey(port: Int), mailpit(smtpPort: Int, httpPort: Int)
    public init(_ endpoint: ServiceInstanceEndpoint) {
        let ports = endpoint.portNumbers
        switch endpoint.kind {
        case .mysql: self = .mysql(port: ports.first)
        case .postgresql: self = .postgresql(port: ports.first)
        case .redis: self = .redis(port: ports.first)
        case .valkey: self = .valkey(port: ports.first)
        case .mailpit: self = .mailpit(smtpPort: ports.first, httpPort: ports.second!)
        }
    }
    public var displayEndpoints: [String] {
        switch self {
        case .mysql(let port): ["mysql 127.0.0.1:\(port)"]
        case .postgresql(let port): ["postgresql 127.0.0.1:\(port)"]
        case .redis(let port): ["redis 127.0.0.1:\(port)"]
        case .valkey(let port): ["valkey 127.0.0.1:\(port)"]
        case .mailpit(let smtp, let http): ["smtp 127.0.0.1:\(smtp)", "http 127.0.0.1:\(http)"]
        }
    }
}

public struct ServiceInstanceRecordWire: Codable, Equatable, Sendable {
    public let kind: ProjectServiceKind
    public let name: ProjectInstanceName
    public let packageIdentifier: String
    public let endpoint: ServiceInstanceEndpointWire
    public let dataDirectory: String
    public init(_ record: ServiceInstanceRecord) { kind = record.id.kind; name = record.id.name; packageIdentifier = record.packageIdentifier; endpoint = .init(record.endpoint); dataDirectory = record.dataDirectory }
    public init(kind: ProjectServiceKind, name: ProjectInstanceName, packageIdentifier: String, endpoint: ServiceInstanceEndpointWire, dataDirectory: String) { self.kind = kind; self.name = name; self.packageIdentifier = packageIdentifier; self.endpoint = endpoint; self.dataDirectory = dataDirectory }
}

public enum ServiceInstanceClaimWire: Codable, Equatable, Sendable {
    case manual
    case project(projectID: ProjectID, alias: ProjectBindingAlias, version: String?)
    public init(_ claim: ServiceInstanceClaim) {
        switch claim {
        case .manual: self = .manual
        case .project(let projectID, let binding): self = .project(projectID: projectID, alias: binding.alias, version: binding.version)
        }
    }
}

public struct ServiceInstanceInventoryEntryWire: Codable, Equatable, Sendable {
    public let instance: ServiceInstanceRecordWire
    public let owners: [ServiceInstanceClaimWire]
    public let assessedHealth: String?
    public let eligibleForProjectBinding: Bool?
    public var identity: String { "\(instance.kind.rawValue):\(instance.name.value)" }
    public init(_ entry: ServiceInstanceInventoryEntry, assessedHealth: String? = nil, eligibleForProjectBinding: Bool? = nil) { instance = .init(entry.record); owners = entry.claims.map(ServiceInstanceClaimWire.init); self.assessedHealth = assessedHealth; self.eligibleForProjectBinding = eligibleForProjectBinding }
    public init(instance: ServiceInstanceRecordWire, owners: [ServiceInstanceClaimWire], assessedHealth: String? = nil, eligibleForProjectBinding: Bool? = nil) { self.instance = instance; self.owners = owners; self.assessedHealth = assessedHealth; self.eligibleForProjectBinding = eligibleForProjectBinding }
}

public struct ServiceInstanceInventoryResult: Codable, Equatable, Sendable {
    public let entries: [ServiceInstanceInventoryEntryWire]
    public init(_ snapshot: ServiceInstanceInventorySnapshot) { entries = snapshot.entries.map { ServiceInstanceInventoryEntryWire($0) } }
    public init(entries: [ServiceInstanceInventoryEntryWire]) { self.entries = entries }
}

public enum ServiceDataBackupAction: String, Codable, Sendable { case create, inspect, verify, preview, apply }
public struct ServiceDataBackupRequest: Codable, Equatable, Sendable {
    public let backupAction: ServiceDataBackupAction
    public let kind: ProjectServiceKind?
    public let name: String?
    public let path: String
    public let token: String?
    public init(backupAction: ServiceDataBackupAction, kind: ProjectServiceKind? = nil, name: String? = nil, path: String, token: String? = nil) { self.backupAction = backupAction; self.kind = kind; self.name = name; self.path = path; self.token = token }
}
public struct ServiceDataBackupResult: Codable, Equatable, Sendable {
    public let backupAction: ServiceDataBackupAction
    public let backup: ServiceDataBackupInspection?
    public let token: String?
    public let expiresAt: Date?
    public let recoveryPath: String?
    public let retainedRollbackPath: String?
    public init(backupAction: ServiceDataBackupAction, backup: ServiceDataBackupInspection? = nil, token: String? = nil, expiresAt: Date? = nil, recoveryPath: String? = nil, retainedRollbackPath: String? = nil) { self.backupAction = backupAction; self.backup = backup; self.token = token; self.expiresAt = expiresAt; self.recoveryPath = recoveryPath; self.retainedRollbackPath = retainedRollbackPath }
}

public enum ServiceInstanceLifecycleAction: String, Codable, Sendable { case create, status, start, stop, remove }
public struct ServiceInstanceLifecycleRequest: Codable, Equatable, Sendable {
    public let kind: ProjectServiceKind
    public let action: ServiceInstanceLifecycleAction
    public let name: String
    public let port: Int?
    public init(kind: ProjectServiceKind = .postgresql, action: ServiceInstanceLifecycleAction, name: String, port: Int? = nil) { self.kind = kind; self.action = action; self.name = name; self.port = port }
    private enum CodingKeys: String, CodingKey { case kind, action, name, port }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        kind = try values.decodeIfPresent(ProjectServiceKind.self, forKey: .kind) ?? .postgresql
        action = try values.decode(ServiceInstanceLifecycleAction.self, forKey: .action)
        name = try values.decode(String.self, forKey: .name)
        port = try values.decodeIfPresent(Int.self, forKey: .port)
    }
}
public struct ServiceInstanceLifecycleResult: Codable, Equatable, Sendable {
    public let instance: ServiceInstanceRecordWire?
    public let health: String
    public let pid: Int32?
    public init(instance: ServiceInstanceRecordWire?, health: String, pid: Int32?) { self.instance = instance; self.health = health; self.pid = pid }
}

public enum ResponseResult: Codable, Equatable, Sendable {
    case nodeCommand(NodeCommandResult)
    case handshake(HandshakeResult)
    case status(CoreStatusResponse)
    case shutdown(CoreShutdownResponse)
    case projectMutation(ProjectMutationResult)
    case projectList(ProjectListResult)
    case projectEnvironment(ProjectEnvironmentResult)
    case projectAdoptionPreview(ProjectAdoptionPreviewResult)
    case projectAdoptionApply(ProjectAdoptionApplyResult)
    case projectObservationSnapshot(ProjectObservationSnapshotResult)
    case projectPlan(ProjectReconciliationPlanResult)
    case projectActivation(ProjectReconciliationExecutionResponse)
    case projectPHP(ProjectPHPSelection)
    case projectPHPSelections(ProjectPHPSelectionsResult)
    case parkedPathMutation(ParkedPathMutationResult)
    case parkedPathList(ParkedPathListResult)
    case phpVersions(PHPVersionsResult)
    case phpCatalog(PHPRuntimeCatalogResult)
    case phpUpdateResult(PHPUpdateResult)
    case phpDefaultSelection(PHPDefaultSelectionResult)
    case phpOperation(PHPOperationResult)
    case phpStatus(PHPStatusResult)
    case phpConfiguration(PHPConfigurationResult)
    case mysqlVersions(MySQLVersionsResult)
    case mysqlStatus(MySQLStatusResult)
    case mailpitVersions(MailpitVersionsResult)
    case mailpitStatus(MailpitStatusResult)
    case caddyVersions(CaddyVersionsResult)
    case postgresqlInstall(PostgreSQLInstallResult)
    case meilisearchStatus(MeilisearchStatusResult)
    case mariaDBStatus(MariaDBStatusResult)
    case minioStatus(MinIOStatusResult)
    case typesenseStatus(TypesenseStatusResult)
    case mongoDBStatus(MongoDBStatusResult)
    case cloudflareTunnelStatus(CloudflareTunnelStatusResult)
    case phpExec(PHPExecResult)
    case phpResolve(PHPResolveResult)
    case routingStatus(RouterStatusResult)
    case routeList(RouteListResult)
    case routeObservedList(RouteObservedListResult)
    case routeMutation(RouteIntent)
    case routeAssociation(RouteProjectAssociationResult)
    case routePHPTargetUpdate(RoutePHPTargetUpdateResult)
    case localProxyList(LocalProxyListResult)
    case localProxyMutation(LocalProxyMutationResult)
    case dnsStatus(DNSStatusResult)
    case tlsStatus(TLSStatusResult)
    case tlsTrust(TLSTrustResultWire)
    case portsStatus(PortsStatusResult)
    case logsCatalog(LogsCatalogResult)
    case logsTail(LogsTailResult)
    case projectLogs(ProjectLogsCatalogResult)
    case projectLogSource(ProjectLogSourceResult)
    case projectDevProcess(ProjectDevProcessResult)
    case rustCommand(RustCommandResult)
    case goCommand(GoCommandResult)
    case projectCompiledSite(ProjectCompiledSiteResult)
    case laravelCommand(LaravelCommandResult)
    case projectDatabase(ProjectDatabaseResult)
    case projectEnvironmentFile(ProjectEnvironmentFileResult)
    case serviceInstances(ServiceInstanceInventoryResult)
    case serviceInstanceLifecycle(ServiceInstanceLifecycleResult)
    case serviceDataBackup(ServiceDataBackupResult)
    case raw(JSONValue)

    public func encode(to encoder: Encoder) throws {
        switch self {
        case .handshake(let value): try value.encode(to: encoder)
        case .status(let value): try value.encode(to: encoder)
        case .shutdown(let value): try value.encode(to: encoder)
        case .nodeCommand(let value): try value.encode(to: encoder)
        case .projectMutation(let value): try value.encode(to: encoder)
        case .projectList(let value): try value.encode(to: encoder)
        case .projectEnvironment(let value): try value.encode(to: encoder)
        case .projectAdoptionPreview(let value): try value.encode(to: encoder)
        case .projectAdoptionApply(let value): try value.encode(to: encoder)
        case .projectObservationSnapshot(let value): try value.encode(to: encoder)
        case .projectPlan(let value): try value.encode(to: encoder)
        case .projectActivation(let value): try value.encode(to: encoder)
        case .projectPHP(let value): try value.encode(to: encoder)
        case .projectPHPSelections(let value): try value.encode(to: encoder)
        case .parkedPathMutation(let value): try value.encode(to: encoder)
        case .parkedPathList(let value): try value.encode(to: encoder)
        case .phpVersions(let value): try value.encode(to: encoder)
        case .phpUpdateResult(let value): try value.encode(to: encoder)
        case .phpCatalog(let value): try value.encode(to: encoder)
        case .phpDefaultSelection(let value): try value.encode(to: encoder)
        case .phpOperation(let value): try value.encode(to: encoder)
        case .phpStatus(let value): try value.encode(to: encoder)
        case .phpConfiguration(let value): try value.encode(to: encoder)
        case .mysqlVersions(let value): try value.encode(to: encoder)
        case .mysqlStatus(let value): try value.encode(to: encoder)
        case .mailpitVersions(let value): try value.encode(to: encoder)
        case .mailpitStatus(let value): try value.encode(to: encoder)
        case .caddyVersions(let value): try value.encode(to: encoder)
        case .postgresqlInstall(let value): try value.encode(to: encoder)
        case .meilisearchStatus(let value): try value.encode(to: encoder)
        case .mariaDBStatus(let value): try value.encode(to: encoder)
        case .minioStatus(let value): try value.encode(to: encoder)
        case .typesenseStatus(let value): try value.encode(to: encoder)
        case .mongoDBStatus(let value): try value.encode(to: encoder)
        case .cloudflareTunnelStatus(let value): try value.encode(to: encoder)
        case .phpExec(let value): try value.encode(to: encoder)
        case .phpResolve(let value): try value.encode(to: encoder)
        case .routingStatus(let value): try value.encode(to: encoder)
        case .routeList(let value): try value.encode(to: encoder)
        case .routeObservedList(let value): try value.encode(to: encoder)
        case .routeMutation(let value): try value.encode(to: encoder)
        case .routeAssociation(let value): try value.encode(to: encoder)
        case .routePHPTargetUpdate(let value): try value.encode(to: encoder)
        case .localProxyList(let value): try value.encode(to: encoder)
        case .localProxyMutation(let value): try value.encode(to: encoder)
        case .dnsStatus(let value): try value.encode(to: encoder)
        case .tlsStatus(let value): try value.encode(to: encoder)
        case .tlsTrust(let value): try value.encode(to: encoder)
        case .portsStatus(let value): try value.encode(to: encoder)
        case .logsCatalog(let value): try value.encode(to: encoder)
        case .logsTail(let value): try value.encode(to: encoder)
        case .projectLogs(let value): try value.encode(to: encoder)
        case .projectLogSource(let value): try value.encode(to: encoder)
        case .projectDevProcess(let value): try value.encode(to: encoder)
        case .rustCommand(let value): try value.encode(to: encoder)
        case .goCommand(let value): try value.encode(to: encoder)
        case .projectCompiledSite(let value): try value.encode(to: encoder)
        case .laravelCommand(let value): try value.encode(to: encoder)
        case .projectDatabase(let value): try value.encode(to: encoder)
        case .projectEnvironmentFile(let value): try value.encode(to: encoder)
        case .serviceInstances(let value): try value.encode(to: encoder)
        case .serviceInstanceLifecycle(let value): try value.encode(to: encoder)
        case .serviceDataBackup(let value): try value.encode(to: encoder)
        case .raw(let value): try value.encode(to: encoder)
        }
    }

    public init(from decoder: Decoder) throws {
        let value = try JSONValue(from: decoder)
        let data = try IPCCodec.encode(value)
        guard case .object(let fields) = value else { self = .raw(value); return }
        if fields["nodeResult"] != nil, let result = try? IPCCodec.decode(NodeCommandResult.self, from: data) { self = .nodeCommand(result) }
        else if fields["rustToolchain"] != nil, let result = try? IPCCodec.decode(RustCommandResult.self, from: data) { self = .rustCommand(result) }
        else if fields["goToolchain"] != nil, let result = try? IPCCodec.decode(GoCommandResult.self, from: data) { self = .goCommand(result) }
        else if fields["compiledSiteMarker"] != nil, let result = try? IPCCodec.decode(ProjectCompiledSiteResult.self, from: data) { self = .projectCompiledSite(result) }
        else if fields["laravelMarker"] != nil, let result = try? IPCCodec.decode(LaravelCommandResult.self, from: data) { self = .laravelCommand(result) }
        else if fields["components"] != nil, let result = try? IPCCodec.decode(CoreShutdownResponse.self, from: data) { self = .shutdown(result) }
        else if fields["core"] != nil, let result = try? IPCCodec.decode(CoreStatusResponse.self, from: data) { self = .status(result) }
        else if fields["coreVersion"] != nil, let result = try? IPCCodec.decode(HandshakeResult.self, from: data) { self = .handshake(result) }
        else if fields["projects"] != nil, let result = try? IPCCodec.decode(ProjectListResult.self, from: data) { self = .projectList(result) }
        else if fields["report"] != nil, let result = try? IPCCodec.decode(ProjectEnvironmentResult.self, from: data) { self = .projectEnvironment(result) }
        else if fields["preview"] != nil, fields["confirmation"] != nil, let result = try? IPCCodec.decode(ProjectAdoptionPreviewResult.self, from: data) { self = .projectAdoptionPreview(result) }
        else if fields["manifestCreated"] != nil, let result = try? IPCCodec.decode(ProjectAdoptionApplyResult.self, from: data) { self = .projectAdoptionApply(result) }
        else if fields["snapshotID"] != nil, let result = try? IPCCodec.decode(ProjectObservationSnapshotResult.self, from: data) { self = .projectObservationSnapshot(result) }
        else if fields["plan"] != nil, let result = try? IPCCodec.decode(ProjectReconciliationPlanResult.self, from: data) { self = .projectPlan(result) }
        else if fields["execution"] != nil, let result = try? IPCCodec.decode(ProjectReconciliationExecutionResponse.self, from: data) { self = .projectActivation(result) }
        else if fields["selections"] != nil, let result = try? IPCCodec.decode(ProjectPHPSelectionsResult.self, from: data) { self = .projectPHPSelections(result) }
        else if fields["overrideVersion"] != nil || fields["effectiveVersion"] != nil || fields["defaultVersion"] != nil || fields["observedVersion"] != nil || fields["available"] != nil, let result = try? IPCCodec.decode(ProjectPHPSelection.self, from: data) { self = .projectPHP(result) }
        else if fields["project"] != nil, let result = try? IPCCodec.decode(ProjectMutationResult.self, from: data) { self = .projectMutation(result) }
        else if fields["paths"] != nil, let result = try? IPCCodec.decode(ParkedPathListResult.self, from: data) { self = .parkedPathList(result) }
        else if fields["path"] != nil, let result = try? IPCCodec.decode(ParkedPathMutationResult.self, from: data) { self = .parkedPathMutation(result) }
        else if fields["mysql"] != nil, let result = try? IPCCodec.decode(MySQLVersionsResult.self, from: data) { self = .mysqlVersions(result) }
        else if fields["mysql"] != nil, let result = try? IPCCodec.decode(MySQLStatusResult.self, from: data) { self = .mysqlStatus(result) }
        else if fields["mailpit"] != nil, let result = try? IPCCodec.decode(MailpitVersionsResult.self, from: data) { self = .mailpitVersions(result) }
        else if fields["mailpit"] != nil, let result = try? IPCCodec.decode(MailpitStatusResult.self, from: data) { self = .mailpitStatus(result) }
        else if fields["caddy"] != nil, let result = try? IPCCodec.decode(CaddyVersionsResult.self, from: data) { self = .caddyVersions(result) }
        else if fields["packageIdentifier"] != nil, let result = try? IPCCodec.decode(PostgreSQLInstallResult.self, from: data) { self = .postgresqlInstall(result) }
        else if fields["meilisearch"] != nil, let result = try? IPCCodec.decode(MeilisearchStatusResult.self, from: data) { self = .meilisearchStatus(result) }
        else if fields["mariadb"] != nil, let result = try? IPCCodec.decode(MariaDBStatusResult.self, from: data) { self = .mariaDBStatus(result) }
        else if fields["minio"] != nil, let result = try? IPCCodec.decode(MinIOStatusResult.self, from: data) { self = .minioStatus(result) }
        else if fields["typesense"] != nil, let result = try? IPCCodec.decode(TypesenseStatusResult.self, from: data) { self = .typesenseStatus(result) }
        else if fields["mongodb"] != nil, let result = try? IPCCodec.decode(MongoDBStatusResult.self, from: data) { self = .mongoDBStatus(result) }
        else if fields["tunnel"] != nil, let result = try? IPCCodec.decode(CloudflareTunnelStatusResult.self, from: data) { self = .cloudflareTunnelStatus(result) }
        else if fields["projectIssues"] != nil, let result = try? IPCCodec.decode(PHPDefaultSelectionResult.self, from: data) { self = .phpDefaultSelection(result) }
        else if fields["catalog"] != nil, let result = try? IPCCodec.decode(PHPRuntimeCatalogResult.self, from: data) { self = .phpCatalog(result) }

        else if fields["convergence"] != nil, let result = try? IPCCodec.decode(PHPUpdateResult.self, from: data) { self = .phpUpdateResult(result) }
        else if fields["operation"] != nil, let result = try? IPCCodec.decode(PHPOperationResult.self, from: data) { self = .phpOperation(result) }
        else if fields["available"] != nil, let result = try? IPCCodec.decode(PHPVersionsResult.self, from: data) { self = .phpVersions(result) }
        else if fields["status"] != nil, let result = try? IPCCodec.decode(PHPStatusResult.self, from: data) { self = .phpStatus(result) }
        else if fields["defaultSettings"] != nil, let result = try? IPCCodec.decode(PHPConfigurationResult.self, from: data) { self = .phpConfiguration(result) }
        else if fields["exitStatus"] != nil, let result = try? IPCCodec.decode(PHPExecResult.self, from: data) { self = .phpExec(result) }
        else if fields["cliPath"] != nil, let result = try? IPCCodec.decode(PHPResolveResult.self, from: data) { self = .phpResolve(result) }
        else if fields["router"] != nil, let result = try? IPCCodec.decode(RouterStatusResult.self, from: data) { self = .routingStatus(result) }
        else if fields["routes"] != nil, let result = try? IPCCodec.decode(RouteListResult.self, from: data) { self = .routeList(result) }
        else if fields["observedRoutes"] != nil || fields["unavailableReason"] != nil, let result = try? IPCCodec.decode(RouteObservedListResult.self, from: data) { self = .routeObservedList(result) }
        else if fields["route"] != nil, fields["state"] != nil, let result = try? IPCCodec.decode(RouteProjectAssociationResult.self, from: data) { self = .routeAssociation(result) }
        else if fields["observation"] != nil, let result = try? IPCCodec.decode(RoutePHPTargetUpdateResult.self, from: data) { self = .routePHPTargetUpdate(result) }
        else if fields["proxies"] != nil, let result = try? IPCCodec.decode(LocalProxyListResult.self, from: data) { self = .localProxyList(result) }
        else if fields["proxy"] != nil, fields["created"] != nil, let result = try? IPCCodec.decode(LocalProxyMutationResult.self, from: data) { self = .localProxyMutation(result) }
        else if fields["route"] != nil, let result = try? IPCCodec.decode(RouteIntent.self, from: data) { self = .routeMutation(result) }
        else if fields["dns"] != nil, let result = try? IPCCodec.decode(DNSStatusResult.self, from: data) { self = .dnsStatus(result) }
         else if fields["result"] != nil, let result = try? IPCCodec.decode(TLSTrustResultWire.self, from: data) { self = .tlsTrust(result) }
         else if fields["tls"] != nil, let result = try? IPCCodec.decode(TLSStatusResult.self, from: data) { self = .tlsStatus(result) }
        else if fields["ports"] != nil, let result = try? IPCCodec.decode(PortsStatusResult.self, from: data) { self = .portsStatus(result) }
        else if fields["logs"] != nil, let result = try? IPCCodec.decode(LogsCatalogResult.self, from: data) { self = .logsCatalog(result) }
        else if fields["projectLogs"] != nil, let result = try? IPCCodec.decode(ProjectLogsCatalogResult.self, from: data) { self = .projectLogs(result) }
        else if fields["source"] != nil, let result = try? IPCCodec.decode(ProjectLogSourceResult.self, from: data) { self = .projectLogSource(result) }
        else if fields["snapshot"] != nil, let result = try? IPCCodec.decode(ProjectDatabaseResult.self, from: data) { self = .projectDatabase(result) }
        else if fields["fileSnapshot"] != nil, let result = try? IPCCodec.decode(ProjectEnvironmentFileResult.self, from: data) { self = .projectEnvironmentFile(result) }
        else if fields["process"] != nil, let result = try? IPCCodec.decode(ProjectDevProcessResult.self, from: data) { self = .projectDevProcess(result) }
        else if fields["tail"] != nil, let result = try? IPCCodec.decode(LogsTailResult.self, from: data) { self = .logsTail(result) }
        else if fields["entries"] != nil, let result = try? IPCCodec.decode(ServiceInstanceInventoryResult.self, from: data) { self = .serviceInstances(result) }
        else if fields["backupAction"] != nil, let result = try? IPCCodec.decode(ServiceDataBackupResult.self, from: data) { self = .serviceDataBackup(result) }
        else if fields["health"] != nil, let result = try? IPCCodec.decode(ServiceInstanceLifecycleResult.self, from: data) { self = .serviceInstanceLifecycle(result) }
        else { self = .raw(value) }
    }
}

public struct IPCResponse: Codable, Equatable, Sendable {
    public let id: UUID
    public let protocolVersion: Int
    public let result: ResponseResult?
    public let error: IPCErrorPayload?

    public init(id: UUID, result: ResponseResult, protocolVersion: Int = ProtocolVersion.v1.rawValue) { self.id = id; self.protocolVersion = protocolVersion; self.result = result; self.error = nil }
    public init(id: UUID, error: IPCErrorPayload, protocolVersion: Int = ProtocolVersion.v1.rawValue) { self.id = id; self.protocolVersion = protocolVersion; self.result = nil; self.error = error }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        protocolVersion = try container.decode(Int.self, forKey: .protocolVersion)
        result = try container.decodeIfPresent(ResponseResult.self, forKey: .result)
        error = try container.decodeIfPresent(IPCErrorPayload.self, forKey: .error)
        guard (result != nil) != (error != nil) else { throw IPCModelError.invalidResponseShape }
    }
    private enum CodingKeys: String, CodingKey { case id, protocolVersion, result, error }
}

public enum IPCModelError: Error, Equatable, Sendable { case invalidResponseShape }

public indirect enum JSONValue: Codable, Equatable, Sendable {
    case string(String), number(Double), bool(Bool), object([String: JSONValue]), array([JSONValue]), null
    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null }
        else if let value = try? container.decode(Bool.self) { self = .bool(value) }
        else if let value = try? container.decode(Double.self) { self = .number(value) }
        else if let value = try? container.decode(String.self) { self = .string(value) }
        else if let value = try? container.decode([String: JSONValue].self) { self = .object(value) }
        else { self = .array(try container.decode([JSONValue].self)) }
    }
    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self { case .string(let v): try container.encode(v); case .number(let v): try container.encode(v); case .bool(let v): try container.encode(v); case .object(let v): try container.encode(v); case .array(let v): try container.encode(v); case .null: try container.encodeNil() }
    }
}

private struct EmptyParams: Codable {}

public enum IPCCodec {
    public static func encode<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; return try encoder.encode(value)
    }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try JSONDecoder().decode(type, from: data) }
}
