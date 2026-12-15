import Foundation
import Yams

public enum ProjectEnvironmentFileState: String, Codable, Equatable, Sendable {
    case absent
    case valid
    case invalid
}

public enum ProjectEnvironmentSeverity: String, Codable, Sendable {
    case info
    case warning
    case error
}

public enum ProjectEnvironmentConfidence: String, Codable, Sendable {
    case high
    case medium
    case low
    case unknown
}

public enum ProjectSecretAvailability: String, Codable, Sendable {
    case available
    case missing
    case unknown
}

public enum ProjectMailAuthenticationRequirement: String, Codable, Sendable {
    case required
    case notRequired
    case unknown
    case notApplicable
}

public enum PHPResolutionState: String, Codable, Sendable {
    case notRequested
    case resolved
    case unavailable
    case invalid
}

public struct PHPRequirement: Codable, Equatable, Sendable {
    public let value: String
    public init(value: String) throws { guard value.range(of: "^[0-9]+\\.[0-9]+(?:\\.[0-9]+)?\\z", options: .regularExpression) != nil else { throw ProjectYAMLError.invalidValue("PHP version requirement") }; self.value = value }
    public func resolveInstalledVersion(from versions: [String]) -> String? {
        if let exactVersion = PHPVersion(value) {
            return versions.first { PHPVersion($0) == exactVersion }
        }
        guard let family = PHPFamily(value)?.description else { return nil }
        return PHPVersionResolver.resolve(family, versionStrings: versions)
    }
    private enum CodingKeys: String, CodingKey { case value }
    public init(from decoder: Decoder) throws { try self.init(value: decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .value)) }
}

public struct NodeRequirement: Codable, Equatable, Sendable {
    public let value: String
    public init(value: String) throws { guard value.range(of: "^[0-9]+(?:\\.[0-9]+\\.[0-9]+)?\\z", options: .regularExpression) != nil else { throw ProjectYAMLError.invalidValue("Node version requirement") }; self.value = value }
    private enum CodingKeys: String, CodingKey { case value }
    public init(from decoder: Decoder) throws { try self.init(value: decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .value)) }
}

public struct ProjectBindingAlias: Codable, Equatable, Hashable, Sendable {
    public let value: String
    public init(_ value: String) throws {
        guard value.range(of: "^[a-z][a-z0-9-]{0,62}\\z", options: .regularExpression) != nil else { throw ProjectYAMLError.invalidValue("service alias '\(value)'") }
        self.value = value
    }
    public init(from decoder: Decoder) throws { try self.init(try decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(value) }
}

public struct ProjectInstanceName: Codable, Equatable, Hashable, Sendable {
    public let value: String
    public init(_ value: String) throws {
        guard value.range(of: "^[a-zA-Z0-9][a-zA-Z0-9_-]{0,62}\\z", options: .regularExpression) != nil else { throw ProjectYAMLError.invalidValue("service instance '\(value)'") }
        self.value = value
    }
    public init(from decoder: Decoder) throws { try self.init(try decoder.singleValueContainer().decode(String.self)) }
    public func encode(to encoder: Encoder) throws { var c = encoder.singleValueContainer(); try c.encode(value) }
}

public enum ProjectServiceKind: String, Codable, Equatable, Hashable, Sendable {
    case mysql, postgresql, redis, valkey, mailpit
}

public struct ProjectServiceBinding: Codable, Equatable, Hashable, Sendable {
    public let alias: ProjectBindingAlias
    public let kind: ProjectServiceKind
    public let instance: ProjectInstanceName
    public let version: String?

    public init(alias: ProjectBindingAlias, kind: ProjectServiceKind, instance: ProjectInstanceName, version: String? = nil) throws {
        if let version, version.range(of: "^[A-Za-z0-9][A-Za-z0-9.+_-]*\\z", options: .regularExpression) == nil { throw ProjectYAMLError.invalidValue("service package version") }
        self.alias = alias
        self.kind = kind
        self.instance = instance
        self.version = version
    }

    private enum CodingKeys: String, CodingKey { case alias, kind, instance, version }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(alias: c.decode(ProjectBindingAlias.self, forKey: .alias), kind: c.decode(ProjectServiceKind.self, forKey: .kind), instance: c.decode(ProjectInstanceName.self, forKey: .instance), version: c.decodeIfPresent(String.self, forKey: .version))
    }
}

public struct ProjectWebRequirement: Codable, Equatable, Sendable {
    public let host: String?
    public let documentRoot: String?
    public let secure: Bool?
    public let createRoute: Bool

    public init(host: String? = nil, documentRoot: String? = nil, secure: Bool? = nil, createRoute: Bool = false) throws {
        guard host != nil || documentRoot != nil || secure != nil else { throw ProjectYAMLError.invalidValue("web must declare at least one field") }
        if let host, host.range(of: "^[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?(?:\\.[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?)*\\z", options: .regularExpression) == nil { throw ProjectYAMLError.invalidValue("web.host") }
        if let documentRoot, documentRoot.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) { throw ProjectYAMLError.invalidValue("web.documentRoot must not contain control characters") }
        if let documentRoot, documentRoot != "", documentRoot != "." {
            let components = documentRoot.split(separator: "/", omittingEmptySubsequences: false)
            guard !documentRoot.hasPrefix("/"), components.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }) else { throw ProjectYAMLError.invalidValue("web.documentRoot must be a relative path within the project") }
        }
        self.host = host
        self.documentRoot = documentRoot
        self.secure = secure
        self.createRoute = createRoute
    }

    private enum CodingKeys: String, CodingKey { case host, documentRoot, secure, createRoute }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(host: c.decodeIfPresent(String.self, forKey: .host), documentRoot: c.decodeIfPresent(String.self, forKey: .documentRoot), secure: c.decodeIfPresent(Bool.self, forKey: .secure), createRoute: c.decodeIfPresent(Bool.self, forKey: .createRoute) ?? false)
    }
}

public struct ProjectEnvironmentSpec: Codable, Equatable, Sendable {
    public let version: Int
    public let php: PHPRequirement?
    public let node: NodeRequirement?
    public let web: ProjectWebRequirement?
    public let services: [ProjectServiceBinding]

    public init(version: Int = 2, php: PHPRequirement? = nil, node: NodeRequirement? = nil, web: ProjectWebRequirement? = nil, services: [ProjectServiceBinding] = []) throws {
        guard version == 1 || version == 2 else { throw ProjectYAMLError.unsupportedVersion(version) }
        guard Set(services.map(\.alias.value)).count == services.count else { throw ProjectYAMLError.invalidValue("duplicate service alias") }
        self.version = version
        self.php = php
        self.node = node
        self.web = web
        self.services = services
    }

    private enum CodingKeys: String, CodingKey { case version, php, node, web, services }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(version: c.decodeIfPresent(Int.self, forKey: .version) ?? 2, php: c.decodeIfPresent(PHPRequirement.self, forKey: .php), node: c.decodeIfPresent(NodeRequirement.self, forKey: .node), web: c.decodeIfPresent(ProjectWebRequirement.self, forKey: .web), services: c.decodeIfPresent([ProjectServiceBinding].self, forKey: .services) ?? [])
    }
}

public struct ProjectMailAuthentication: Codable, Equatable, Sendable {
    public let requirement: ProjectMailAuthenticationRequirement
    public let evidence: [String]

    public init(requirement: ProjectMailAuthenticationRequirement, evidence: [String] = []) {
        self.requirement = requirement
        self.evidence = evidence
    }
}

public struct ProjectDiagnostic: Codable, Equatable, Sendable {
    public let code: String
    public let severity: ProjectEnvironmentSeverity
    public let message: String
    public let suggestion: String?

    public init(code: String, severity: ProjectEnvironmentSeverity, message: String, suggestion: String? = nil) {
        self.code = code
        self.severity = severity
        self.message = message
        self.suggestion = suggestion
    }
}

public struct ProjectEnvironmentIdentity: Codable, Equatable, Sendable {
    public let id: ProjectID?
    public let name: String
    public let path: String
    public let registration: ProjectRegistrationKind
    public let availability: PathAvailability

    public init(project: Project) {
        id = project.id
        name = project.name
        path = project.rootPath.string
        registration = project.registrationKind
        availability = project.availability
    }
}

public struct ProjectFrameworkInspection: Codable, Equatable, Sendable {
    public let framework: String
    public let confidence: ProjectEnvironmentConfidence
    public let evidence: [String]
    public let suggestedDocumentRoot: String?
    public let composerPHPRequirement: String?

    public init(framework: String, confidence: ProjectEnvironmentConfidence, evidence: [String], suggestedDocumentRoot: String? = nil, composerPHPRequirement: String? = nil) {
        self.framework = framework
        self.confidence = confidence
        self.evidence = evidence
        self.suggestedDocumentRoot = suggestedDocumentRoot
        self.composerPHPRequirement = composerPHPRequirement
    }
}

public struct ProjectDesiredEnvironment: Codable, Equatable, Sendable {
    public let file: ProjectEnvironmentFileState
    public let fileError: String?
    public let php: String?
    public let secureWeb: Bool?
    public let mysql: Bool?
    public let mailpit: Bool?

    public init(file: ProjectEnvironmentFileState, fileError: String? = nil, php: String? = nil, secureWeb: Bool? = nil, mysql: Bool? = nil, mailpit: Bool? = nil) {
        self.file = file
        self.fileError = fileError
        self.php = php
        self.secureWeb = secureWeb
        self.mysql = mysql
        self.mailpit = mailpit
    }
}

public struct ProjectConfiguredEnvironment: Codable, Equatable, Sendable {
    public let envFile: String
    public let envFilePresent: Bool
    public let dbConnection: String?
    public let dbHost: String?
    public let dbPort: String?
    public let database: String?
    public let dbUsername: String?
    public let usernameConfigured: Bool
    public let password: ProjectSecretAvailability
    public let mailer: String?
    public let mailHost: String?
    public let mailPort: String?
    public let mailEncryption: String?
    public let mailPassword: ProjectSecretAvailability
    public let cacheDriver: String?
    public let cacheHost: String?
    public let cachePort: String?
    public let cachePassword: ProjectSecretAvailability?
    public let interpolationDetected: Bool
    public let source: String

    public init(envFile: String, envFilePresent: Bool, dbConnection: String? = nil, dbHost: String? = nil, dbPort: String? = nil, database: String? = nil, dbUsername: String? = nil, usernameConfigured: Bool = false, password: ProjectSecretAvailability = .unknown, mailer: String? = nil, mailHost: String? = nil, mailPort: String? = nil, mailEncryption: String? = nil, mailPassword: ProjectSecretAvailability = .unknown, cacheDriver: String? = nil, cacheHost: String? = nil, cachePort: String? = nil, cachePassword: ProjectSecretAvailability = .unknown, interpolationDetected: Bool = false, source: String = ".env") {
        self.envFile = envFile
        self.envFilePresent = envFilePresent
        self.dbConnection = dbConnection
        self.dbHost = dbHost
        self.dbPort = dbPort
        self.database = database
        self.dbUsername = dbUsername
        self.usernameConfigured = usernameConfigured
        self.password = password
        self.mailer = mailer
        self.mailHost = mailHost
        self.mailPort = mailPort
        self.mailEncryption = mailEncryption
        self.mailPassword = mailPassword
        self.cacheDriver = cacheDriver
        self.cacheHost = cacheHost
        self.cachePort = cachePort
        self.cachePassword = cachePassword
        self.interpolationDetected = interpolationDetected
        self.source = source
    }
}

public struct ProjectConfigCacheObservation: Codable, Equatable, Sendable {
    public let state: String
    public let cachePath: String
    public let cacheModifiedAt: Date?
    public let envModifiedAt: Date?
    public let envNewerThanCache: Bool?

    public init(state: String, cachePath: String, cacheModifiedAt: Date? = nil, envModifiedAt: Date? = nil, envNewerThanCache: Bool? = nil) {
        self.state = state
        self.cachePath = cachePath
        self.cacheModifiedAt = cacheModifiedAt
        self.envModifiedAt = envModifiedAt
        self.envNewerThanCache = envNewerThanCache
    }
}

public struct ProjectEndpointObservation: Codable, Equatable, Sendable {
    public let configuredHost: String?
    public let configuredPort: String?
    public let expectedHost: String?
    public let expectedPort: Int?
    public let matches: Bool?
    public let effective: String

    public init(configuredHost: String?, configuredPort: String?, expectedHost: String?, expectedPort: Int?, matches: Bool?, effective: String = "unknown") {
        self.configuredHost = configuredHost
        self.configuredPort = configuredPort
        self.expectedHost = expectedHost
        self.expectedPort = expectedPort
        self.matches = matches
        self.effective = effective
    }
}

public struct ProjectObservedPHP: Codable, Equatable, Sendable {
    public let overrideVersion: String?
    public let installedVersions: [String]
    public let invalidVersions: [String]
    public let runningVersions: [String]
    public let resolvedVersion: String?
    public let resolvedState: String
    public let defaultVersion: String?
    public let resolutionState: PHPResolutionState
    public let fpmPID: Int32?
    public let fpmSocket: String?
    public let fpmHealth: String
    public let missingExtensions: [String]

    public init(installedVersions: [String], invalidVersions: [String] = [], runningVersions: [String], resolvedVersion: String?, resolvedState: String, defaultVersion: String?, overrideVersion: String? = nil, resolutionState: PHPResolutionState? = nil, fpmPID: Int32? = nil, fpmSocket: String? = nil, fpmHealth: String? = nil, missingExtensions: [String] = []) {
        self.overrideVersion = overrideVersion
        self.installedVersions = installedVersions
        self.invalidVersions = invalidVersions
        self.runningVersions = runningVersions
        self.resolvedVersion = resolvedVersion
        self.resolvedState = resolvedState
        self.defaultVersion = defaultVersion
        self.resolutionState = resolutionState ?? (resolvedVersion == nil ? .unavailable : .resolved)
        self.fpmPID = fpmPID
        self.fpmSocket = fpmSocket
        self.fpmHealth = fpmHealth ?? (resolvedState == PHPFPMState.running.rawValue ? "healthy" : resolvedState)
        self.missingExtensions = missingExtensions
    }
}

public struct ProjectObservedRoute: Codable, Equatable, Sendable {
    public let intentExists: Bool
    public let hostname: String?
    public let documentRoot: String?
    public let target: String?
    public let tls: TLSMode?
    public let routerState: RouterState
    public let routerHealth: RouterHealth
    public let associationState: RouteAssociationState
    public let associationEvidence: RouteAssociationEvidence
    public let mutationAuthority: RouteMutationAuthority
    public let mutationAuthorityReason: String

    public let runtimeRouteObserved: Bool?

    public let associatedRouteCount: Int?

    public init(intentExists: Bool, hostname: String? = nil, documentRoot: String? = nil, target: String? = nil, tls: TLSMode? = nil, routerState: RouterState, routerHealth: RouterHealth, associationState: RouteAssociationState = .none, associationEvidence: RouteAssociationEvidence = .init(), mutationAuthority: RouteMutationAuthority = .blocked, mutationAuthorityReason: String = "No route association evidence was found.", runtimeRouteObserved: Bool? = nil, associatedRouteCount: Int? = nil) {
        self.intentExists = intentExists
        self.hostname = hostname
        self.documentRoot = documentRoot
        self.target = target
        self.tls = tls
        self.routerState = routerState
        self.routerHealth = routerHealth
        self.associationState = associationState
        self.associationEvidence = associationEvidence
        self.mutationAuthority = mutationAuthority
        self.mutationAuthorityReason = mutationAuthorityReason
        self.runtimeRouteObserved = runtimeRouteObserved
        self.associatedRouteCount = associatedRouteCount
    }
}

public struct ProjectObservedEnvironment: Codable, Equatable, Sendable {
    public let php: ProjectObservedPHP
    public let mysql: MySQLStatus?
    public let mailpit: MailpitStatus?
    public let route: ProjectObservedRoute
    public let dns: DNSStatus
    public let tls: TLSStatus
    public let standardPorts: StandardPortsStatus

    public init(php: ProjectObservedPHP, mysql: MySQLStatus?, mailpit: MailpitStatus?, route: ProjectObservedRoute, dns: DNSStatus, tls: TLSStatus, standardPorts: StandardPortsStatus) {
        self.php = php
        self.mysql = mysql
        self.mailpit = mailpit
        self.route = route
        self.dns = dns
        self.tls = tls
        self.standardPorts = standardPorts
    }
}

public struct ProjectDerivedEnvironment: Codable, Equatable, Sendable {
    public let framework: ProjectFrameworkInspection
    public let phpResolution: String
    public let dbEndpoint: ProjectEndpointObservation
    public let mailEndpoint: ProjectEndpointObservation
    public let mailAuthentication: ProjectMailAuthentication
    public let routeDocumentRootMatches: Bool?
    public let routeTargetMatchesPHP: Bool?
    public let configCache: ProjectConfigCacheObservation

    public init(framework: ProjectFrameworkInspection, phpResolution: String, dbEndpoint: ProjectEndpointObservation, mailEndpoint: ProjectEndpointObservation, mailAuthentication: ProjectMailAuthentication, routeDocumentRootMatches: Bool?, routeTargetMatchesPHP: Bool? = nil, configCache: ProjectConfigCacheObservation) {
        self.framework = framework
        self.phpResolution = phpResolution
        self.dbEndpoint = dbEndpoint
        self.mailEndpoint = mailEndpoint
        self.mailAuthentication = mailAuthentication
        self.routeDocumentRootMatches = routeDocumentRootMatches
        self.routeTargetMatchesPHP = routeTargetMatchesPHP
        self.configCache = configCache
    }
}

public struct ProjectSecretEnvironment: Codable, Equatable, Sendable {
    public let databasePassword: ProjectSecretAvailability
    public let mailPassword: ProjectSecretAvailability
    public let notes: [String]

    public init(databasePassword: ProjectSecretAvailability, mailPassword: ProjectSecretAvailability, notes: [String] = []) {
        self.databasePassword = databasePassword
        self.mailPassword = mailPassword
        self.notes = notes
    }
}

public struct ProjectEnvironmentReport: Codable, Equatable, Sendable {
    public let identity: ProjectEnvironmentIdentity
    public let desired: ProjectDesiredEnvironment
    public let configured: ProjectConfiguredEnvironment
    public let observed: ProjectObservedEnvironment
    public let derived: ProjectDerivedEnvironment
    public let secret: ProjectSecretEnvironment
    public let diagnostics: [ProjectDiagnostic]
    public let routeTargets: [ProjectPHPRouteTargetObservation]
    public let projectSpec: ProjectEnvironmentSpec?
    public let serviceBindings: [ProjectServiceBindingObservation]?
    public let nodeRequirementState: String?
    public let nodeRequirementVersion: String?

    public init(identity: ProjectEnvironmentIdentity, desired: ProjectDesiredEnvironment, configured: ProjectConfiguredEnvironment, observed: ProjectObservedEnvironment, derived: ProjectDerivedEnvironment, secret: ProjectSecretEnvironment, diagnostics: [ProjectDiagnostic], routeTargets: [ProjectPHPRouteTargetObservation] = [], projectSpec: ProjectEnvironmentSpec? = nil, serviceBindings: [ProjectServiceBindingObservation]? = nil, nodeRequirementState: String? = nil, nodeRequirementVersion: String? = nil) {
        self.identity = identity
        self.desired = desired
        self.configured = configured
        self.observed = observed
        self.derived = derived
        self.secret = secret
        self.diagnostics = diagnostics
        self.routeTargets = routeTargets
        self.projectSpec = projectSpec
        self.serviceBindings = serviceBindings
        self.nodeRequirementState = nodeRequirementState
        self.nodeRequirementVersion = nodeRequirementVersion
    }
}

public struct ProjectServiceBindingObservation: Codable, Equatable, Sendable {
    public let binding: ProjectServiceBinding
    public let packageIdentifier: String?
    public let endpoint: [String: String]?
    public let dataDirectory: String?
    public let health: String
    public let claimed: Bool
    public let catalogPersisted: Bool?

    public init(binding: ProjectServiceBinding, packageIdentifier: String?, endpoint: [String: String]?, dataDirectory: String?, health: String, claimed: Bool, catalogPersisted: Bool? = nil) {
        self.binding = binding
        self.packageIdentifier = packageIdentifier
        self.endpoint = endpoint
        self.dataDirectory = dataDirectory
        self.health = health
        self.claimed = claimed
        self.catalogPersisted = catalogPersisted
    }
}

public struct ProjectEnvironmentRequest: Codable, Equatable, Sendable {
    public let selector: String?
    public let workingDirectory: String
    public let snapshotID: UUID?

    public init(selector: String? = nil, workingDirectory: String, snapshotID: UUID? = nil) {
        self.selector = selector
        self.workingDirectory = workingDirectory
        self.snapshotID = snapshotID
    }
}

public enum ProjectEnvironmentInspectionError: Error, Equatable, Sendable {
    case projectNotFound
    case projectNameAmbiguous
    case unavailable
}

public struct ProjectEnvironmentInspector: Sendable {
    private let frameworkDetector: ProjectFrameworkDetector
    private let paths = CanonicalPathService()

    public init(frameworkDetector: ProjectFrameworkDetector = .init()) {
        self.frameworkDetector = frameworkDetector
    }

    public func inspect(project: Project, routes: [RouteIntent], phpPackages: [PHPPackage], phpStatuses: [PHPStatus], phpDefault: String?, phpOverride: String? = nil, mysql: MySQLStatus?, mailpit: MailpitStatus?, router: RouterStatus, dns: DNSStatus, tls: TLSStatus, standardPorts: StandardPortsStatus, invalidPHPVersions: [String] = [], registeredProjects: [Project] = [], runtimeRoutes: [Route]? = nil, pendingTransitions: [RouteTargetTransition] = [], phpMissingExtensions: [String: [String]] = [:]) -> ProjectEnvironmentReport {
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        let framework = frameworkDetector.inspect(root: root)
        let desiredResult = readDesiredState(root: root)
        let declaredRoot = desiredResult.spec.flatMap { $0.version == 2 ? $0.web?.documentRoot : nil }
        let expectedRoot: String?
        if let declaredRoot {
            expectedRoot = validatedDocumentRoot(projectRoot: root, suggested: declaredRoot)
        } else {
            expectedRoot = framework.suggestedDocumentRoot.flatMap { validatedDocumentRoot(projectRoot: root, suggested: $0) }
        }
        let env = readDotenv(root: root)
        let cache = inspectConfigCache(root: root, envPath: root.appendingPathComponent(".env"))
        let route = routeObservation(project: project, framework: framework, expectedDocumentRoot: expectedRoot, routes: routes, router: router, registeredProjects: registeredProjects, runtimeRoutes: runtimeRoutes)
        let observedPHP = observePHP(phpPackages: phpPackages, phpStatuses: phpStatuses, phpDefault: phpDefault, phpOverride: phpOverride, invalidPHPVersions: invalidPHPVersions, missingExtensionsByVersion: phpMissingExtensions)
        let selection = phpOverride ?? phpDefault
        let resolved = observedPHP.resolvedVersion
        let resolvedStatus = resolved.flatMap { version in phpStatuses.first(where: { $0.version == version }) }
        let dbEndpoint = endpointObservation(host: env.dbHost, port: env.dbPort, expectedHost: "127.0.0.1", expectedPort: mysql?.port, matches: endpointMatches(host: env.dbHost, port: env.dbPort, expectedPort: mysql?.port))
        let mailEndpoint = endpointObservation(host: env.mailHost, port: env.mailPort, expectedHost: "127.0.0.1", expectedPort: mailpit?.smtpPort, matches: endpointMatches(host: env.mailHost, port: env.mailPort, expectedPort: mailpit?.smtpPort))
        let mailAuthentication = mailAuthentication(env: env, mailpit: mailpit, endpointMatches: mailEndpoint.matches)
        let routeRootMatch = route.documentRoot.map { path in expectedRoot == normalizedDocumentRoot(path) } ?? false
        let routeTargetMatchesPHP: Bool?
        if let resolvedStatus, let routeIntent = routes.first(where: { $0.route.hostname == route.hostname }), case .fastCGI(let socket, _) = routeIntent.route.target {
            routeTargetMatchesPHP = socket == resolvedStatus.socket
        } else if route.intentExists, resolved != nil {
            routeTargetMatchesPHP = false
        } else {
            routeTargetMatchesPHP = nil
        }
        let derived = ProjectDerivedEnvironment(framework: framework, phpResolution: phpResolution(desired: selection, resolved: resolved), dbEndpoint: dbEndpoint, mailEndpoint: mailEndpoint, mailAuthentication: mailAuthentication, routeDocumentRootMatches: route.documentRoot == nil ? nil : routeRootMatch, routeTargetMatchesPHP: routeTargetMatchesPHP, configCache: cache)
        let observed = ProjectObservedEnvironment(php: observedPHP, mysql: mysql, mailpit: mailpit, route: route, dns: dns, tls: tls, standardPorts: standardPorts)
        let secrets = ProjectSecretEnvironment(databasePassword: env.databasePassword, mailPassword: env.mailPassword, notes: ["Secret values are never returned by inspection."])
        var reportDiagnostics = diagnostics(project: project, desired: desiredResult.state, desiredError: desiredResult.error, framework: framework, env: env, cache: cache, route: route, resolvedPHP: resolved, invalidPHPVersions: invalidPHPVersions, mysql: mysql, mailpit: mailpit, dns: dns, tls: tls, standardPorts: standardPorts, routeRootMatch: derived.routeDocumentRootMatches, dbEndpoint: dbEndpoint, mailEndpoint: mailEndpoint, mailAuthentication: mailAuthentication)
        if observedPHP.installedVersions.isEmpty, resolved == nil, route.target?.hasPrefix("fastcgi ") == true {
            reportDiagnostics.append(.init(code: "PHP_NOT_INSTALLED", severity: .warning, message: "No PHP runtime is installed, so this site cannot run.", suggestion: "Install a PHP version in Settings."))
        }
        if !observedPHP.missingExtensions.isEmpty, let resolved {
            reportDiagnostics.append(.init(code: "PHP_MISSING_EXTENSIONS", severity: .warning, message: "PHP \(resolved) is missing extensions: \(observedPHP.missingExtensions.joined(separator: ", ")). Sites using them (for example SQLite-backed Laravel apps) will fail with driver errors.", suggestion: "Install a complete PHP build in Settings › PHP."))
        }
        let targets = routeTargetObservations(project: project, expectedDocumentRoot: expectedRoot, desiredPHP: selection, resolvedPHP: resolved, routes: routes, runtimeRoutes: runtimeRoutes, phpStatuses: phpStatuses, router: router, association: RouteAssociationClassifier().classify(project: project, framework: framework, routes: routes, registeredProjects: registeredProjects, expectedDocumentRoot: expectedRoot), pendingTransitions: pendingTransitions)
        return ProjectEnvironmentReport(identity: .init(project: project), desired: desiredResult.state, configured: env.configured, observed: observed, derived: derived, secret: secrets, diagnostics: reportDiagnostics, routeTargets: targets, projectSpec: desiredResult.spec)
    }

    public func observePHP(phpPackages: [PHPPackage], phpStatuses: [PHPStatus], phpDefault: String?, phpOverride: String? = nil, invalidPHPVersions: [String] = [], missingExtensionsByVersion: [String: [String]] = [:]) -> ProjectObservedPHP {
        let installed = phpPackages.map(\.version).sorted { (PHPVersion($0) ?? .init(major: 0, minor: 0, patch: 0)) < (PHPVersion($1) ?? .init(major: 0, minor: 0, patch: 0)) }
        let running = phpStatuses.filter { $0.state == .running }.map(\.version).sorted { (PHPVersion($0) ?? .init(major: 0, minor: 0, patch: 0)) < (PHPVersion($1) ?? .init(major: 0, minor: 0, patch: 0)) }
        let selection = phpOverride ?? phpDefault
        let resolved = selection.flatMap { selection in phpOverride != nil ? phpPackages.map(\.version).first(where: { $0 == selection }) : resolvePHP(family: selection, packages: phpPackages) }
        let resolvedStatus = resolved.flatMap { version in phpStatuses.first(where: { $0.version == version }) }
        let phpState = resolved == nil ? "unresolved" : (resolvedStatus?.state.rawValue ?? "not-running")
        let resolutionState: PHPResolutionState
        if selection == nil { resolutionState = .notRequested }
        else if resolved != nil { resolutionState = .resolved }
        else if let family = selection.flatMap(PHPFamily.init), invalidPHPVersions.contains(where: { PHPVersion($0)?.family == family.description }) { resolutionState = .invalid }
        else { resolutionState = .unavailable }
        return ProjectObservedPHP(installedVersions: installed, invalidVersions: invalidPHPVersions.sorted(), runningVersions: running, resolvedVersion: resolved, resolvedState: phpState, defaultVersion: phpDefault, overrideVersion: phpOverride, resolutionState: resolutionState, fpmPID: resolvedStatus?.pid, fpmSocket: resolvedStatus?.socket, fpmHealth: resolvedStatus?.health ?? "not-running", missingExtensions: resolved.flatMap { missingExtensionsByVersion[$0] } ?? [])
    }

    private struct DesiredRead { let state: ProjectDesiredEnvironment; let error: String?; let spec: ProjectEnvironmentSpec? }
    private struct EnvRead { let configured: ProjectConfiguredEnvironment; let dbHost: String?; let dbPort: String?; let mailHost: String?; let mailPort: String?; let databasePassword: ProjectSecretAvailability; let mailPassword: ProjectSecretAvailability }

    private func readDesiredState(root: URL) -> DesiredRead {
        let url = root.appendingPathComponent("vaelen.yml")
        guard FileManager.default.fileExists(atPath: url.path) else { return DesiredRead(state: .init(file: .absent), error: nil, spec: nil) }
        do {
            let contents = try String(contentsOf: url, encoding: .utf8)
            let header = try YAMLDecoder().decode(ProjectEnvironmentVersion.self, from: contents)
            try validateYAMLKeys(contents, version: header.version)
            let spec: ProjectEnvironmentSpec
            let state: ProjectDesiredEnvironment
            if header.version == 1 {
                let value = try YAMLDecoder().decode(ProjectEnvironmentV1YAML.self, from: contents)
                state = .init(file: .valid, php: value.php, secureWeb: value.web?.secure, mysql: value.services?.mysql, mailpit: value.services?.mailpit)
                var bindings: [ProjectServiceBinding] = []
                for (alias, kind, enabled) in [("mysql", ProjectServiceKind.mysql, value.services?.mysql), ("mailpit", ProjectServiceKind.mailpit, value.services?.mailpit)] where enabled == true {
                    bindings.append(try .init(alias: ProjectBindingAlias(alias), kind: kind, instance: ProjectInstanceName("default")))
                }
                let phpRequirement = value.php.flatMap { try? PHPRequirement(value: $0) }
                spec = try ProjectEnvironmentSpec(version: 1, php: phpRequirement, web: value.web?.secure.map { try ProjectWebRequirement(secure: $0) }, services: bindings)
            } else if header.version == 2 {
                let value = try YAMLDecoder().decode(ProjectEnvironmentV2YAML.self, from: contents)
                spec = try value.spec
                state = .init(file: .valid, php: value.php, secureWeb: value.web?.secure, mysql: nil, mailpit: nil)
            } else { throw ProjectYAMLError.unsupportedVersion(header.version) }
            return DesiredRead(state: state, error: nil, spec: spec)
        } catch { return DesiredRead(state: .init(file: .invalid, fileError: String(describing: error)), error: String(describing: error), spec: nil) }
    }

    private func validateYAMLKeys(_ contents: String, version: Int) throws {
        guard let node = try compose(yaml: contents) else { throw ProjectYAMLError.invalidRoot }
        try validateUniqueMappingKeys(node, path: "")
        guard let root = try load(yaml: contents) as? [String: Any] else { throw ProjectYAMLError.invalidRoot }
        let rootFields = version == 2 ? Set(["version", "php", "node", "web", "services"]) : Set(["version", "php", "web", "services"])
        if let unknown = root.keys.sorted().first(where: { !rootFields.contains($0) }) { throw ProjectYAMLError.unknownField(unknown) }
        if let web = root["web"] as? [String: Any] {
            let fields = version == 2 ? Set(["host", "documentRoot", "secure", "createRoute"]) : Set(["secure"])
            if let unknown = web.keys.sorted().first(where: { !fields.contains($0) }) { throw ProjectYAMLError.unknownField("web.\(unknown)") }
        }
        if version == 1, let services = root["services"] as? [String: Any], let unknown = services.keys.sorted().first(where: { $0 != "mysql" && $0 != "mailpit" }) {
            throw ProjectYAMLError.unknownField("services.\(unknown)")
        }
        if version == 2, let services = root["services"] as? [String: Any] {
            for (alias, raw) in services {
                guard let service = raw as? [String: Any] else { continue }
                if let unknown = service.keys.sorted().first(where: { !["kind", "instance", "version"].contains($0) }) { throw ProjectYAMLError.unknownField("services.\(alias).\(unknown)") }
            }
        }
    }

    private func validateUniqueMappingKeys(_ node: Node, path: String) throws {
        if let mapping = node.mapping {
            var seen = Set<String>()
            for (key, value) in mapping {
                let keyText: String
                if case .scalar(let scalar) = key { keyText = scalar.string }
                else { throw ProjectYAMLError.invalidValue("mapping keys must be strings") }
                guard seen.insert(keyText).inserted else { throw ProjectYAMLError.invalidValue("duplicate YAML key \(path.isEmpty ? keyText : path + "." + keyText)") }
                try validateUniqueMappingKeys(value, path: path.isEmpty ? keyText : path + "." + keyText)
            }
        } else if case .sequence(let sequence) = node {
            for child in sequence { try validateUniqueMappingKeys(child, path: path) }
        }
    }

    private func readDotenv(root: URL) -> EnvRead {
        let path = root.appendingPathComponent(".env")
        guard let contents = try? String(contentsOf: path, encoding: .utf8) else {
            let configured = ProjectConfiguredEnvironment(envFile: path.path, envFilePresent: false)
            return EnvRead(configured: configured, dbHost: nil, dbPort: nil, mailHost: nil, mailPort: nil, databasePassword: .unknown, mailPassword: .unknown)
        }
        let values = parseDotenv(contents)
        let dbPassword = secretAvailability(values["DB_PASSWORD"])
        let mailPassword = secretAvailability(values["MAIL_PASSWORD"])
        let cacheDriver = values["CACHE_STORE"] ?? values["CACHE_DRIVER"]
        let redisBackedCache = cacheDriver.map { ["redis", "valkey"].contains($0.lowercased()) } ?? false
        let cacheHost = redisBackedCache ? values["REDIS_HOST"] ?? values["CACHE_HOST"] : values["CACHE_HOST"]
        let cachePort = redisBackedCache ? values["REDIS_PORT"] ?? values["CACHE_PORT"] : values["CACHE_PORT"]
        let cachePassword = secretAvailability(redisBackedCache ? values["REDIS_PASSWORD"] ?? values["CACHE_PASSWORD"] : values["CACHE_PASSWORD"])
        let configured = ProjectConfiguredEnvironment(envFile: path.path, envFilePresent: true, dbConnection: values["DB_CONNECTION"], dbHost: values["DB_HOST"], dbPort: values["DB_PORT"], database: values["DB_DATABASE"], dbUsername: values["DB_USERNAME"], usernameConfigured: values["DB_USERNAME"]?.isEmpty == false, password: dbPassword, mailer: values["MAIL_MAILER"], mailHost: values["MAIL_HOST"], mailPort: values["MAIL_PORT"], mailEncryption: values["MAIL_ENCRYPTION"] ?? values["MAIL_SCHEME"], mailPassword: mailPassword, cacheDriver: cacheDriver, cacheHost: cacheHost, cachePort: cachePort, cachePassword: cachePassword, interpolationDetected: values.values.contains { $0.contains("${") || $0.contains("$ ") })
        return EnvRead(configured: configured, dbHost: values["DB_HOST"], dbPort: values["DB_PORT"], mailHost: values["MAIL_HOST"], mailPort: values["MAIL_PORT"], databasePassword: dbPassword, mailPassword: mailPassword)
    }

    private func parseDotenv(_ contents: String) -> [String: String] {
        var result = [String: String]()
        for line in contents.split(whereSeparator: \.isNewline) {
            let raw = String(line).trimmingCharacters(in: .whitespaces)
            guard !raw.isEmpty, !raw.hasPrefix("#"), let separator = raw.firstIndex(of: "=") else { continue }
            let key = String(raw[..<separator]).trimmingCharacters(in: .whitespaces)
            guard key.range(of: "^[A-Za-z_][A-Za-z0-9_]*\\z", options: .regularExpression) != nil else { continue }
            var value = String(raw[raw.index(after: separator)...]).trimmingCharacters(in: .whitespaces)
            if value.count >= 2, (value.first == "\"" && value.last == "\"") || (value.first == "'" && value.last == "'") { value = String(value.dropFirst().dropLast()) }
            result[key] = value
        }
        return result
    }

    private func inspectConfigCache(root: URL, envPath: URL) -> ProjectConfigCacheObservation {
        let cache = root.appendingPathComponent("bootstrap/cache/config.php")
        let envDate = try? FileManager.default.attributesOfItem(atPath: envPath.path)[.modificationDate] as? Date
        guard let cacheDate = try? FileManager.default.attributesOfItem(atPath: cache.path)[.modificationDate] as? Date else { return .init(state: "absent", cachePath: cache.path, envModifiedAt: envDate) }
        let newer = envDate.map { $0 > cacheDate }
        return .init(state: newer == true ? "present, .env is newer" : "present, appears current", cachePath: cache.path, cacheModifiedAt: cacheDate, envModifiedAt: envDate, envNewerThanCache: newer)
    }

    private func routeObservation(project: Project, framework: ProjectFrameworkInspection, expectedDocumentRoot: String?, routes: [RouteIntent], router: RouterStatus, registeredProjects: [Project], runtimeRoutes: [Route]?) -> ProjectObservedRoute {
        let association = RouteAssociationClassifier().classify(project: project, framework: framework, routes: routes, registeredProjects: registeredProjects, expectedDocumentRoot: expectedDocumentRoot)
        let intent = association.selectedRouteID.flatMap { id in routes.first { $0.route.id == id } }
        let intentExists = !association.routeIDs.isEmpty
        guard let route = intent?.route else { return .init(intentExists: intentExists, routerState: router.state, routerHealth: router.health, associationState: association.state, associationEvidence: association.evidence, mutationAuthority: association.mutationAuthority, mutationAuthorityReason: association.mutationAuthorityReason, runtimeRouteObserved: nil, associatedRouteCount: association.routeIDs.count) }
        let documentRoot: String?
        let target: String
        switch route.target {
        case .fastCGI(let socket, let root): documentRoot = root; target = "fastcgi \(socket)"
        case .staticFiles(let root): documentRoot = root; target = "static"
        case .http(let host, let port): documentRoot = nil; target = "http \(host):\(port)"
        }
        let runtimeRouteObserved = runtimeRoutes.map { runtime in
            runtime.contains { $0.hostname == route.hostname && $0.target == route.target && $0.tls == route.tls }
        }
        return .init(intentExists: true, hostname: route.hostname, documentRoot: documentRoot, target: target, tls: route.tls, routerState: router.state, routerHealth: router.health, associationState: association.state, associationEvidence: association.evidence, mutationAuthority: association.mutationAuthority, mutationAuthorityReason: association.mutationAuthorityReason, runtimeRouteObserved: runtimeRouteObserved, associatedRouteCount: association.routeIDs.count)
    }

    private func routeTargetObservations(project: Project, expectedDocumentRoot: String?, desiredPHP: String?, resolvedPHP: String?, routes: [RouteIntent], runtimeRoutes: [Route]?, phpStatuses: [PHPStatus], router: RouterStatus, association: RouteAssociationResult, pendingTransitions: [RouteTargetTransition]) -> [ProjectPHPRouteTargetObservation] {
        guard let projectID = project.id?.rawValue else { return [] }
        let durable = routes.filter { $0.projectID == projectID && $0.route.target.isFastCGI }
        return durable.sorted { $0.route.id.description < $1.route.id.description }.map { intent in
            guard case .fastCGI(let persistedSocket, let persistedRoot) = intent.route.target else { fatalError("FastCGI route filter invariant failed") }
            let candidates = runtimeRoutes?.filter { $0.hostname == intent.route.hostname } ?? []
            let runtime = candidates.count == 1 ? candidates[0] : nil
            let runtimeFastCGI: (socket: String, root: String)? = runtime.flatMap {
                guard case .fastCGI(let socket, let root) = $0.target else { return nil }
                return (socket, root)
            }
            let currentStatus = phpStatuses.first { $0.socket == persistedSocket && $0.package != nil }
            let currentOwnership: PHPRouteTargetOwnership = currentStatus == nil ? .unknown : .proven
            let desiredStatus = resolvedPHP.flatMap { version in phpStatuses.first { $0.version == version } }
            let desiredSocket = desiredStatus?.socket
            let desiredOwnership: PHPRouteTargetOwnership = desiredStatus?.package != nil ? .proven : .unavailable
            let providerAgreement: PHPRouteProviderAgreement
            if runtimeRoutes == nil { providerAgreement = .unreadable }
            else if runtime == nil { providerAgreement = .missing }
            else if runtimeFastCGI?.socket == persistedSocket, runtimeFastCGI?.root == persistedRoot, runtime?.tls == intent.route.tls { providerAgreement = .agreed }
            else { providerAgreement = .diverged }
            let rootMatches = expectedDocumentRoot == normalizedDocumentRoot(persistedRoot)
            let transition = pendingTransitions.first { $0.routeID == intent.route.id }
            let transitionMatchesPersisted = transition.map { $0.projectID == projectID && $0.desiredRoute == intent.route && $0.desiredSocket == persistedSocket } ?? false
            let transitionMatchesProvider = transition.flatMap { transition in runtime.flatMap { try? routeProviderFingerprint($0) == transition.previousProviderFingerprint } } ?? false
            let transitionMatchesDesiredProvider = transition.flatMap { transition in runtime.flatMap { try? routeProviderFingerprint($0) == transition.desiredProviderFingerprint } } ?? false
            let transitionMatchesDesiredPHP = transition?.desiredSocket == desiredSocket && desiredOwnership == .proven && desiredStatus?.health == "healthy"
            let transitionValid = transition?.projectID == projectID && transitionMatchesPersisted && transitionMatchesProvider && transitionMatchesDesiredPHP && intent.projectID == projectID
            let disposition: ProjectReconciliationDisposition
            let reason: String?
            if intent.projectID == projectID && !rootMatches { disposition = .blocked; reason = "The persisted document root does not match the validated project document root." }
            else if association.state != .durable { disposition = .blocked; reason = "The route does not have durable ProjectID mutation authority." }
            else if transition != nil && transition?.projectID == projectID && transitionMatchesDesiredProvider && persistedSocket == desiredSocket && transitionMatchesPersisted && transitionMatchesDesiredPHP { disposition = .satisfied; reason = nil }
            else if transition != nil && !transitionValid { disposition = .blocked; reason = "The durable route-target transition no longer matches the project, persisted route, provider route, or desired PHP state." }
            else if transitionValid && providerAgreement == .diverged { disposition = .pending; reason = "The desired target is persisted and the provider is behind after a known M12 apply failure." }
            else if providerAgreement != .agreed { disposition = .blocked; reason = providerAgreement == .missing ? "The persisted route is missing from the live Caddy configuration." : providerAgreement == .unreadable ? "The live Caddy route configuration is unreadable." : "Persisted route semantics diverge from the live Caddy route." }
            else if router.state != .running || router.health != .healthy { disposition = .blocked; reason = "Caddy must be running and healthy; M12 will not start it implicitly." }
            else if currentOwnership != .proven { disposition = .blocked; reason = currentOwnership == .external ? "The current FastCGI target is external and cannot be adopted." : "The current FastCGI target ownership cannot be proven." }
            else if desiredPHP == nil || resolvedPHP == nil || desiredSocket == nil { disposition = .blocked; reason = "The declared PHP family has no eligible exact installed target." }
            else if desiredOwnership != .proven { disposition = .blocked; reason = "The desired PHP target is not a proven Vaelen-managed runtime." }
            else if desiredStatus?.health != "healthy" { disposition = .deferred; reason = "The desired PHP-FPM runtime must be healthy before route convergence." }
            else if persistedSocket == desiredSocket { disposition = .satisfied; reason = nil }
            else { disposition = .actionable; reason = "The route targets a different proven Vaelen PHP runtime." }
            return ProjectPHPRouteTargetObservation(projectID: projectID, routeID: intent.route.id, hostname: intent.route.hostname, persistedDocumentRoot: persistedRoot, observedDocumentRoot: runtimeFastCGI?.root, persistedTLS: intent.route.tls, observedTLS: runtime?.tls, persistedSocket: persistedSocket, observedSocket: runtimeFastCGI?.socket, currentPHPVersion: currentStatus?.version, desiredPHPDeclaration: desiredPHP, resolvedPHPVersion: resolvedPHP, desiredSocket: desiredSocket, associationAuthority: association.mutationAuthority, currentTargetOwnership: currentOwnership, desiredTargetOwnership: desiredOwnership, providerAgreement: providerAgreement, disposition: disposition, reason: reason)
        }
    }

    func validatedDocumentRoot(projectRoot: URL, suggested: String?) -> String? {
        let root = paths.canonicalize(projectRoot.path)
        guard let suggestion = suggested?.trimmingCharacters(in: .whitespacesAndNewlines), !suggestion.isEmpty else { return root.string }
        let resolved = paths.canonicalize(root.url.appendingPathComponent(suggestion.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).path)
        let rootPath = root.string
        guard resolved.string == rootPath || resolved.string.hasPrefix(rootPath.hasSuffix("/") ? rootPath : rootPath + "/") else { return nil }
        return resolved.string
    }

    func normalizedDocumentRoot(_ path: String) -> String {
        paths.canonicalize(path).string
    }

    private func resolvePHP(family: String?, packages: [PHPPackage]) -> String? {
        guard let family else { return nil }
        return PHPVersionResolver.resolve(family, versionStrings: packages.map(\.version))
    }

    private func phpResolution(desired: String?, resolved: String?) -> String { guard let desired else { return "unknown" }; guard let resolved else { return "desired \(desired) is unavailable" }; return "\(desired) resolves to \(resolved)" }
    private func endpointObservation(host: String?, port: String?, expectedHost: String?, expectedPort: Int?, matches: Bool?) -> ProjectEndpointObservation { .init(configuredHost: host, configuredPort: port, expectedHost: expectedHost, expectedPort: expectedPort, matches: matches) }
    private func endpointMatches(host: String?, port: String?, expectedPort: Int?) -> Bool? { guard let host, let port, let expectedPort else { return nil }; return host == "127.0.0.1" && port == String(expectedPort) }
    private func secretAvailability(_ value: String?) -> ProjectSecretAvailability { guard let value else { return .unknown }; return value.isEmpty || value.lowercased() == "null" ? .missing : .available }

    private func mailAuthentication(env: EnvRead, mailpit: MailpitStatus?, endpointMatches: Bool?) -> ProjectMailAuthentication {
        guard let mailer = env.configured.mailer?.lowercased() else { return .init(requirement: .unknown, evidence: ["Mail transport is not configured."]) }
        guard mailer == "smtp" else { return .init(requirement: .notApplicable, evidence: ["Configured mail transport is \(mailer); SMTP authentication does not apply."]) }
        guard endpointMatches == true, let mailpit, mailpit.state == .running, mailpit.health == "healthy" else {
            return .init(requirement: .unknown, evidence: ["SMTP authentication requirements are not authoritative for this endpoint."])
        }
        return .init(requirement: .notRequired, evidence: ["Configured SMTP endpoint matches healthy Vaelen-managed Mailpit.", "Vaelen Mailpit is configured without SMTP authentication."])
    }

    private func diagnostics(project: Project, desired: ProjectDesiredEnvironment, desiredError: String?, framework: ProjectFrameworkInspection, env: EnvRead, cache: ProjectConfigCacheObservation, route: ProjectObservedRoute, resolvedPHP: String?, invalidPHPVersions: [String], mysql: MySQLStatus?, mailpit: MailpitStatus?, dns: DNSStatus, tls: TLSStatus, standardPorts: StandardPortsStatus, routeRootMatch: Bool?, dbEndpoint: ProjectEndpointObservation, mailEndpoint: ProjectEndpointObservation, mailAuthentication: ProjectMailAuthentication) -> [ProjectDiagnostic] {
        var result = [ProjectDiagnostic]()
        if project.registrationKind == .discovered { result.append(.init(code: "PROJECT_DISCOVERED_EPHEMERAL", severity: .info, message: "This project is discovered and can be inspected read-only; durable environment ownership requires linking it.", suggestion: "Link the project before assigning durable Vaelen environment state.")) }
        if let desiredError { result.append(.init(code: "VAELEN_CONFIG_INVALID", severity: .error, message: "vaelen.yml is invalid: \(desiredError)", suggestion: "Correct vaelen.yml version, fields, and types.")) }
        if let desiredPHP = desired.php, resolvedPHP == nil {
            let invalid = invalidPHPVersions.contains { PHPVersion($0)?.family == PHPFamily(desiredPHP)?.description }
            result.append(.init(code: invalid ? "PHP_PACKAGE_INVALID" : "PHP_FAMILY_UNAVAILABLE", severity: .warning, message: invalid ? "Installed PHP material matches the desired family but is not eligible for project activation." : "The desired PHP family is not installed as an eligible Vaelen runtime.", suggestion: "Install or repair a compatible Vaelen PHP package explicitly."))
        }
        if desired.mysql == true, mysql?.state != .running { result.append(.init(code: "MYSQL_NOT_HEALTHY", severity: .warning, message: "The project requests MySQL, but the Vaelen MySQL service is not running healthy.", suggestion: "Start or inspect MySQL explicitly.")) }
        if desired.mailpit == true {
            if let mailpit {
                if mailpit.state != .running || mailpit.health != "healthy" {
                    let message: String
                    let suggestion: String
                    switch mailpit.state {
                    case .notInstalled:
                        message = "Mailpit is not installed."
                        suggestion = "Install Mailpit to use this project's mail capability."
                    case .installed, .stopped:
                        message = "Mailpit is stopped."
                        suggestion = "Start Mailpit to use this project's mail capability."
                    case .starting:
                        message = "Mailpit is starting."
                        suggestion = "Wait for Mailpit to finish starting."
                    case .running, .unhealthy:
                        message = "Mailpit is unhealthy."
                        suggestion = "Review Mailpit status in Services."
                    case .conflict:
                        message = "Mailpit cannot start because of a conflict."
                        suggestion = "Review the Mailpit conflict in Services."
                    }
                    result.append(.init(code: "MAILPIT_NOT_HEALTHY", severity: .warning, message: message, suggestion: suggestion))
                }
            } else {
                result.append(.init(code: "MAILPIT_NOT_HEALTHY", severity: .warning, message: "Mailpit status is unavailable.", suggestion: "Refresh Services to check Mailpit."))
            }
        }
        if desired.mysql == true, dbEndpoint.matches == false { result.append(endpointMismatchDiagnostic(code: "DB_ENDPOINT_MISMATCH", service: "database", endpoint: dbEndpoint)) }
        if desired.mailpit == true, mailEndpoint.matches == false { result.append(endpointMismatchDiagnostic(code: "MAIL_ENDPOINT_MISMATCH", service: "SMTP mail", endpoint: mailEndpoint)) }
        if let diagnostic = Self.mailPasswordDiagnostic(authentication: mailAuthentication.requirement, password: env.configured.mailPassword) { result.append(diagnostic) }
        if cache.state == "present, .env is newer" { result.append(.init(code: "LARAVEL_CONFIG_CACHE_STALE_POSSIBLE", severity: .warning, message: "Laravel config cache exists and .env is newer; effective Laravel configuration is unknown.", suggestion: "Clear the cache explicitly if the application owner intends to do so.")) }
        if !route.intentExists { result.append(.init(code: "ROUTE_INTENT_MISSING", severity: .warning, message: "No Vaelen route intent is associated with this project.", suggestion: "Inspect existing routing before making an explicit route change.")) }
        switch route.associationState {
        case .safelyAssociable: result.append(.init(code: "ROUTE_ASSOCIATION_INFERRED", severity: .info, message: "A unique legacy route has corroborated project evidence but is not durably associated.", suggestion: "Use explicit route association before allowing route mutation."))
        case .inferred: result.append(.init(code: "ROUTE_ASSOCIATION_INFERRED", severity: .info, message: "The route is observable through legacy evidence but is not durably associated.", suggestion: "Review the route before making an explicit route change."))
        case .ambiguous: result.append(.init(code: "ROUTE_ASSOCIATION_AMBIGUOUS", severity: .error, message: "Multiple routes match this project's association evidence.", suggestion: "Specify and review one exact route before association."))
        case .orphaned: result.append(.init(code: "ROUTE_ASSOCIATION_ORPHANED", severity: .warning, message: "The route references a project that is no longer registered.", suggestion: "Restore the original project registration before changing the route."))
        case .conflicted:
            let hostnameConflict = route.mutationAuthorityReason.localizedCaseInsensitiveContains("hostname")
            result.append(.init(code: hostnameConflict ? "ROUTE_HOSTNAME_CONFLICT" : "ROUTE_PROJECT_CONFLICT", severity: .error, message: route.mutationAuthorityReason, suggestion: "Review route ownership before changing the route."))
        case .durable, .none: break
        }
        if routeRootMatch == false { result.append(.init(code: "ROUTE_DOCUMENT_ROOT_MISMATCH", severity: .warning, message: "The route document root differs from the framework-derived document root.", suggestion: "Review the route manually; no route was changed.")) }
        if desired.secureWeb == true && tls.trustObserved == false { result.append(.init(code: "TLS_NOT_TRUSTED", severity: .warning, message: "Secure web access is desired but Vaelen TLS is not observed as trusted.", suggestion: "Inspect TLS capability state.")) }
        if dns.health != "healthy" { result.append(.init(code: "DNS_UNHEALTHY", severity: .warning, message: "Vaelen DNS capability is not healthy.", suggestion: "Inspect DNS capability state.")) }
        if standardPorts.state.rawValue != "healthy" && desired.secureWeb == true { result.append(.init(code: "STANDARD_PORTS_UNHEALTHY", severity: .warning, message: "Secure web intent exists but standard local ports are not healthy.", suggestion: "Inspect standard port capability state.")) }
        if project.availability != .available { result.append(.init(code: "PROJECT_UNAVAILABLE", severity: .error, message: "The registered project path is unavailable.", suggestion: "Restore the project path before inspecting runtime integration.")) }
        return result
    }

    private func endpointMismatchDiagnostic(code: String, service: String, endpoint: ProjectEndpointObservation) -> ProjectDiagnostic {
        let configured = "\(endpoint.configuredHost ?? "unknown"):\(endpoint.configuredPort ?? "unknown")"
        let observed = "\(endpoint.expectedHost ?? "unknown"):\(endpoint.expectedPort.map(String.init) ?? "unknown")"
        return .init(code: code, severity: .warning, message: "The configured application \(service) endpoint (\(configured)) does not match the observed Vaelen endpoint (\(observed)). Effective application connectivity was not tested.", suggestion: "Review the application configuration explicitly; Vaelen did not modify it.")
    }

    static func mailPasswordDiagnostic(authentication: ProjectMailAuthenticationRequirement, password: ProjectSecretAvailability) -> ProjectDiagnostic? {
        guard authentication == .required, password == .missing else { return nil }
        return .init(code: "MAIL_PASSWORD_MISSING", severity: .warning, message: "SMTP authentication is required but a mail password is not configured.", suggestion: "Review application SMTP authentication configuration explicitly.")
    }
}

private struct ProjectEnvironmentVersion: Decodable { let version: Int }

private struct ProjectEnvironmentV1YAML: Decodable {
    let version: Int
    let php: String?
    let web: Web?
    let services: Services?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let keys = Set(container.allKeys.map(\.stringValue))
        let allowed = Set(CodingKeys.allCases.map(\.stringValue))
        if let unknown = keys.subtracting(allowed).sorted().first { throw ProjectYAMLError.unknownField(unknown) }
        version = try container.decode(Int.self, forKey: .version)
        guard version == 1 else { throw ProjectYAMLError.unsupportedVersion(version) }
        php = try container.decodeIfPresent(String.self, forKey: .php)
        web = try container.decodeIfPresent(Web.self, forKey: .web)
        services = try container.decodeIfPresent(Services.self, forKey: .services)
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case version, php, web, services }

    struct Web: Decodable {
        let secure: Bool?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: WebKeys.self)
            let keys = Set(container.allKeys.map(\.stringValue))
            if let unknown = keys.subtracting(Set(WebKeys.allCases.map(\.stringValue))).sorted().first { throw ProjectYAMLError.unknownField("web.\(unknown)") }
            secure = try container.decodeIfPresent(Bool.self, forKey: .secure)
        }
        private enum WebKeys: String, CodingKey, CaseIterable { case secure }
    }

    struct Services: Decodable {
        let mysql: Bool?
        let mailpit: Bool?
        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: ServiceKeys.self)
            let keys = Set(container.allKeys.map(\.stringValue))
            if let unknown = keys.subtracting(Set(ServiceKeys.allCases.map(\.stringValue))).sorted().first { throw ProjectYAMLError.unknownField("services.\(unknown)") }
            mysql = try container.decodeIfPresent(Bool.self, forKey: .mysql)
            mailpit = try container.decodeIfPresent(Bool.self, forKey: .mailpit)
        }
        private enum ServiceKeys: String, CodingKey, CaseIterable { case mysql, mailpit }
    }
}

private struct ProjectEnvironmentV2YAML: Decodable {
    let version: Int
    let php: String?
    let node: String?
    let web: Web?
    let services: [String: Service]?

    var spec: ProjectEnvironmentSpec {
        get throws {
            let bindings = try (services ?? [:]).map { alias, service in
                guard let kind = ProjectServiceKind(rawValue: service.kind) else { throw ProjectYAMLError.invalidValue("services.\(alias).kind '\(service.kind)'") }
                return try ProjectServiceBinding(alias: ProjectBindingAlias(alias), kind: kind, instance: ProjectInstanceName(service.instance), version: service.version)
            }.sorted { $0.alias.value < $1.alias.value }
            guard Set(bindings.map(\.alias.value)).count == bindings.count else { throw ProjectYAMLError.invalidValue("duplicate service alias") }
            return try ProjectEnvironmentSpec(version: 2, php: try php.map(PHPRequirement.init(value:)), node: try node.map(NodeRequirement.init(value:)), web: try web.map { try ProjectWebRequirement(host: $0.host, documentRoot: $0.documentRoot, secure: $0.secure, createRoute: $0.createRoute) }, services: bindings)
        }
    }

    private enum CodingKeys: String, CodingKey, CaseIterable { case version, php, node, web, services }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let unknown = Set(c.allKeys.map(\.stringValue)).subtracting(Set(CodingKeys.allCases.map(\.stringValue))).sorted()
        if let field = unknown.first { throw ProjectYAMLError.unknownField(field) }
        version = try c.decode(Int.self, forKey: .version)
        php = try c.decodeIfPresent(String.self, forKey: .php)
        node = try c.decodeIfPresent(String.self, forKey: .node)
        web = try c.decodeIfPresent(Web.self, forKey: .web)
        services = try c.decodeIfPresent([String: Service].self, forKey: .services)
    }

    struct Web: Decodable {
        let host: String?
        let documentRoot: String?
        let secure: Bool?
        let createRoute: Bool
        private enum Keys: String, CodingKey, CaseIterable { case host, documentRoot, secure, createRoute }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            if let field = Set(c.allKeys.map(\.stringValue)).subtracting(Set(Keys.allCases.map(\.stringValue))).sorted().first { throw ProjectYAMLError.unknownField("web.\(field)") }
            host = try c.decodeIfPresent(String.self, forKey: .host)
            documentRoot = try c.decodeIfPresent(String.self, forKey: .documentRoot)
            secure = try c.decodeIfPresent(Bool.self, forKey: .secure)
            createRoute = try c.decodeIfPresent(Bool.self, forKey: .createRoute) ?? false
            try ProjectWebRequirement(host: host, documentRoot: documentRoot, secure: secure, createRoute: createRoute)
        }
    }

    struct Service: Decodable {
        let kind: String
        let instance: String
        let version: String?
        private enum Keys: String, CodingKey, CaseIterable { case kind, instance, version }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            if let field = Set(c.allKeys.map(\.stringValue)).subtracting(Set(Keys.allCases.map(\.stringValue))).sorted().first { throw ProjectYAMLError.unknownField("service.\(field)") }
            kind = try c.decode(String.self, forKey: .kind)
            instance = try c.decode(String.self, forKey: .instance)
            version = try c.decodeIfPresent(String.self, forKey: .version)
        }
    }
}

private enum ProjectYAMLError: Error, CustomStringConvertible {
    case unknownField(String)
    case unsupportedVersion(Int)
    case invalidRoot
    case invalidValue(String)
    var description: String {
        switch self {
        case .unknownField(let field): return "unknown field \(field)"
        case .unsupportedVersion(let version): return "unsupported schema version \(version)"
        case .invalidRoot: return "root must be a mapping"
        case .invalidValue(let value): return "invalid value for \(value)"
        }
    }
}

extension ProjectEnvironmentReport {

    public var usableSiteURL: URL? {
        let route = observed.route
        guard route.intentExists,
              route.associationState != .none,
              route.associationState != .ambiguous,
              route.associationState != .orphaned,
              route.associationState != .conflicted,
              route.runtimeRouteObserved == true,
              route.routerState == .running,
              route.routerHealth == .healthy,
              let hostname = route.hostname,
              !hostname.isEmpty,
              observed.dns.supportsLocalResolution,
              observed.standardPorts.state == .healthy else { return nil }
        if route.tls == .local {
            guard observed.tls.state == .trusted,
                  observed.tls.trustObserved else { return nil }
        }
        return URL(string: "\(route.tls == .local ? "https" : "http")://\(hostname)")
    }
}

extension DNSStatus {

    public var supportsLocalResolution: Bool {
        guard pid != nil else { return false }
        if state == .installed, ownership == .vaelen, health == "healthy" { return true }
        let normalized = resolverContent?.split { $0 == " " || $0 == "\n" || $0 == "\t" }.map(String.init) ?? []
        return normalized == ["nameserver", address, "port", String(port)]
    }
}
