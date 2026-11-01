import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

@MainActor
@Observable
final class AppModel {
    struct ProjectLifecycleState {
        var plan: ProjectReconciliationPlan?
        var reviewedSpec: ProjectEnvironmentSpec?
        var execution: ProjectReconciliationExecutionResult?
        var isLoadingPlan = false
        var isMutating = false
        var stopping = false
        var isRefreshing = false
        var error: String?
        var refreshError: String?
    }
    struct ProjectAdoptionReview {
        var preview: ProjectAdoptionPreviewResult?
        var inventory: ServiceInstanceInventoryResult?
        var instanceHealth: [String: String] = [:]
        var error: String?
        var isLoading = false
        var isApplying = false
        var confirmationConsumed = false
        var result: ProjectAdoptionApplyResult?
    }
    private static let startupLogger = Logger(subsystem: "dev.vaelen.app", category: "ProjectStartup")
    enum State {
        case connecting
        case running(CoreStatusResponse, [ProjectWire], PHPVersionsResult?, RouterStatus?, DNSStatus?, TLSStatus?, StandardPortsStatus?, MySQLStatus?, MailpitStatus?)
        case unavailable
        case incompatible(String)
    }

    private(set) var state: State = .connecting
    private(set) var meilisearchStatus: MeilisearchStatus?
    private(set) var mariaDBStatus: MariaDBStatus?
    private(set) var minioStatus: MinIOStatus?
    private(set) var typesenseStatus: TypesenseStatus?
    private(set) var mongoDBStatus: MongoDBStatus?
    private(set) var cloudflareTunnelStatus: CloudflareTunnelStatus?
    private(set) var cloudflareTunnelError: String?
    private(set) var cloudflareTunnelInFlight = false
    var mailpitStatus: MailpitStatus? {
        guard case .running(_, _, _, _, _, _, _, _, let mailpit) = state else { return nil }
        return mailpit
    }
    let managedLogViewer = ManagedLogViewerModel(client: CoreManagedLogsClient())
    private(set) var serviceReadiness: CoreServiceReadiness = .checking
    private(set) var earlyProjectList: [ProjectWire]?
    private(set) var projectReports: [ProjectEnvironmentReport] = []
    private(set) var projectReportErrors: [String: String] = [:]
    private(set) var projectLifecycleStates: [String: ProjectLifecycleState] = [:]
    private(set) var projectDevProcesses: [String: [ProjectDevProcessCommand: ProjectDevProcessSnapshot]] = [:]
    private(set) var projectDevProcessInFlight = Set<String>()
    private(set) var projectDevProcessErrors: [String: String] = [:]
    private(set) var projectDatabaseResults: [String: ProjectDatabaseResult] = [:]
    private(set) var projectDatabaseInFlight = Set<String>()
    private(set) var projectDatabaseErrors: [String: String] = [:]
    private(set) var projectEnvironmentFiles: [String: ProjectEnvironmentFileSnapshot] = [:]
    private(set) var projectEnvironmentFileInFlight = Set<String>()
    private(set) var projectEnvironmentFileErrors: [String: String] = [:]
    private(set) var projectSiteErrors: [String: ProjectSiteError?] = [:]
    private(set) var projectSiteErrorInFlight = Set<String>()
    private(set) var projectSiteErrorMessages: [String: String] = [:]
    private(set) var projectAdoptionReviews: [String: ProjectAdoptionReview] = [:]
    private(set) var projectStartupMilestones: [String: TimeInterval] = [:]
    private(set) var phpCatalog: PHPRuntimeCatalog?
    private(set) var phpCatalogReadPending = false
    let phpSettings = PHPConfigurationEditor()
    private(set) var phpConfiguration: PHPConfigurationResult? {
        get { phpSettings.snapshot }
        set { phpSettings.snapshot = newValue }
    }
    private(set) var phpConfigurationError: String? {
        get { phpSettings.readError }
        set { phpSettings.readError = newValue }
    }
    private(set) var phpConfigurationReadPending: Bool {
        get { phpSettings.readPending }
        set { phpSettings.readPending = newValue }
    }
    private(set) var phpConfigurationSaving = false
    private(set) var phpOperation: PHPOperationState?

    private(set) var phpUpdateOutcome: PHPUpdateResult?

    private(set) var phpSelectionRequest: String?
    func clearPHPSelectionRequest() { phpSelectionRequest = nil }

    var phpInstallableUpdates: [(from: PHPRuntimeVersion, to: String)] {
        guard let catalog = phpCatalog, catalog.availableVersionsKnown else { return [] }
        var newestInstalledByFamily: [String: String] = [:]
        var runtimeByVersion: [String: PHPRuntimeVersion] = [:]
        for runtime in catalog.installedVersions {
            runtimeByVersion[runtime.version] = runtime
            let family = runtime.series ?? PHPVersion(runtime.version)?.family ?? runtime.version
            if let existing = newestInstalledByFamily[family] {
                if phpIsNewer(runtime.version, existing) { newestInstalledByFamily[family] = runtime.version }
            } else {
                newestInstalledByFamily[family] = runtime.version
            }
        }
        var updates: [(from: PHPRuntimeVersion, to: String)] = []
        for family in Set(newestInstalledByFamily.keys) {
            let newestInstalled = newestInstalledByFamily[family] ?? ""
            let newestAvailable = catalog.availableVersions
                .filter { (PHPVersion($0)?.family ?? "") == family }
                .max(by: { phpIsNewer($1, $0) })
            guard let newestAvailable, phpIsNewer(newestAvailable, newestInstalled) else { continue }

            guard let representative = catalog.installedVersions
                .filter({ ($0.series ?? "") == family })
                .sorted(by: { phpIsNewer($1.version, $0.version) })
                .first else { continue }
            updates.append((representative, newestAvailable))
        }
        return updates.sorted { phpIsNewer($0.to, $1.to) }
    }

    private func phpIsNewer(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = PHPVersion(lhs), let right = PHPVersion(rhs) else { return false }
        return left > right
    }

    var phpReleaseNotices: [PHPUpdateReport] { phpCatalog?.updateReports?.filter { $0.upstreamRelease != nil } ?? [] }
    var hasPHPUpdateNotice: Bool { hasInstallablePHPUpdate || !phpReleaseNotices.isEmpty }

    var hasInstallablePHPUpdate: Bool { !phpInstallableUpdates.isEmpty }

    var phpUpdateIndicatorHelp: String {
        let updates = phpInstallableUpdates
        guard let first = updates.first else { return phpReleaseNotices.map { "Official PHP \($0.upstreamRelease?.version ?? $0.family) release available" }.joined(separator: ", ") }
        if updates.count == 1 {
            return "Update available: PHP \(first.from.version) → \(first.to)"
        }
        return "\(updates.count) PHP runtimes have updates available: " + updates.map { "\($0.from.version) → \($0.to)" }.joined(separator: ", ")
    }
    private(set) var phpCompletionMessage: String?
    private(set) var phpCatalogCheckPending = false
    private(set) var phpCatalogCheckError: String?
    private(set) var phpError: String?
    private(set) var phpDefaultProjectIssues: [PHPDefaultProjectIssue] = []
    private(set) var phpDefaultRoutingIssues: [String] = []
    private(set) var phpRequestInFlight = false
    private(set) var phpRequestTarget: String?
    private(set) var parkedFolders: [ParkedPathWire] = []
    private(set) var linkedProjects: [ProjectWire] = []
    private(set) var nodeSnapshot: NodeCommandSnapshot?
    private(set) var nodeError: String?
    private(set) var configuredRoutes: [RouteIntent]?
    private(set) var configuredRoutesError: String?
    private(set) var localProxies: [LocalProxyWire]?
    private(set) var localProxiesError: String?
    private(set) var trustError: String?
    private(set) var serviceOperation: String?
    private(set) var serviceError: String?
    private(set) var serviceDataBackupInventory: ServiceInstanceInventoryResult?
    private(set) var serviceDataBackupInventoryError: String?
    private(set) var serviceDataBackupInspection: ServiceDataBackupInspection?
    private(set) var serviceDataBackupPreview: ServiceDataBackupResult?
    private(set) var serviceDataBackupRecoveryPath: String?
    private(set) var serviceDataBackupNotice: String?
    private var serviceDataBackupReviewGeneration: UInt64 = 0
    private var serviceErrorService: String?
    private(set) var startupServiceIssues: [String: String] = [:]
    private(set) var isQuitting = false
    private(set) var laravelProjectCreationInFlight = false
    private(set) var refreshError: String?
    private(set) var coreLaunchError: String?
    private(set) var relationshipError: String?
    private(set) var relationshipOperation: String?
    private(set) var relationshipMutationInFlight = false
    private var client: VaelenCoreClient?
    private var refreshGeneration = 0
    private var relationshipSnapshotGeneration = 0
    private var nodeSnapshotGeneration = 0
    private var nodeSelectionRefreshInFlight = false
    private var refreshInFlight = false
    private var refreshRequested = false
    private var monitorTask: Task<Void, Never>?
    private var phpOperationPollTask: Task<Void, Never>?
    private var phpOperationWatchTask: Task<Void, Never>?
    private var lastAutomaticPHPCheckRequestAt: Date?
    private var serviceCheckTimeoutTask: Task<Void, Never>?
    private var serviceCheckStartedAt: ContinuousClock.Instant?
    private var pendingServiceReads = Set<String>()
    private var projectReportsTask: Task<Void, Never>?
    private var projectSettingsVisible = false
    private var projectRelationshipsRefreshInFlight = false
    private var projectRelationshipsRefreshRequested = false
    private(set) var projectRelationshipsRefreshError: String?
    private(set) var isSettingsFixture = false
    private(set) var settingsFixtureDark = false
    private(set) var settingsFixtureLight = false
    private(set) var settingsFixtureMode: String?
    private(set) var settingsFixturePHPSelection: String?
    private(set) var settingsFixturePage: SettingsPage?
    private(set) var settingsFixtureOperationFailure = false
    private(set) var verificationOpenSettingsPage: SettingsPage?

    static func modelForApplicationLaunch(arguments: [String]) -> AppModel {
        #if VAELEN_SETTINGS_FIXTURES
        if let argument = arguments.first(where: { $0.hasPrefix("--settings-fixture=") }) {
            let mode = String(argument.dropFirst("--settings-fixture=".count))
            let model = AppModel()
            model.isSettingsFixture = true
            model.settingsFixtureMode = mode
            model.settingsFixtureDark = arguments.contains("--settings-fixture-dark")
            model.settingsFixtureLight = arguments.contains("--settings-fixture-light")
            if let pageArgument = arguments.first(where: { $0.hasPrefix("--settings-page=") }) {
                let page = String(pageArgument.dropFirst("--settings-page=".count))
                model.settingsFixturePage = SettingsPage(rawValue: page)
                if model.settingsFixturePage == nil {
                    model.state = .unavailable
                    model.coreLaunchError = "Fixture: unsupported Settings page \(page)."
                    return model
                }
            }
            if let selectionArgument = arguments.first(where: { $0.hasPrefix("--settings-fixture-php-selection=") }) {
                model.settingsFixturePHPSelection = String(selectionArgument.dropFirst("--settings-fixture-php-selection=".count))
            }
            switch mode {
            case "pending":
                model.state = .connecting
                model.pendingServiceReads = ["PHP", "routing", "DNS", "TLS", "standard-ports", "MySQL", "Mailpit", "Meilisearch", "MariaDB", "MinIO", "Typesense", "MongoDB"]
                model.phpCatalogReadPending = true
                model.phpConfigurationReadPending = true
            case "unavailable":
                model.state = .unavailable
                model.coreLaunchError = "Fixture: Core observations are unavailable."
            case "partial", "empty", "installed", "all-installed", "install-failed", "remove-failed", "php-settings", "php-settings-no-default", "php-settings-error", "php-settings-invalid", "php-settings-saving", "php-update-review", "php-update-progress", "php-update-unknown-total", "php-update-success", "php-update-failed", "php-update-checking", "php-update-check-failed", "php-release-security", "php-release-coexist", "php-release-stale", "node-settings-selected", "node-settings-unpinned", "node-settings-unavailable", "project-adoption", "project-sharing", "service-backup":
                model.settingsFixtureOperationFailure = mode == "install-failed" || mode == "remove-failed"
                let mysqlState: MySQLState = mode == "node-settings-selected" ? .running : mode == "partial" ? .unhealthy : (mode == "installed" || mode == "all-installed" || mode == "remove-failed") ? .stopped : .notInstalled
                let mysqlVersion = (mode == "node-settings-selected" || mode == "installed" || mode == "all-installed" || mode == "remove-failed") ? "8.4.11" : nil
                let mysql = MySQLStatus(
                    state: mysqlState,
                    health: mysqlState == .unhealthy ? "identity-unverified" : mysqlState == .stopped ? "stopped" : mysqlState == .running ? "healthy" : "not-installed",
                    installedVersion: mysqlVersion,
                    selectedVersion: mysqlState == .running ? mysqlVersion : nil,
                    pid: mysqlState == .unhealthy ? 4242 : nil,
                    port: 3306,
                    socket: "/fixture/mysql.sock",
                    datadir: "/fixture/mysql-data",
                    executablePath: "/fixture/mysqld"
                )
                let mailpitInstalled = mode == "all-installed"
                let mailpit = MailpitStatus(
                    state: mailpitInstalled ? .installed : .notInstalled,
                    health: mailpitInstalled ? "stopped" : "not-installed",
                    installedVersion: mailpitInstalled ? MailpitModule.defaultVersion : nil,
                    pid: nil,
                    smtpPort: 1025,
                    httpPort: 8025,
                    database: "/fixture/mailpit.db",
                    uiEndpoint: "http://127.0.0.1:8025",
                    executablePath: "/fixture/mailpit"
                )
                let meilisearchInstalled = mode == "all-installed"
                model.meilisearchStatus = MeilisearchStatus(
                    state: meilisearchInstalled ? .installed : .notInstalled,
                    health: meilisearchInstalled ? "stopped" : "not-installed",
                    installedVersion: meilisearchInstalled ? MeilisearchModule.defaultVersion : nil,
                    pid: nil,
                    port: VaelenNetworkPorts.meilisearchHTTP,
                    endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)",
                    dataDirectory: "/fixture/meilisearch/data",
                    executablePath: "/fixture/meilisearch"
                )
                let mariaDBInstalled = mode == "all-installed"
                model.mariaDBStatus = MariaDBStatus(state: mariaDBInstalled ? .installed : .notInstalled, health: mariaDBInstalled ? "stopped" : "not-installed", installedVersion: mariaDBInstalled ? MariaDBModule.defaultVersion : nil, pid: nil, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")
                let minioInstalled = mode == "all-installed"
                model.minioStatus = MinIOStatus(state: minioInstalled ? .installed : .notInstalled, health: minioInstalled ? "stopped" : "not-installed", installedVersion: minioInstalled ? MinIOModule.defaultVersion : nil, pid: nil, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: minioInstalled ? "vaelen" : nil, secretKey: minioInstalled ? "fixture-minio-secret" : nil)
                let typesenseInstalled = mode == "all-installed"
                model.typesenseStatus = TypesenseStatus(state: typesenseInstalled ? .installed : .notInstalled, health: typesenseInstalled ? "stopped" : "not-installed", installedVersion: typesenseInstalled ? TypesenseModule.defaultVersion : nil, pid: nil, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key")
                let mongoDBInstalled = mode == "all-installed"
                model.mongoDBStatus = MongoDBStatus(state: mongoDBInstalled ? .installed : .notInstalled, health: mongoDBInstalled ? "stopped" : "not-installed", installedVersion: mongoDBInstalled ? MongoDBModule.defaultVersion : nil, pid: nil, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")
                let status = CoreStatusResponse(core: CoreRuntime(version: "0.0.14-fixture", pid: 1).status, protocolVersion: 1, serviceIntents: [])
                model.state = .running(status, [], nil, RouterStatus(provider: "Caddy", providerVersion: "fixture", state: .stopped, health: .unknown, routeCount: 0), nil, nil, nil, mysql, mailpit)
                if mode.hasPrefix("node-settings-") || mode == "project-adoption" || mode == "project-sharing" {
                    let projectID = UUID(uuidString: "C0B8DF3A-310A-4F20-9FC5-F7F4B01CC407")!
                    let project = ProjectWire(id: projectID, name: "Storefront", path: "/fixture/projects/storefront", registration: "linked", availability: "available", detectedFramework: "Next.js")
                    let version = try! NodeVersion("24.22.1")
                    let pin = mode == "node-settings-selected" ? version : mode == "node-settings-unavailable" ? try! NodeVersion("26.12.1") : nil
                    let packageJSON = Data(#"{"version":"24.22.1","platform":"darwin","architecture":"arm64","artifactSHA256":"fixture","receiptVersion":1}"#.utf8)
                    let package = try? JSONDecoder().decode(NodePackageIdentity.self, from: packageJSON)
                    model.linkedProjects = [project]
                    if mode == "node-settings-selected" || mode == "project-adoption" || mode == "project-sharing" {
                        let projectDomain = Project(
                            id: ProjectID(rawValue: projectID),
                            name: project.name,
                            rootPath: CanonicalPath(url: URL(fileURLWithPath: project.path, isDirectory: true)),
                            registrationKind: .linked,
                            availability: .available,
                            detectedFramework: project.detectedFramework
                        )
                        let php = ProjectObservedPHP(
                            installedVersions: ["8.3.22", "8.4.24"],
                            runningVersions: [],
                            resolvedVersion: "8.3.22",
                            resolvedState: "not-running",
                            defaultVersion: "8.4.24",
                            overrideVersion: "8.3.22"
                        )
                        let sharingFixture = mode == "project-sharing"
                        let shareRoute = Route(hostname: "storefront.test", target: .staticFiles(documentRoot: project.path + "/public"), tls: .disabled)
                        let shareIntent = RouteIntent(route: shareRoute, projectID: projectID, projectPath: project.path)
                        if sharingFixture {
                            model.configuredRoutes = [shareIntent]
                            model.state = .running(status, [project], nil, RouterStatus(provider: "Caddy", providerVersion: "fixture", state: .running, health: .healthy, routeCount: 1), nil, nil, nil, mysql, mailpit)
                        }
                        let observed = ProjectObservedEnvironment(
                            php: php,
                            mysql: mysql,
                            mailpit: nil,
                            route: sharingFixture ? ProjectObservedRoute(intentExists: true, hostname: shareRoute.hostname, documentRoot: project.path + "/public", tls: .disabled, routerState: .running, routerHealth: .healthy, associationState: .durable, mutationAuthority: .allowed, runtimeRouteObserved: true, associatedRouteCount: 1) : ProjectObservedRoute(intentExists: false, routerState: .stopped, routerHealth: .unknown),
                            dns: sharingFixture ? DNSStatus(state: .installed, ownership: .vaelen, resolverContent: "nameserver 127.0.0.1 port 53535", pid: 4242, responderState: .ownedRunning, health: "healthy") : DNSStatus(state: .notInstalled, ownership: .none, health: "not-installed"),
                            tls: TLSStatus(state: .absent),
                            standardPorts: StandardPortsStatus(state: sharingFixture ? .healthy : .absent)
                        )
                        let derived = ProjectDerivedEnvironment(
                            framework: ProjectFrameworkInspection(framework: "Next.js", confidence: .unknown, evidence: []),
                            phpResolution: "resolved",
                            dbEndpoint: ProjectEndpointObservation(configuredHost: nil, configuredPort: nil, expectedHost: nil, expectedPort: nil, matches: nil),
                            mailEndpoint: ProjectEndpointObservation(configuredHost: nil, configuredPort: nil, expectedHost: nil, expectedPort: nil, matches: nil),
                            mailAuthentication: ProjectMailAuthentication(requirement: .unknown),
                            routeDocumentRootMatches: nil,
                            configCache: ProjectConfigCacheObservation(state: "unknown", cachePath: "/fixture/projects/storefront/bootstrap/cache/config.php")
                        )
                        model.projectReports = [ProjectEnvironmentReport(
                            identity: ProjectEnvironmentIdentity(project: projectDomain),
                            desired: ProjectDesiredEnvironment(file: mode == "project-adoption" ? .absent : .valid, mysql: false),
                            configured: ProjectConfiguredEnvironment(envFile: "/fixture/projects/storefront/.env", envFilePresent: true, dbConnection: "sqlite"),
                            observed: observed,
                            derived: derived,
                            secret: ProjectSecretEnvironment(databasePassword: .unknown, mailPassword: .unknown),
                            diagnostics: []
                        )]
                        if mode == "project-adoption", let report = model.projectReports.first {
                            let preview = ProjectAdoptionPreview(
                                identity: report.identity,
                                manifestState: .absent,
                                manifestVersion: nil,
                                php: ProjectAdoptionRequirement(state: .readyForReview, sources: [.init(source: "composer.json require.php", rawValue: "^8.3")], exactSelectorCandidate: "8.3"),
                                node: ProjectAdoptionRequirement(state: .needsChoice, sources: [.init(source: "package.json engines.node", rawValue: ">=20")]),
                                routes: [
                                    ProjectAdoptionRoute(id: RouteID(), hostname: "storefront.test", targetKind: .fastCGI, documentRoot: "public", tls: .local, liveObserved: true)
                                ],
                                liveRoutesAvailable: true,
                                liveRoutesUnavailableReason: nil,
                                database: ProjectAdoptionEndpoint(connection: "sqlite", host: nil, port: nil, secretAvailability: .missing),
                                mail: ProjectAdoptionEndpoint(connection: "smtp", host: "127.0.0.1", port: "1025", secretAvailability: .missing),
                                cache: ProjectAdoptionEndpoint(connection: "redis", host: "127.0.0.1", port: "6379", secretAvailability: .unknown),
                                herdYMLPresent: false,
                                unresolvedDecisions: ["Choose a PHP selector from discovered constraints.", "Choose a Node selector from discovered constraints.", "No route is associated; choose a reviewed route or explicitly create one."],
                                safetyBoundary: "Creates vaelen.yml and exact service claims only. No .env writes, route ownership changes, service lifecycle actions, or credential import.",
                                discoveryIssues: []
                            )
                            model.projectAdoptionReviews[project.path] = ProjectAdoptionReview(
                                preview: ProjectAdoptionPreviewResult(confirmation: UUID(), preview: preview),
                                inventory: ServiceInstanceInventoryResult(entries: [
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("fixture-pg"), packageIdentifier: "postgresql-18.6", endpoint: .postgresql(port: 15432), dataDirectory: "/fixture/vaelen/postgresql/fixture-pg/data"), owners: [], eligibleForProjectBinding: true),
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("fixture-cache"), packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: 16379), dataDirectory: "/fixture/vaelen/valkey/fixture-cache/data"), owners: [], eligibleForProjectBinding: true),
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .mysql, name: try! ProjectInstanceName("default"), packageIdentifier: "mysql-8.4.11", endpoint: .mysql(port: 13306), dataDirectory: "/fixture/vaelen/mysql/default/data"), owners: [], eligibleForProjectBinding: true),
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .mailpit, name: try! ProjectInstanceName("default"), packageIdentifier: "mailpit-1.31.1", endpoint: .mailpit(smtpPort: 11025, httpPort: 18025), dataDirectory: "/fixture/vaelen/mailpit/default"), owners: [], eligibleForProjectBinding: true),
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .redis, name: try! ProjectInstanceName("fixture-redis"), packageIdentifier: "redis-7.4", endpoint: .redis(port: 16380), dataDirectory: "/fixture/vaelen/redis/fixture-redis/data"), owners: [], eligibleForProjectBinding: false)
                                ]),
                                instanceHealth: ["postgresql:fixture-pg": "running · healthy", "valkey:fixture-cache": "stopped · stopped"]
                            )
                        }
                    }
                    let record = NodeProjectRecord(id: ProjectID(rawValue: projectID), name: project.name, path: project.path, pin: pin)
                    model.nodeSnapshot = NodeCommandSnapshot(
                        releases: NodeRelease.reviewed,
                        selections: [ProjectNodeSelection(record: record, runtimeAvailable: mode != "node-settings-unavailable", detail: mode == "node-settings-unavailable" ? "The pinned Node package is missing." : nil)],
                        installedPackages: package.map { [$0] } ?? []
                    )
                }
                if mode == "service-backup" {
                    model.serviceDataBackupInventory = Self.serviceDataBackupFixtureInventory()
                }
                let phpUpdateFixture = mode.hasPrefix("php-update")
                let phpUpdateSuccess = mode == "php-update-success"
                let phpProjectOverrideFixture = mode == "node-settings-selected"
                let phpReleaseFixture = mode.hasPrefix("php-release")
                let phpUpdateReview = mode == "php-update-review" || phpReleaseFixture
                let phpPackageUpdateFixture = phpUpdateFixture || mode == "php-release-coexist"
                let phpFixtureSourceVersion = phpUpdateReview ? "8.4.24" : "8.4.23"
                let phpFixtureTargetVersion = mode == "php-release-coexist" ? "8.4.26" : phpUpdateReview ? "8.4.27" : "8.4.25"
                let phpSettingsFixture = mode.hasPrefix("php-settings") || phpUpdateFixture || phpReleaseFixture
                let fixtureVersions = phpSettingsFixture
                    ? [PHPRuntimeVersion(version: "8.3.22", running: false, isDefault: false), PHPRuntimeVersion(version: phpFixtureSourceVersion, running: true, isDefault: mode != "php-settings-no-default" && !phpUpdateSuccess, updateAvailable: phpPackageUpdateFixture && !phpUpdateSuccess ? true : nil, latestVersion: phpPackageUpdateFixture && !phpUpdateSuccess ? phpFixtureTargetVersion : nil), PHPRuntimeVersion(version: "8.5.0", running: false, isDefault: false)] + (phpUpdateFixture ? [PHPRuntimeVersion(version: "8.4.9", running: false), PHPRuntimeVersion(version: "8.3.29", running: false)] : []) + (phpUpdateSuccess ? [PHPRuntimeVersion(version: "8.4.25", running: false, isDefault: true)] : [])
                    : phpProjectOverrideFixture
                        ? [PHPRuntimeVersion(version: "8.3.22", running: false, isDefault: false), PHPRuntimeVersion(version: "8.4.24", running: false, isDefault: true)]
                        : [PHPRuntimeVersion(version: "8.4.23", running: false, isDefault: true)]
                model.phpCatalog = PHPRuntimeCatalog(
                    availableVersions: phpReleaseFixture ? (mode == "php-release-coexist" ? ["8.4.26"] : []) : phpUpdateFixture ? (phpUpdateSuccess ? ["8.5.1"] : [phpFixtureTargetVersion, "8.5.1"]) : mode == "partial" || mode == "installed" || mode == "install-failed" || mode == "remove-failed" ? ["8.5.0"] : [],
                    installedVersions: phpSettingsFixture || phpProjectOverrideFixture ? fixtureVersions : mode == "partial" || mode == "installed" || mode == "install-failed" || mode == "remove-failed" ? fixtureVersions : [],
                    defaultVersion: phpUpdateSuccess ? "8.4.25" : phpSettingsFixture && mode != "php-settings-no-default" ? phpFixtureSourceVersion : phpProjectOverrideFixture ? "8.4.24" : mode == "partial" || mode == "installed" || mode == "install-failed" || mode == "remove-failed" ? "8.4.23" : nil,
                    runningVersions: phpSettingsFixture ? [phpFixtureSourceVersion] : [],
                    availableVersionsKnown: true,
                    catalogCheckedAt: phpUpdateFixture ? Date(timeIntervalSinceNow: -3_600) : nil,
                    catalogCheckError: mode == "php-update-check-failed" ? "The catalog could not be reached; showing the last verified versions." : nil
                )
                if phpReleaseFixture {
                    let payload = Data(#"{"version":"8.4.27","date":"21 Oct 2026","tags":["security"]}"#.utf8)
                    let release = try? PHPReleaseAdvisory.parse(payload, family: "8.4")
                    let source = PHPReleaseSourceStatus(family: "8.4", release: release, lastAttemptAt: Date(), lastSuccessfulAt: Date(), error: mode == "php-release-stale" ? "Official PHP release check failed." : nil)
                    let availableVersions = model.phpCatalog?.availableVersions ?? []
                    let reports = PHPUpdateReport.project(installed: fixtureVersions, available: availableVersions, sources: [source])
                    model.phpCatalog?.updateReports = reports
                }
                if mode == "php-update-progress" {
                    model.phpRequestInFlight = true
                    model.phpRequestTarget = "8.4.25"
                    model.phpOperation = PHPOperationState(kind: .update, targetVersion: "8.4.25", phase: .downloading, bytesTransferred: 760_000, totalBytes: 2_500_000, artifactName: "FPM", artifactIndex: 2, artifactCount: 2)
                }
                if mode == "php-update-unknown-total" {
                    model.phpRequestInFlight = true
                    model.phpRequestTarget = "8.4.25"
                    model.phpOperation = PHPOperationState(kind: .update, targetVersion: "8.4.25", phase: .downloading, bytesTransferred: 760_000, totalBytes: nil, artifactName: "FPM", artifactIndex: 2, artifactCount: 2)
                }
                if mode == "php-update-success" {
                    model.phpRequestInFlight = true
                    model.phpRequestTarget = "8.4.25"
                    model.phpOperation = PHPOperationState(kind: .update, targetVersion: "8.4.25", phase: .ready)
                }
                if mode == "php-update-checking" { model.phpCatalogCheckPending = true }
                if mode == "php-update-failed" { model.phpError = "Fixture update failed while verifying PHP 8.4.25. Your existing PHP 8.4.23 package and settings remain unchanged. Retry the update when the catalog or network is available." }
                if phpSettingsFixture {
                    let shared = PHPSettingsValues(uploadLimitMB: 64, memoryLimitMB: 256, maxExecutionTimeSeconds: 30, maxInputVariables: 2_000, postLimitMB: 65)
                    let overridden = PHPSettingsValues(uploadLimitMB: 128, memoryLimitMB: 512, maxExecutionTimeSeconds: 0, maxInputVariables: 4_000, postLimitMB: 129)
                    model.phpConfiguration = PHPConfigurationResult(defaultSettings: shared, versions: [
                        PHPVersionConfiguration(version: "8.3.22", settings: shared, inheritsDefault: true, cliIniPath: "/fixture/php/8.3.22/cli.ini", fpmIniPath: "/fixture/php/8.3.22/fpm.ini", fpmConfigurationPath: "/fixture/php/8.3.22/php-fpm.conf", fpmRunning: false),
                        PHPVersionConfiguration(version: phpFixtureSourceVersion, settings: overridden, inheritsDefault: false, cliIniPath: "/fixture/php/\(phpFixtureSourceVersion)/cli.ini", fpmIniPath: "/fixture/php/\(phpFixtureSourceVersion)/fpm.ini", fpmConfigurationPath: "/fixture/php/\(phpFixtureSourceVersion)/php-fpm.conf", fpmRunning: true),
                        PHPVersionConfiguration(version: "8.5.0", settings: shared, inheritsDefault: true, cliIniPath: "/fixture/php/8.5.0/cli.ini", fpmIniPath: "/fixture/php/8.5.0/fpm.ini", fpmConfigurationPath: "/fixture/php/8.5.0/php-fpm.conf", fpmRunning: false)
                    ], directory: "/fixture/php")
                    model.phpConfigurationError = mode == "php-settings-error" ? "Fixture: configuration save failed." : nil
                    model.phpConfigurationSaving = mode == "php-settings-saving"
                } else { model.phpConfigurationReadPending = true }
            default:
                model.state = .unavailable
                model.coreLaunchError = "Fixture: unsupported Settings fixture \(mode)."
                return model
            }
            return model
        }
        #endif
        let model = AppModel()
        if let argument = arguments.first(where: { $0.hasPrefix("--verification-open-settings=") }) {
            model.verificationOpenSettingsPage = SettingsPage(rawValue: String(argument.dropFirst("--verification-open-settings=".count)))
        }
        return model
    }

    var savedServiceIntents: Set<String>? {
        guard case .running(let status, _, _, _, _, _, _, _, _) = state else { return nil }
        return status.serviceIntents
    }

    func startupIssue(for service: String) -> String? { startupServiceIssues[service] }
    func isServiceReadPending(_ service: String) -> Bool {
        guard pendingServiceReads.contains(service) else { return false }
        if service == "Meilisearch" { return meilisearchStatus == nil }
        if service == "MariaDB" { return mariaDBStatus == nil }
        if service == "MinIO" { return minioStatus == nil }
        if service == "Typesense" { return typesenseStatus == nil }
        if service == "MongoDB" { return mongoDBStatus == nil }
        guard case .running(_, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = state else { return true }
        switch service {
        case "PHP": return php == nil
        case "routing": return routing == nil
        case "DNS": return dns == nil
        case "TLS": return tls == nil
        case "standard-ports": return ports == nil
        case "MySQL": return mysql == nil
        case "Mailpit": return mailpit == nil
        default: return true
        }
    }

    private func updateFixturePackages(mysql: MySQLStatus? = nil, mailpit: MailpitStatus? = nil, meilisearch: MeilisearchStatus? = nil, mariaDB: MariaDBStatus? = nil, minio: MinIOStatus? = nil, typesense: TypesenseStatus? = nil, mongoDB: MongoDBStatus? = nil) {
        if let meilisearch { meilisearchStatus = meilisearch }
        if let mariaDB { mariaDBStatus = mariaDB }
        if let minio { minioStatus = minio }
        if let typesense { typesenseStatus = typesense }
        if let mongoDB { mongoDBStatus = mongoDB }
        guard isSettingsFixture,
              case .running(let status, let projects, let php, let routing, let dns, let tls, let ports, let oldMySQL, let oldMailpit) = state else { return }
        state = .running(status, projects, php, routing, dns, tls, ports, mysql ?? oldMySQL, mailpit ?? oldMailpit)
    }

    func notePopoverPresented() {
        let count = earlyProjectList?.count ?? {
            if case .running(_, let projects, _, _, _, _, _, _, _) = state { return projects.count }
            return 0
        }()
        let connection = self.earlyProjectList == nil ? "connecting" : "connected"
        Self.startupLogger.info("startup milestone=popover-view-presented known-projects=\(count) connection=\(connection, privacy: .public)")
    }

    func refresh(whileRelationshipMutationInFlight: Bool = false) async {
        guard !isSettingsFixture else { return }
        if ProcessInfo.processInfo.environment["VAELEN_TEST_ALLOW_CORE_START"] == "1",
           VaelenTestRuntimePaths.isolatedSupportRoot() == nil {
            state = .unavailable
            return
        }
        guard !relationshipMutationInFlight || whileRelationshipMutationInFlight else {
            refreshRequested = true
            return
        }
        guard !refreshInFlight else {
            refreshRequested = true
            return
        }
        refreshInFlight = true
        defer {
            refreshInFlight = false
            phpCatalogReadPending = false
            if refreshRequested {
                refreshRequested = false
                Task { @MainActor [weak self] in await self?.refresh() }
            }
        }

        refreshGeneration += 1
        let generation = refreshGeneration
        projectReportsTask?.cancel()
        projectReportsTask = nil
        let refreshStarted = ContinuousClock.now
        projectStartupMilestones = [:]
        relationshipSnapshotGeneration += 1
        let relationshipGeneration = relationshipSnapshotGeneration
        let hasRunningSnapshot: Bool
        if case .running = state { hasRunningSnapshot = true } else { hasRunningSnapshot = false }
        if let client { await client.disconnect() }
        let paths = CoreEndpointPaths()
        let client = VaelenCoreClient(
            transport: UnixSocketTransport(path: paths.socketPath),
            identity: ClientIdentity(name: "Vaelen.app", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
        self.client = client
        if !hasRunningSnapshot { state = .connecting }
        if !hasRunningSnapshot { earlyProjectList = nil }
        do {
            let handshakeStarted = ContinuousClock.now
            do {
                try await client.connect()
            } catch let error as CoreClientError {
                guard case .coreUnavailable = error else { throw error }
                let coreStarted: Bool
                if ProcessInfo.processInfo.environment["VAELEN_TEST_ALLOW_CORE_START"] == "1" {
                    guard VaelenTestRuntimePaths.isolatedSupportRoot() != nil else { throw error }
                    try CoreProcessManager.shared.start()
                    coreStarted = true
                } else if VaelenTestRuntimePaths.isolatedSupportRoot() != nil {
                    throw error
                } else {
                    coreStarted = try await CoreStartupHelperGate.run(
                        reconcileHelper: { try await self.registerCurrentPrivilegedHelper() },
                        startCore: { try CoreProcessManager.shared.start() }
                    )
                }
                guard coreStarted else { throw HelperRegistrationError.failed(Self.helperApprovalGuidance) }
                var connected = false
                for _ in 0..<20 {
                    try await Task.sleep(for: .milliseconds(100))
                    do {
                        try await client.connect()
                        connected = true
                        break
                    } catch let retryError as CoreClientError {
                        guard case .coreUnavailable = retryError else { throw retryError }
                    }
                }
                guard connected else { throw CoreClientError.coreUnavailable }
            }
            Self.startupLogger.info("startup phase=initial-ipc-handshake elapsed_ms=\(Self.elapsedMilliseconds(since: handshakeStarted))")

            let discoveryStarted = ContinuousClock.now
            let projects = try await discoverProjects()
            let discoveryElapsed = Self.elapsedMilliseconds(since: discoveryStarted)
            let identitiesReadyAt = Self.elapsedMilliseconds(since: refreshStarted)
            earlyProjectList = projects
            projectStartupMilestones["allCardIdentities"] = Double(identitiesReadyAt) / 1_000
            Self.startupLogger.info("startup phase=project-discovery-ipc count=\(projects.count) elapsed_ms=\(discoveryElapsed)")
            guard generation == refreshGeneration else { await client.disconnect(); return }
            if case .running(let oldStatus, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = state {
                state = .running(oldStatus, projects, php, routing, dns, tls, ports, mysql, mailpit)
            }
            Self.startupLogger.info("startup milestone=all-card-identities-ui-model count=\(projects.count) elapsed_ms=\(Self.elapsedMilliseconds(since: refreshStarted))")
            projectReports = []
            projectReportErrors = [:]
            beginServiceReadinessCheck(generation: generation)

            let statusStarted = ContinuousClock.now
            let status = try await trackedServiceOperation("Core status") { try await client.status() }
            Self.startupLogger.info("startup phase=core-status-ipc elapsed_ms=\(Self.elapsedMilliseconds(since: statusStarted))")

            startProjectReports(projects, generation: generation, refreshStarted: refreshStarted)
            startupServiceIssues = status.serviceIssues ?? [:]
            if !startupServiceIssues.isEmpty {
                finishServiceReadinessCheck(.attention)
            }
            if !VaelenActivitySignal.markActive() {
                serviceError = "Vaelen is running, but its shell activity signal could not be saved. PHP will refuse to fall back until this is repaired."
            }
            coreLaunchError = nil
            let cachedPHP: PHPVersionsResult?
            let cachedRouting: RouterStatus?
            let cachedDNS: DNSStatus?
            let cachedTLS: TLSStatus?
            let cachedPorts: StandardPortsStatus?
            let cachedMySQL: MySQLStatus?
            let cachedMailpit: MailpitStatus?
            if case .running(_, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = state {
                cachedPHP = php; cachedRouting = routing; cachedDNS = dns; cachedTLS = tls
                cachedPorts = ports; cachedMySQL = mysql; cachedMailpit = mailpit
            } else {
                cachedPHP = nil; cachedRouting = nil; cachedDNS = nil; cachedTLS = nil
                cachedPorts = nil; cachedMySQL = nil; cachedMailpit = nil
            }

            pendingServiceReads.formUnion(["PHP", "routing", "DNS", "TLS", "standard-ports", "MySQL", "Mailpit", "Meilisearch", "MariaDB", "MinIO", "Typesense", "MongoDB", "Cloudflare Tunnel"])
            phpCatalogReadPending = true
            state = .running(status, projects, cachedPHP, cachedRouting, cachedDNS, cachedTLS, cachedPorts, cachedMySQL, cachedMailpit)

            let serviceReadsStarted = ContinuousClock.now
            async let phpTask = trackedIndependentCoreRead("PHP") { try await $0.phpVersions() }
            async let routingTask = trackedIndependentCoreRead("routing") { try await $0.routingStatus() }
            async let dnsTask = trackedIndependentCoreRead("DNS") { try await $0.dnsStatus() }
            async let tlsTask = trackedIndependentCoreRead("TLS") { try await $0.tlsStatus() }
            async let portsTask = trackedIndependentCoreRead("standard-ports") { try await $0.portsStatus() }
            async let mysqlTask = trackedIndependentCoreRead("MySQL") { try await $0.mysqlStatus() }
            async let mailpitTask = trackedIndependentCoreRead("Mailpit") { try await $0.mailpitStatus() }
            async let meilisearchTask = trackedIndependentCoreRead("Meilisearch") { try await $0.meilisearchStatus() }
            async let mariaDBTask = trackedIndependentCoreRead("MariaDB") { try await $0.mariaDBStatus() }
            async let minioTask = trackedIndependentCoreRead("MinIO") { try await $0.minioStatus() }
            async let typesenseTask = trackedIndependentCoreRead("Typesense") { try await $0.typesenseStatus() }
            async let mongoDBTask = trackedIndependentCoreRead("MongoDB") { try await $0.mongoDBStatus() }
            async let cloudflareTunnelTask = trackedIndependentCoreRead("Cloudflare Tunnel") { try await $0.cloudflareTunnelStatus() }
            let (php, routing, dns, tls, ports, mysql, mailpit, meilisearch, mariaDB, minio, typesense, mongoDB, cloudflareTunnel) = await (phpTask, routingTask, dnsTask, tlsTask, portsTask, mysqlTask, mailpitTask, meilisearchTask, mariaDBTask, minioTask, typesenseTask, mongoDBTask, cloudflareTunnelTask)
            Self.startupLogger.info("startup phase=eleven-service-reads elapsed_ms=\(Self.elapsedMilliseconds(since: serviceReadsStarted))")
            guard generation == refreshGeneration else { await client.disconnect(); return }
            if startupServiceIssues.isEmpty {
                let successCount = [php != nil, routing != nil, dns != nil, tls != nil, ports != nil, mysql != nil, mailpit != nil, meilisearch != nil, mariaDB != nil, minio != nil, typesense != nil, mongoDB != nil, cloudflareTunnel != nil].filter { $0 }.count
                finishServiceReadinessCheck(CoreServiceReadiness.resolve(serviceIssues: startupServiceIssues, requiredReadCount: 13, completedReadCount: 13, successfulReadCount: successCount))
            }
            meilisearchStatus = meilisearch
            mariaDBStatus = mariaDB
            minioStatus = minio
            typesenseStatus = typesense
            mongoDBStatus = mongoDB
            cloudflareTunnelStatus = cloudflareTunnel
            state = .running(status, projects, php, routing, dns, tls, ports, mysql, mailpit)

            let linkedProjects = try await client.linkedProjects()
            let parkedFolders = try await client.parkedPaths()
            let configuredRoutes: [RouteIntent]?
            let configuredRoutesError: String?
            do {
                configuredRoutes = try await client.routeList()
                configuredRoutesError = nil
            } catch {
                configuredRoutes = nil
                configuredRoutesError = error.localizedDescription
            }
            let localProxies: [LocalProxyWire]?
            let localProxiesError: String?
            do {
                localProxies = try await client.localProxyList()
                localProxiesError = nil
            } catch {
                localProxies = nil
                localProxiesError = error.localizedDescription
            }
            let phpCatalog = try? await client.phpCatalog()
            phpCatalogReadPending = false
            let phpOperation = try? await client.phpOperation()
            guard generation == refreshGeneration else { await client.disconnect(); return }
            self.configuredRoutes = configuredRoutes
            self.configuredRoutesError = configuredRoutesError
            self.localProxies = localProxies
            self.localProxiesError = localProxiesError
            if relationshipGeneration == relationshipSnapshotGeneration {
                self.linkedProjects = linkedProjects
                self.parkedFolders = parkedFolders
                projectRelationshipsRefreshError = nil
            }
            self.phpCatalog = phpCatalog
            if let phpCatalog {
                lastAutomaticPHPCheckRequestAt = phpCatalog.catalogCheckedAt ?? Date()
                phpCatalogCheckError = phpCatalog.catalogCheckError
            }
            self.phpOperation = phpOperation
            state = .running(status, projects, php, routing, dns, tls, ports, mysql, mailpit)
            refreshError = nil
            await refreshPHPConfiguration()
            if !hasRunningSnapshot, projectSettingsVisible, generation == refreshGeneration {
                await refreshNodeSelections()
            }
        } catch let error as CoreClientError {
            guard generation == refreshGeneration else { return }
            await client.disconnect()
            if hasRunningSnapshot || isShowingRunningSnapshot {
                refreshError = refreshMessage(for: error)
                if serviceReadiness == .checking { finishServiceReadinessCheck(.unavailable) }
                return
            }
            if case .coreUnavailable = error {
                coreLaunchError = "Vaelen Core did not become ready within 2 seconds. Try Refresh or relaunch Vaelen."
            }
            switch error {
            case .coreUnavailable: state = .unavailable; finishServiceReadinessCheck(.unavailable)
            case .protocolIncompatible(let client, let core): state = .incompatible("Protocol mismatch: client \(client), Core \(core). Restart Vaelen Core and try again."); finishServiceReadinessCheck(.attention)
            case .coreIncompatible(let reason): state = .incompatible("\(reason) Restart Vaelen Core and try again."); finishServiceReadinessCheck(.attention)
            default: state = .unavailable
            }
            if !hasRunningSnapshot { finishServiceReadinessCheck(.unavailable) }
            markPendingProjectReportsUnavailable()
        } catch {
            guard generation == refreshGeneration else { return }
            await client.disconnect()
            if hasRunningSnapshot {
                refreshError = error.localizedDescription
                if serviceReadiness == .checking { finishServiceReadinessCheck(.unavailable) }
                return
            }
            coreLaunchError = error.localizedDescription
            state = .unavailable
            if !hasRunningSnapshot { finishServiceReadinessCheck(.unavailable) }
            markPendingProjectReportsUnavailable()
        }
    }

    private func beginServiceReadinessCheck(generation: Int) {
        serviceCheckTimeoutTask?.cancel()
        let preserveReadinessOnTimeout = isShowingRunningSnapshot && serviceReadiness != .checking
        if !preserveReadinessOnTimeout { serviceReadiness = .checking }
        serviceCheckStartedAt = .now
        pendingServiceReads = []
        serviceCheckTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, self.refreshGeneration == generation, self.serviceCheckStartedAt != nil else { return }
            let outstanding = self.pendingServiceReads.sorted().joined(separator: ",")
            let elapsed = self.serviceCheckStartedAt.map(Self.elapsedMilliseconds(since:)) ?? 12_000
            Self.startupLogger.error("startup milestone=service-state-timeout elapsed_ms=\(elapsed) outstanding=\(outstanding, privacy: .public)")
            let unavailable = CoreServiceReadiness.resolve(serviceIssues: self.startupServiceIssues, requiredReadCount: 9, completedReadCount: 0, successfulReadCount: 0, timedOut: true)
            if !preserveReadinessOnTimeout { self.finishServiceReadinessCheck(unavailable) }
        }
    }

    private func finishServiceReadinessCheck(_ readiness: CoreServiceReadiness) {
        serviceCheckTimeoutTask?.cancel()
        serviceCheckTimeoutTask = nil
        serviceReadiness = readiness
        if let started = serviceCheckStartedAt {
            let result: String
            switch readiness {
            case .checking: result = "checking"
            case .ready: result = "ready"
            case .attention: result = "attention"
            case .unavailable: result = "unavailable"
            }
            Self.startupLogger.info("startup milestone=service-state-completion result=\(result, privacy: .public) elapsed_ms=\(Self.elapsedMilliseconds(since: started))")
            serviceCheckStartedAt = nil
        }
    }

    private func trackedServiceOperation<Value>(_ label: String, operation: () async throws -> Value) async throws -> Value {
        pendingServiceReads.insert(label)
        defer { pendingServiceReads.remove(label) }
        return try await operation()
    }

    private func trackedIndependentCoreRead<Value: Sendable>(_ label: String, operation: @escaping @Sendable (VaelenCoreClient) async throws -> Value) async -> Value? {
        pendingServiceReads.insert(label)
        defer { pendingServiceReads.remove(label) }
        return await independentCoreRead(label, operation: operation)
    }

    private func startProjectReports(_ projects: [ProjectWire], generation: Int, refreshStarted: ContinuousClock.Instant) {
        Self.startupLogger.info("startup milestone=project-reports-started count=\(projects.count) elapsed_ms=\(Self.elapsedMilliseconds(since: refreshStarted))")
        if projects.isEmpty {
            projectStartupMilestones["allFreshDetails"] = Double(Self.elapsedMilliseconds(since: refreshStarted)) / 1_000
            Self.startupLogger.info("startup milestone=all-fresh-details count=0 elapsed_ms=\(Self.elapsedMilliseconds(since: refreshStarted))")
            return
        }
        projectReportsTask = Task { @MainActor [weak self] in
            await self?.refreshProjectReports(projects, generation: generation, refreshStarted: refreshStarted)
        }
    }

    private func refreshProjectReports(_ projects: [ProjectWire], generation: Int, refreshStarted: ContinuousClock.Instant) async {
        let reportsStarted = ContinuousClock.now
        let snapshotID = await independentCoreRead("project-observation-snapshot") { try await $0.projectObservationSnapshot() }
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        Self.startupLogger.info("startup phase=report-snapshot elapsed_ms=\(Self.elapsedMilliseconds(since: reportsStarted)) available=\(snapshotID != nil)")
        await withTaskGroup(of: (String, ProjectEnvironmentReport?, String?).self) { group in
            var next = 0
            let concurrency = min(4, projects.count)
            func submit(_ project: ProjectWire) {
                group.addTask {
                    let report = await self.independentCoreRead("report-\(project.name)") { client in
                        try await client.projectStatus(selector: project.id?.uuidString, workingDirectory: project.path, snapshotID: snapshotID)
                    }
                    return (project.path, report, report == nil ? "Project diagnostics unavailable. Refresh to retry." : nil)
                }
            }
            while next < concurrency { submit(projects[next]); next += 1 }
            while let (path, report, reportError) = await group.next() {
                guard generation == refreshGeneration, !Task.isCancelled else { group.cancelAll(); return }
                if let report {
                    projectReports.removeAll { $0.identity.path == path }
                    projectReports.append(report)
                    projectReportErrors.removeValue(forKey: path)
                    if projectStartupMilestones["firstFreshDetail"] == nil {
                        let elapsed = Self.elapsedMilliseconds(since: refreshStarted)
                        projectStartupMilestones["firstFreshDetail"] = Double(elapsed) / 1_000
                        Self.startupLogger.info("startup milestone=first-fresh-detail elapsed_ms=\(elapsed)")
                    }
                } else if let reportError {
                    projectReportErrors[path] = reportError
                }
                if next < projects.count { submit(projects[next]); next += 1 }
            }
        }
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        let reportElapsed = Self.elapsedMilliseconds(since: reportsStarted)
        if projectReports.count == projects.count {
            let elapsed = Self.elapsedMilliseconds(since: refreshStarted)
            projectStartupMilestones["allFreshDetails"] = Double(elapsed) / 1_000
            Self.startupLogger.info("startup milestone=all-fresh-details count=\(projects.count) elapsed_ms=\(elapsed)")
        }
        Self.startupLogger.info("startup phase=reports count=\(projects.count) completed=\(self.projectReports.count) failed=\(self.projectReportErrors.count) elapsed_ms=\(reportElapsed)")
        projectReportsTask = nil
    }

    private func markPendingProjectReportsUnavailable() {
        guard let earlyProjectList else { return }
        for project in earlyProjectList where !projectReports.contains(where: { $0.identity.path == project.path }) {
            projectReportErrors[project.path] = "Core is unavailable; project diagnostics could not be refreshed."
        }
    }

    private func independentCoreRead<Value: Sendable>(_ label: String, operation: @escaping @Sendable (VaelenCoreClient) async throws -> Value) async -> Value? {
        let paths = CoreEndpointPaths()
        let worker = VaelenCoreClient(
            transport: UnixSocketTransport(path: paths.socketPath),
            identity: ClientIdentity(name: "Vaelen.app.project-refresh", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
        do {
            let handshakeStarted = ContinuousClock.now
            try await worker.connect()
            Self.startupLogger.info("startup phase=ipc-handshake label=\(label, privacy: .public) elapsed_ms=\(Self.elapsedMilliseconds(since: handshakeStarted))")
            let requestStarted = ContinuousClock.now
            let value = try await operation(worker)
            Self.startupLogger.info("startup phase=ipc-request label=\(label, privacy: .public) elapsed_ms=\(Self.elapsedMilliseconds(since: requestStarted))")
            await worker.disconnect()
            return value
        } catch {
            Self.startupLogger.warning("startup phase=ipc-request-failed label=\(label, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            await worker.disconnect()
            return nil
        }
    }

    private func discoverProjects() async throws -> [ProjectWire] {
        let paths = CoreEndpointPaths()
        let discoveryClient = VaelenCoreClient(
            transport: UnixSocketTransport(path: paths.socketPath),
            identity: ClientIdentity(name: "Vaelen.app.project-list", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
        do {
            let handshakeStarted = ContinuousClock.now
            try await discoveryClient.connect()
            Self.startupLogger.info("startup phase=ipc-handshake label=project-list elapsed_ms=\(Self.elapsedMilliseconds(since: handshakeStarted))")
            let requestStarted = ContinuousClock.now
            let projects = try await discoveryClient.projectList()
            Self.startupLogger.info("startup phase=ipc-request label=project-list elapsed_ms=\(Self.elapsedMilliseconds(since: requestStarted))")
            await discoveryClient.disconnect()
            return projects
        } catch {
            await discoveryClient.disconnect()
            throw error
        }
    }

    private static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let components = start.duration(to: .now).components
        return Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
    }

    func trustLocalCA() async {
        guard beginServiceOperation("Trusting Local HTTPS…"), let client else { return }
        do { _ = try await client.tlsTrustLocalCA(); await refresh() } catch { trustError = error.localizedDescription }
        finishServiceOperation(error: trustError)
    }

    func removeLocalCATrust() async {
        guard beginServiceOperation("Removing Local HTTPS trust…"), let client else { return }
        do { _ = try await client.tlsRemoveLocalCATrust(); await refresh(); finishServiceOperation() } catch { finishServiceOperation(error: error.localizedDescription) }
    }

    func installStandardPorts() async {
        await performServiceCommand("Enabling standard ports…", service: "standard-ports") { [self] client in
            try await preparePrivilegedHelper(using: client)
            _ = try await client.portsInstall()
        }
    }

    func removeStandardPorts() async {
        await performServiceCommand("Disabling standard ports…", service: "standard-ports") { client in
            _ = try await client.portsRemove()
        }
    }

    func startDNS() async {
        await performServiceCommand("Starting DNS…", service: "dns") { [self] client in
            try await preparePrivilegedHelper(using: client)
            _ = try await client.dnsInstall(takeover: false)
        }
    }

    private static let helperApprovalGuidance = "Approve Vaelen’s privileged daemon in System Settings → General → Login Items & Extensions → Allow in the Background, then retry."
    private static let registeredHelperDigestKey = "registeredPrivilegedHelperSHA256"
    private static let pendingHelperDigestKey = "pendingPrivilegedHelperSHA256"

    private func registerCurrentPrivilegedHelper() async throws -> Bool {
        guard ProcessInfo.processInfo.environment["VAELEN_TEST_ALLOW_CORE_START"] != "1",
              VaelenTestRuntimePaths.isolatedSupportRoot() == nil else { return false }
        guard #available(macOS 13, *) else { return true }
        let service = SMAppService.daemon(plistName: "dev.vaelen.privileged-helper.plist")
        let digest = try helperRegistrationDigest()
        let defaults = UserDefaults.standard
        let registeredDigest = defaults.string(forKey: Self.registeredHelperDigestKey)
        let pendingDigest = defaults.string(forKey: Self.pendingHelperDigestKey)

        switch HelperRegistrationDigestPolicy.resolve(
            serviceEnabled: service.status == .enabled,
            serviceRequiresApproval: service.status == .requiresApproval,
            packagedDigest: digest,
            registeredDigest: registeredDigest,
            pendingDigest: pendingDigest
        ) {
        case .useCurrentRegistration:

            return true
        case .approvalRequired:
            return false
        case .reconcile:
            break
        }

        if (service.status == .enabled || service.status == .requiresApproval), registeredDigest != digest {
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    service.unregister { error in
                        if let error { continuation.resume(throwing: error) }
                        else {

                            DispatchQueue.main.async { continuation.resume() }
                        }
                    }
                }
            } catch {
                throw HelperRegistrationError.failed("macOS could not replace the registered helper: \(error.localizedDescription)")
            }
        }

        if service.status != .enabled && service.status != .requiresApproval {
            do { try service.register() }
            catch { throw HelperRegistrationError.failed(error.localizedDescription) }
        }

        switch service.status {
        case .enabled:
            defaults.set(digest, forKey: Self.pendingHelperDigestKey)
            return true
        case .requiresApproval:
            defaults.set(digest, forKey: Self.pendingHelperDigestKey)
            return false
        case .notRegistered:
            throw HelperRegistrationError.failed("macOS did not register Vaelen’s privileged daemon.")
        case .notFound:
            throw HelperRegistrationError.failed("macOS could not find Vaelen’s packaged privileged daemon.")
        @unknown default:
            throw HelperRegistrationError.failed("macOS could not find Vaelen’s packaged privileged daemon.")
        }
    }

    private func helperRegistrationDigest() throws -> String {
        let manifestURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/vaelen-privileged-helper.manifest")
        return try String(contentsOf: manifestURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func preparePrivilegedHelper(using client: VaelenCoreClient) async throws {
        guard try await registerCurrentPrivilegedHelper() else { throw HelperRegistrationError.failed(Self.helperApprovalGuidance) }
        let helperProbe = try await client.dnsStatus()
        guard helperProbe.health != "privilege-unavailable" else {
            throw HelperRegistrationError.failed("The registered privileged helper did not respond to Core’s XPC inspection.")
        }
        let digest = try helperRegistrationDigest()
        UserDefaults.standard.set(digest, forKey: Self.registeredHelperDigestKey)
        UserDefaults.standard.removeObject(forKey: Self.pendingHelperDigestKey)
    }

    func stopDNS() async {
        await performServiceCommand("Stopping DNS…", service: "dns") { client in _ = try await client.dnsRemove() }
    }

    private static func serviceDataBackupFixtureInventory() -> ServiceInstanceInventoryResult {
        let projectID = ProjectID(rawValue: UUID(uuidString: "FC4F0F67-BB5C-4925-A3F5-A47BB40CFF92")!)
        return ServiceInstanceInventoryResult(entries: [
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .mysql, name: try! ProjectInstanceName("default"), packageIdentifier: "mysql-8.4.11", endpoint: .mysql(port: 13306), dataDirectory: "/fixture/vaelen/mysql/default/data"), owners: [], assessedHealth: "stopped", eligibleForProjectBinding: true),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("fixture-pg"), packageIdentifier: "postgresql-18.6", endpoint: .postgresql(port: 15432), dataDirectory: "/fixture/vaelen/postgresql/fixture-pg/data"), owners: [.manual], assessedHealth: "stopped", eligibleForProjectBinding: true),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("fixture-cache"), packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: 16379), dataDirectory: "/fixture/vaelen/valkey/fixture-cache/data"), owners: [.manual], assessedHealth: "recovery-required", eligibleForProjectBinding: false),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("stopped-cache"), packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: 16384), dataDirectory: "/fixture/vaelen/valkey/stopped-cache/data"), owners: [.manual], assessedHealth: "stopped", eligibleForProjectBinding: true),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("project-owned"), packageIdentifier: "postgresql-18.6", endpoint: .postgresql(port: 15433), dataDirectory: "/fixture/vaelen/postgresql/project-owned/data"), owners: [.project(projectID: projectID, alias: try! ProjectBindingAlias("database"), version: "postgresql-18.6")], assessedHealth: "stopped", eligibleForProjectBinding: false),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("running-cache"), packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: 16380), dataDirectory: "/fixture/vaelen/valkey/running-cache/data"), owners: [.manual], assessedHealth: "healthy", eligibleForProjectBinding: true)
        ])
    }

    func serviceDataBackupBlockReason(for entry: ServiceInstanceInventoryEntryWire) -> String? {
        let supportedInstance = entry.instance.kind == .postgresql || entry.instance.kind == .valkey
            || (entry.instance.kind == .mysql && entry.instance.name.value == "default")
        guard supportedInstance else { return "Choose the MySQL default or a named PostgreSQL or Valkey instance." }
        if entry.owners.contains(where: { if case .project = $0 { true } else { false } }) {
            return "A project owns this instance. Release its project claims before backing it up or restoring it."
        }
        guard let health = entry.assessedHealth else { return "Core has not confirmed this instance's current state." }
        if health == "stopped" { return nil }
        if entry.instance.kind == .valkey && health == "recovery-required" { return nil }
        return health == "healthy" ? "Stop the service before backing it up or restoring it." : "Core cannot verify that this service is stopped: \(health)."
    }

    func refreshServiceDataBackupInventory() async {
        guard serviceOperation == nil else { return }
        clearServiceDataBackupReview()
        if isSettingsFixture {
            serviceDataBackupInventory = Self.serviceDataBackupFixtureInventory()
            serviceDataBackupInventoryError = nil
            return
        }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            let inventory = try await commandClient.serviceInstances()
            await commandClient.disconnect()
            serviceDataBackupInventory = inventory
            serviceDataBackupInventoryError = nil
        } catch {
            await commandClient.disconnect()
            serviceDataBackupInventoryError = error.localizedDescription
        }
    }

    func clearServiceDataBackupReview() {
        serviceDataBackupReviewGeneration &+= 1
        serviceDataBackupInspection = nil
        serviceDataBackupPreview = nil
        serviceDataBackupRecoveryPath = nil
        serviceDataBackupNotice = nil
        serviceError = nil
    }

    func createServiceDataBackup(for entry: ServiceInstanceInventoryEntryWire, at path: String) async -> Bool {
        clearServiceDataBackupReview()
        let generation = serviceDataBackupReviewGeneration
        if let reason = serviceDataBackupBlockReason(for: entry) { serviceError = reason; return false }
        if isSettingsFixture {
            serviceDataBackupInspection = Self.serviceDataBackupFixtureInspection(for: entry)
            serviceDataBackupNotice = "Fixture simulation only. No backup files were written."
            return true
        }
        let request = ServiceDataBackupRequest(backupAction: .create, kind: entry.instance.kind, name: entry.instance.name.value, path: path)
        guard let result = await requestServiceDataBackup(request, operation: "Creating service data backup…", reviewGeneration: generation), serviceDataBackupReviewGeneration == generation, let backup = result.backup else { return false }
        serviceDataBackupInspection = backup
        serviceDataBackupNotice = "Backup created and verified."
        return true
    }

    func verifyServiceDataBackup(at path: String, for entry: ServiceInstanceInventoryEntryWire) async {
        clearServiceDataBackupReview()
        let generation = serviceDataBackupReviewGeneration
        if isSettingsFixture {
            serviceDataBackupInspection = Self.serviceDataBackupFixtureInspection(for: entry)
            serviceDataBackupNotice = "Fixture simulation only. Bundle verification is not connected to Core."
            return
        }
        let request = ServiceDataBackupRequest(backupAction: .verify, path: path)
        guard let result = await requestServiceDataBackup(request, operation: "Verifying service data backup…", reviewGeneration: generation), serviceDataBackupReviewGeneration == generation, let backup = result.backup else { return }
        serviceDataBackupInspection = backup
        guard backup.manifest.engine == entry.instance.kind.rawValue,
              backup.manifest.instance == entry.instance.name.value,
              backup.manifest.packageIdentifier == entry.instance.packageIdentifier else {
            serviceError = "This verified bundle belongs to a different service instance or package."
            return
        }
        serviceDataBackupNotice = "Bundle integrity and exact instance identity verified."
    }

    func previewServiceDataBackupRestore(at path: String, for entry: ServiceInstanceInventoryEntryWire) async {
        clearServiceDataBackupReview()
        let generation = serviceDataBackupReviewGeneration
        if let reason = serviceDataBackupBlockReason(for: entry) { serviceError = reason; return }
        if isSettingsFixture {
            let inspection = Self.serviceDataBackupFixtureInspection(for: entry)
            serviceDataBackupInspection = inspection
            serviceDataBackupPreview = ServiceDataBackupResult(backupAction: .preview, backup: inspection, token: "fixture-one-use-token", expiresAt: Date().addingTimeInterval(300), recoveryPath: "\(entry.instance.dataDirectory)/data-recovery-fixture.bundle")
            serviceDataBackupNotice = "Fixture simulation only. Restore was previewed without changing files."
            return
        }
        let request = ServiceDataBackupRequest(backupAction: .preview, kind: entry.instance.kind, name: entry.instance.name.value, path: path)
        guard let result = await requestServiceDataBackup(request, operation: "Previewing service data restore…", reviewGeneration: generation), serviceDataBackupReviewGeneration == generation else { return }
        serviceDataBackupInspection = result.backup
        serviceDataBackupPreview = result
    }

    func applyServiceDataBackupRestore(at path: String, for entry: ServiceInstanceInventoryEntryWire) async {
        guard let token = serviceDataBackupPreview?.token else { serviceError = "Preview this restore again before applying it."; return }
        if let reason = serviceDataBackupBlockReason(for: entry) { clearServiceDataBackupReview(); serviceError = reason; return }
        let generation = serviceDataBackupReviewGeneration
        if isSettingsFixture {
            serviceDataBackupRecoveryPath = serviceDataBackupPreview?.recoveryPath
            serviceDataBackupPreview = nil
            serviceDataBackupNotice = "Fixture simulation only. No service data or recovery bundle was changed."
            return
        }
        serviceDataBackupPreview = nil
        let request = ServiceDataBackupRequest(backupAction: .apply, kind: entry.instance.kind, name: entry.instance.name.value, path: path, token: token)
        guard let result = await requestServiceDataBackup(request, operation: "Restoring service data…", reviewGeneration: generation), serviceDataBackupReviewGeneration == generation else { return }
        serviceDataBackupRecoveryPath = result.recoveryPath
        serviceDataBackupPreview = nil
        if let retainedRollbackPath = result.retainedRollbackPath {
            serviceDataBackupNotice = "Restore completed, but old-data cleanup failed. Retained rollback data: \(retainedRollbackPath). The service remains stopped."
        } else {
            serviceDataBackupNotice = "Restore completed. The service remains stopped."
        }
    }

    private func requestServiceDataBackup(_ request: ServiceDataBackupRequest, operation: String, reviewGeneration: UInt64) async -> ServiceDataBackupResult? {
        guard beginServiceOperation(operation) else { return nil }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            let result = try await commandClient.serviceDataBackup(request)
            if request.backupAction != .verify, let inventory = try? await commandClient.serviceInstances() {
                serviceDataBackupInventory = inventory
                serviceDataBackupInventoryError = nil
            }
            await commandClient.disconnect()
            finishServiceOperation()
            return result
        } catch {
            await commandClient.disconnect()
            finishServiceOperation(error: serviceDataBackupReviewGeneration == reviewGeneration ? error.localizedDescription : nil)
            return nil
        }
    }

    private static func serviceDataBackupFixtureInspection(for entry: ServiceInstanceInventoryEntryWire) -> ServiceDataBackupInspection {
        let manifest = ServiceDataBackupManifest(
            engine: entry.instance.kind.rawValue,
            instance: entry.instance.name.value,
            packageIdentifier: entry.instance.packageIdentifier,
            createdAt: Date(),
            dataDirectoryPermissions: 0o700,
            files: [
                ServiceDataBackupFile(path: entry.instance.kind == .postgresql ? "PG_VERSION" : "dump.rdb", bytes: 6_144, sha256: String(repeating: "a", count: 64), permissions: 0o600),
                ServiceDataBackupFile(path: "fixture-data.bin", bytes: 12_288, sha256: String(repeating: "b", count: 64), permissions: 0o600)
            ],
            directories: []
        )
        return ServiceDataBackupInspection(manifest: manifest, bundleSHA256: String(repeating: "c", count: 64), dataTreeSHA256: String(repeating: "d", count: 64))
    }

    func installMySQL() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(mysql: MySQLStatus(state: .installed, health: "not-initialized", installedVersion: MySQLModule.defaultVersion, selectedVersion: nil, pid: nil, port: 3306, socket: "/fixture/mysql.sock", datadir: "/fixture/mysql-data", executablePath: "/fixture/mysqld"))
            return
        }
        await performServiceCommand("Installing MySQL…") { client in _ = try await client.mysqlInstall(MySQLModule.defaultVersion); _ = try await client.mysqlUse(MySQLModule.defaultVersion) }
    }
    func startMySQL() async { await performServiceCommand("Starting MySQL…") { client in let status = try await client.mysqlStatus(); if status.health == "not-initialized" { _ = try await client.mysqlInitialize() }; _ = try await client.mysqlStart() } }
    func stopMySQL() async { await performServiceCommand("Stopping MySQL…") { client in _ = try await client.mysqlStop() } }
    func removeMySQL(_ version: String) async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(mysql: MySQLStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, selectedVersion: nil, pid: nil, port: 3306, socket: "/fixture/mysql.sock", datadir: "/fixture/mysql-data", executablePath: "/fixture/mysqld"))
            return
        }
        await performServiceCommand("Removing MySQL package…") { client in _ = try await client.mysqlRemove(version) }
    }
    func installMailpit() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(mailpit: MailpitStatus(state: .installed, health: "stopped", installedVersion: MailpitModule.defaultVersion, pid: nil, smtpPort: 1025, httpPort: 8025, database: "/fixture/mailpit.db", uiEndpoint: "http://127.0.0.1:8025", executablePath: "/fixture/mailpit"))
            return
        }
        await performServiceCommand("Installing Mailpit…") { client in _ = try await client.mailpitInstall(MailpitModule.defaultVersion) }
    }
    func startMailpit() async { await performServiceCommand("Starting Mailpit…") { client in _ = try await client.mailpitStart() } }
    func stopMailpit() async { await performServiceCommand("Stopping Mailpit…") { client in _ = try await client.mailpitStop() } }
    func removeMailpit(_ version: String) async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(mailpit: MailpitStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, smtpPort: 1025, httpPort: 8025, database: "/fixture/mailpit.db", uiEndpoint: "http://127.0.0.1:8025", executablePath: "/fixture/mailpit"))
            return
        }
        await performServiceCommand("Removing Mailpit package…") { client in _ = try await client.mailpitRemove(version) }
    }
    func installMeilisearch() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(meilisearch: MeilisearchStatus(state: .installed, health: "stopped", installedVersion: MeilisearchModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch"))
            return
        }
        await performServiceCommand("Installing Meilisearch…") { client in _ = try await client.meilisearchInstall(MeilisearchModule.defaultVersion) }
    }
    func startMeilisearch() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(meilisearch: MeilisearchStatus(state: .running, health: "healthy", installedVersion: MeilisearchModule.defaultVersion, pid: 4242, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch"))
            return
        }
        await performServiceCommand("Starting Meilisearch…") { client in _ = try await client.meilisearchStart() }
    }
    func stopMeilisearch() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(meilisearch: MeilisearchStatus(state: .stopped, health: "stopped", installedVersion: MeilisearchModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch"))
            return
        }
        await performServiceCommand("Stopping Meilisearch…") { client in _ = try await client.meilisearchStop() }
    }
    func removeMeilisearch(_ version: String) async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(meilisearch: MeilisearchStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch"))
            return
        }
        await performServiceCommand("Removing Meilisearch package…") { client in _ = try await client.meilisearchRemove(version) }
    }
    func installTypesense() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(typesense: TypesenseStatus(state: .installed, health: "stopped", installedVersion: TypesenseModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key"))
            return
        }
        await performServiceCommand("Installing Typesense…") { client in _ = try await client.typesenseInstall(TypesenseModule.defaultVersion) }
    }
    func startTypesense() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(typesense: TypesenseStatus(state: .running, health: "healthy", installedVersion: TypesenseModule.defaultVersion, pid: 4242, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key"))
            return
        }
        await performServiceCommand("Starting Typesense…") { client in _ = try await client.typesenseStart() }
    }
    func stopTypesense() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(typesense: TypesenseStatus(state: .stopped, health: "stopped", installedVersion: TypesenseModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key"))
            return
        }
        await performServiceCommand("Stopping Typesense…") { client in _ = try await client.typesenseStop() }
    }
    func removeTypesense(_ version: String) async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(typesense: TypesenseStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key"))
            return
        }
        await performServiceCommand("Removing Typesense package…") { client in _ = try await client.typesenseRemove(version) }
    }
    func installMongoDB() async {
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }; serviceError = nil; updateFixturePackages(mongoDB: MongoDBStatus(state: .installed, health: "stopped", installedVersion: MongoDBModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")); return }
        await performServiceCommand("Installing MongoDB…") { client in _ = try await client.mongoDBInstall(MongoDBModule.defaultVersion) }
    }
    func startMongoDB() async {
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }; serviceError = nil; updateFixturePackages(mongoDB: MongoDBStatus(state: .running, health: "healthy", installedVersion: MongoDBModule.defaultVersion, pid: 4242, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")); return }
        await performServiceCommand("Starting MongoDB…") { client in _ = try await client.mongoDBStart() }
    }
    func stopMongoDB() async {
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }; serviceError = nil; updateFixturePackages(mongoDB: MongoDBStatus(state: .stopped, health: "stopped", installedVersion: MongoDBModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")); return }
        await performServiceCommand("Stopping MongoDB…") { client in _ = try await client.mongoDBStop() }
    }
    func removeMongoDB(_ version: String) async {
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }; serviceError = nil; updateFixturePackages(mongoDB: MongoDBStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")); return }
        await performServiceCommand("Removing MongoDB package…") { client in _ = try await client.mongoDBRemove(version) }
    }
    func installMariaDB() async {
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }; serviceError = nil; updateFixturePackages(mariaDB: MariaDBStatus(state: .installed, health: "stopped", installedVersion: MariaDBModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")); return }
        await performServiceCommand("Installing MariaDB…") { client in _ = try await client.mariaDBInstall(MariaDBModule.defaultVersion) }
    }
    func startMariaDB() async {
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }; serviceError = nil; updateFixturePackages(mariaDB: MariaDBStatus(state: .running, health: "healthy", installedVersion: MariaDBModule.defaultVersion, pid: 4242, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")); return }
        await performServiceCommand("Starting MariaDB…") { client in _ = try await client.mariaDBStart() }
    }
    func stopMariaDB() async {
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }; serviceError = nil; updateFixturePackages(mariaDB: MariaDBStatus(state: .stopped, health: "stopped", installedVersion: MariaDBModule.defaultVersion, pid: nil, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")); return }
        await performServiceCommand("Stopping MariaDB…") { client in _ = try await client.mariaDBStop() }
    }
    func removeMariaDB(_ version: String) async {
        if isSettingsFixture { if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }; serviceError = nil; updateFixturePackages(mariaDB: MariaDBStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")); return }
        await performServiceCommand("Removing MariaDB package…") { client in _ = try await client.mariaDBRemove(version) }
    }
    func installMinIO() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(minio: MinIOStatus(state: .installed, health: "stopped", installedVersion: MinIOModule.defaultVersion, pid: nil, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: "vaelen", secretKey: "fixture-minio-secret"))
            return
        }
        await performServiceCommand("Building MinIO from source…") { client in _ = try await client.minioInstall(MinIOModule.defaultVersion) }
    }
    func startMinIO() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: start failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(minio: MinIOStatus(state: .running, health: "healthy", installedVersion: MinIOModule.defaultVersion, pid: 4242, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: "vaelen", secretKey: "fixture-minio-secret"))
            return
        }
        await performServiceCommand("Starting MinIO…") { client in _ = try await client.minioStart() }
    }
    func stopMinIO() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: stop failed; Core state is unchanged."; return }
            serviceError = nil
            updateFixturePackages(minio: MinIOStatus(state: .stopped, health: "stopped", installedVersion: MinIOModule.defaultVersion, pid: nil, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: "vaelen", secretKey: "fixture-minio-secret"))
            return
        }
        await performServiceCommand("Stopping MinIO…") { client in _ = try await client.minioStop() }
    }
    func removeMinIO(_ version: String) async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: removal failed; Core inventory is unchanged."; return }
            serviceError = nil
            updateFixturePackages(minio: MinIOStatus(state: .notInstalled, health: "not-installed", installedVersion: nil, pid: nil, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: "vaelen", secretKey: "fixture-minio-secret"))
            return
        }
        await performServiceCommand("Removing MinIO package…") { client in _ = try await client.minioRemove(version) }
    }
    func openMailpit() async { guard beginServiceOperation("Opening Mailpit…"), let client else { return }; do { let status = try await client.mailpitStatus(); guard status.state == .running else { throw NSError(domain: "Vaelen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Mailpit is not healthy; start it before opening the UI."]) }; NSWorkspace.shared.open(URL(string: status.uiEndpoint)!); finishServiceOperation() } catch { finishServiceOperation(error: error.localizedDescription) } }
    func startRouting() async { await performServiceCommand("Starting Caddy…") { client in _ = try await client.routingStart() } }
    func stopRouting() async { await performServiceCommand("Stopping Caddy…") { client in _ = try await client.routingStop() } }

    func installPHP(_ version: String) async {
        await performPHPCommand(version, kind: .install) { _ = try await $0.phpInstall(version) }
    }

    func updatePHP(_ version: String, replacing source: String? = nil) async {
        if isSettingsFixture, settingsFixtureMode?.hasPrefix("php-update") == true {
            await performPHPUpdateFixture(version, replacing: source)
            return
        }

        phpUpdateOutcome = nil
        var updateResult: PHPUpdateResult?
        await performPHPCommand(version, kind: .update) { updateResult = try await $0.phpUpdate(version, sourceVersion: source) }
        guard let updateResult else { return }
        phpUpdateOutcome = updateResult

        phpSelectionRequest = updateResult.version

        if let failure = updateResult.convergenceError {
            phpError = "PHP \(updateResult.version) installed, but some work did not finish: \(failure)"
            phpCompletionMessage = nil
        } else if let replaced = updateResult.replacedVersion {
            phpCompletionMessage = "PHP \(updateResult.version) is installed and ready. PHP \(replaced) was removed; its saved settings are kept and return if you reinstall it."
        } else {
            phpCompletionMessage = "PHP \(updateResult.version) is installed and ready."
        }
    }

    private func performPHPUpdateFixture(_ version: String, replacing source: String?) async {
        guard !phpRequestInFlight else { return }
        phpError = nil
        phpRequestInFlight = true
        phpRequestTarget = version
        for bytes in [Int64(180_000), 760_000, 1_250_000] {
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: .downloading, bytesTransferred: bytes, totalBytes: 2_500_000, artifactName: "FPM", artifactIndex: 2, artifactCount: 2)
            try? await Task.sleep(for: .milliseconds(650))
        }
        for phase in [PHPOperationPhase.verifying, .installing] {
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: phase)
            try? await Task.sleep(for: .milliseconds(700))
        }
        if settingsFixtureMode == "php-update-failed" {
            let message = "Fixture update failed while verifying PHP \(version). The existing package and settings remain unchanged. Retry the update when the catalog or network is available."
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: .failed, message: message)
            phpError = message
        } else if let catalog = phpCatalog,
                  let target = PHPVersion(version), target.isStable,
                  catalog.availableVersions.contains(version),
                  let sourceVersion = source ?? phpInstallableUpdates.first(where: { $0.to == version })?.from.version,
                  let old = catalog.installedVersions.first(where: { $0.version == sourceVersion }),
                  let installed = PHPVersion(old.version), installed.isStable,
                  installed.family == target.family, installed < target {
            let wasRunning = old.running == true || catalog.runningVersions.contains(old.version)
            let upgraded = PHPRuntimeVersion(version: version, running: wasRunning, isDefault: old.isDefault, updateAvailable: false, latestVersion: version, usedByProjectCount: old.usedByProjectCount, explicitProjectCount: old.explicitProjectCount, inheritedProjectCount: old.inheritedProjectCount)
            let versions = catalog.installedVersions.filter { $0.version != old.version } + [upgraded]
            let runningVersions = catalog.runningVersions.filter { $0 != old.version } + (wasRunning ? [version] : [])
            phpCatalog = PHPRuntimeCatalog(availableVersions: catalog.availableVersions.filter { $0 != version }, installedVersions: versions, defaultVersion: old.isDefault ? version : catalog.defaultVersion, runningVersions: runningVersions, availableVersionsKnown: catalog.availableVersionsKnown, catalogCheckedAt: catalog.catalogCheckedAt)
            if let configuration = phpConfiguration {
                let replacedConfiguration = configuration.versions.first { $0.version == old.version }
                let settings = replacedConfiguration?.settings ?? configuration.defaultSettings
                let inheritsDefault = replacedConfiguration?.inheritsDefault ?? true
                let runtimeConfiguration = PHPVersionConfiguration(
                    version: version,
                    settings: settings,
                    inheritsDefault: inheritsDefault,
                    cliIniPath: "/fixture/php/\(version)/cli.ini",
                    fpmIniPath: "/fixture/php/\(version)/fpm.ini",
                    fpmConfigurationPath: "/fixture/php/\(version)/php-fpm.conf",
                    fpmRunning: wasRunning,
                    xdebugAvailable: replacedConfiguration?.xdebugAvailable ?? false,
                    xdebugEnabled: replacedConfiguration?.xdebugEnabled ?? false
                )
                let remainingConfigurations = configuration.versions.filter { $0.version != old.version && $0.version != version }
                phpConfiguration = PHPConfigurationResult(
                    defaultSettings: configuration.defaultSettings,
                    versions: remainingConfigurations + [runtimeConfiguration],
                    directory: configuration.directory,
                    affectedVersions: configuration.affectedVersions
                )
            }
            phpSelectionRequest = version
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: .ready)
        } else {
            let message = "Fixture update could not find the installed PHP runtime being updated."
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: .failed, message: message)
            phpError = message
        }
        phpRequestInFlight = false
        phpRequestTarget = nil
    }

    func retryPHPUpdateConvergence(_ version: String) async {
        var updateResult: PHPUpdateResult?
        await performPHPCommand(version, kind: .update) { updateResult = try await $0.phpUpdate(version) }
        guard let updateResult else { return }
        phpUpdateOutcome = updateResult
        if let failure = updateResult.convergenceError {
            phpError = "PHP \(version) is installed, but some work did not finish: \(failure)"
        } else {
            phpError = nil
            phpCompletionMessage = "PHP \(version) is installed and fully converged."
        }
    }

    func checkPHPUpdates() async {
        guard !isSettingsFixture, !phpCatalogCheckPending else {
            if isSettingsFixture { phpCatalogCheckError = "Update checks are disabled in isolated Settings fixtures." }
            return
        }
        phpCatalogCheckPending = true
        phpCatalogCheckError = nil
        defer { phpCatalogCheckPending = false }
        do {
            let checkClient = makeCoreClient()
            try await checkClient.connect()
            defer { Task { await checkClient.disconnect() } }
            do {
                phpCatalog = try await checkClient.checkPHPUpdates()
                lastAutomaticPHPCheckRequestAt = phpCatalog?.catalogCheckedAt
                phpCatalogCheckError = nil
            } catch {
                phpCatalogCheckError = phpErrorMessage(error)
                if let snapshot = try? await checkClient.phpCatalogSnapshot() { phpCatalog = snapshot }
            }
        } catch {
            phpCatalogCheckError = phpErrorMessage(error)
        }
    }

    func removePHP(_ version: String) async {
        await performPHPCommand(version, kind: .remove) { _ = try await $0.phpRemove(version) }
    }

    func startPHPRuntime(_ version: String) async {
        await performPHPCommand(version, kind: .start) { _ = try await $0.phpStart(version) }
    }

    func stopPHPRuntime(_ version: String) async {
        await performPHPCommand(version, kind: .stop) { _ = try await $0.phpStop(version) }
    }

    func retryPHPProjectReconciliation(_ projectName: String) async {
        guard !phpRequestInFlight, !phpConfigurationSaving else { return }
        phpRequestInFlight = true
        phpRequestTarget = "project:\(projectName)"
        defer {
            phpRequestInFlight = false
            if phpRequestTarget == "project:\(projectName)" { phpRequestTarget = nil }
        }
        let retryClient = makeCoreClient()
        do {
            try await retryClient.connect()
            let execution = try await retryClient.projectActivate(selector: projectName, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
            await retryClient.disconnect()
            if execution.state == .succeeded || execution.state == .partial {
                let verificationClient = makeCoreClient()
                let report: ProjectEnvironmentReport
                do {
                    try await verificationClient.connect()
                    report = try await verificationClient.projectInspect(selector: projectName, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
                    await verificationClient.disconnect()
                } catch {
                    await verificationClient.disconnect()
                    throw error
                }
                guard report.routeTargets.allSatisfy({ $0.disposition == .satisfied }) else {
                    throw NSError(domain: "Vaelen", code: 1, userInfo: [NSLocalizedDescriptionKey: "Project routing has not yet passed authoritative verification."])
                }
                phpDefaultProjectIssues.removeAll { $0.projectName == projectName }
                projectReportErrors[projectName] = nil
            } else {
                let explanation = execution.operations.compactMap(\.message).joined(separator: "; ")
                if let index = phpDefaultProjectIssues.firstIndex(where: { $0.projectName == projectName }) {
                    phpDefaultProjectIssues[index] = PHPDefaultProjectIssue(projectName: projectName, message: explanation.isEmpty ? "The project still needs attention." : explanation)
                }
            }
            await refreshAuthoritativeServiceState()
        } catch {
            await retryClient.disconnect()
            if let index = phpDefaultProjectIssues.firstIndex(where: { $0.projectName == projectName }) {
                phpDefaultProjectIssues[index] = PHPDefaultProjectIssue(projectName: projectName, message: phpErrorMessage(error))
            }
        }
    }

    func setDefaultPHP(_ version: String) async {
        if isSettingsFixture, let catalog = phpCatalog, catalog.installedVersions.contains(where: { $0.version == version }) {
            let versions = catalog.installedVersions.map { runtime in
                PHPRuntimeVersion(version: runtime.version, series: runtime.series, running: runtime.running, isDefault: runtime.version == version, updateAvailable: runtime.updateAvailable, latestVersion: runtime.latestVersion, usedByProjectCount: runtime.usedByProjectCount)
            }
            phpCatalog = PHPRuntimeCatalog(availableVersions: catalog.availableVersions, installedVersions: versions, defaultVersion: version, runningVersions: catalog.runningVersions, availableVersionsKnown: catalog.availableVersionsKnown)
            return
        }
        phpDefaultProjectIssues = []
        phpDefaultRoutingIssues = []
        await performPHPCommand(version, kind: .defaultSelection) { [weak self] client in
            let response = try await client.phpDefaultSelect(version)
            self?.phpDefaultProjectIssues = response.projectIssues
            self?.phpDefaultRoutingIssues = response.routingIssues
        }
    }

    func refreshPHPConfiguration() async {
        guard !isSettingsFixture, !phpRequestInFlight else { return }
        guard let client else {
            if case .connecting = state {
                phpConfigurationReadPending = true
                phpConfigurationError = nil
            } else {
                phpConfigurationReadPending = false
                phpConfigurationError = "Vaelen Core is not connected."
            }
            return
        }
        await phpSettings.refresh { try await client.phpConfiguration() }
    }

    func savePHPConfiguration(version: String?, settings: PHPSettingsValues?) async {
        if isSettingsFixture {
            phpConfigurationSaving = true
            defer { phpConfigurationSaving = false }
            if settingsFixtureMode == "php-settings-error" {
                phpConfigurationError = "Fixture: could not save PHP configuration."
                return
            }
            guard let current = phpConfiguration else { phpConfigurationError = "Fixture: configuration unavailable."; return }
            if let version {
                let values = settings ?? current.defaultSettings
                let versions = current.versions.map { item in
                    item.version == version ? PHPVersionConfiguration(version: item.version, settings: values, inheritsDefault: settings == nil, cliIniPath: item.cliIniPath, fpmIniPath: item.fpmIniPath, fpmConfigurationPath: item.fpmConfigurationPath, fpmRunning: item.fpmRunning, xdebugAvailable: item.xdebugAvailable, xdebugEnabled: item.xdebugEnabled) : item
                }
                phpConfiguration = PHPConfigurationResult(defaultSettings: current.defaultSettings, versions: versions, directory: current.directory)
            } else if let settings {
                let versions = current.versions.map { item in
                    item.inheritsDefault ? PHPVersionConfiguration(version: item.version, settings: settings, inheritsDefault: true, cliIniPath: item.cliIniPath, fpmIniPath: item.fpmIniPath, fpmConfigurationPath: item.fpmConfigurationPath, fpmRunning: item.fpmRunning, xdebugAvailable: item.xdebugAvailable, xdebugEnabled: item.xdebugEnabled) : item
                }
                phpConfiguration = PHPConfigurationResult(defaultSettings: settings, versions: versions, directory: current.directory)
            }
            phpConfigurationError = nil
            return
        }
        guard !phpConfigurationSaving, !phpRequestInFlight else { return }
        let context = PHPSettingsContext(version: version)
        phpConfigurationSaving = true
        defer { phpConfigurationSaving = false }
        await phpSettings.save(context: context, settings: settings) {
            guard let client = self.client else { throw CoreClientError.coreUnavailable }
            return try await client.updatePHPConfiguration(version: version, settings: settings)
        }
        await refreshPHPConfiguration()
        await refreshAuthoritativeServiceState()
    }

    func setPHPXdebug(version: String, enabled: Bool) async {
        if isSettingsFixture {
            guard let current = phpConfiguration else { return }
            let versions = current.versions.map { item in
                item.version == version
                    ? PHPVersionConfiguration(version: item.version, settings: item.settings, inheritsDefault: item.inheritsDefault, cliIniPath: item.cliIniPath, fpmIniPath: item.fpmIniPath, fpmConfigurationPath: item.fpmConfigurationPath, fpmRunning: item.fpmRunning, xdebugAvailable: item.xdebugAvailable || enabled, xdebugEnabled: enabled)
                    : item
            }
            phpConfiguration = PHPConfigurationResult(defaultSettings: current.defaultSettings, versions: versions, directory: current.directory)
            return
        }
        await performPHPCommand(version, kind: .xdebugUpdate) { client in
            _ = try await client.updatePHPXdebug(version: version, enabled: enabled)
        }
        await refreshPHPConfiguration()
    }

    func openPHPConfigurationFiles(version: String? = nil) async {
        guard !isSettingsFixture else { return }
        do {
            guard let configuration = phpConfiguration else { throw CoreClientError.invalidResponse }
            let url: URL
            if let version {
                guard let item = configuration.versions.first(where: { $0.version == version }) else { throw CoreClientError.invalidResponse }
                url = URL(fileURLWithPath: item.fpmIniPath).deletingLastPathComponent()
            } else { url = URL(fileURLWithPath: configuration.directory, isDirectory: true) }
            guard NSWorkspace.shared.open(url) else { throw CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: url.path]) }
            phpConfigurationError = nil
        } catch { phpConfigurationError = "Could not open Vaelen PHP configuration files: \(error.localizedDescription)" }
    }

    func phpOperationIs(for version: String) -> Bool {
        phpRequestInFlight && phpOperation?.targetVersion == version
    }

    func serviceOperationIs(for title: String) -> Bool {
        guard let operation = serviceOperation else { return false }
        return operation.localizedCaseInsensitiveContains(title)
    }

    func openProjectFolder(_ project: ProjectWire) {
        guard canOpenProjectFolder(project) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: project.path, isDirectory: true))
    }

    func openProjectTerminal(_ project: ProjectWire) {
        guard canOpenProjectFolder(project) else {
            serviceError = "Project folder is unavailable at \(project.path)."
            return
        }
        do {
            try TerminalCommandLauncher.openShell(workingDirectory: URL(fileURLWithPath: project.path, isDirectory: true))
            serviceError = nil
        } catch {
            serviceError = "Could not open Terminal at the project root: \(error.localizedDescription)"
        }
    }

    func openProjectInEditor(_ project: ProjectWire) {
        guard canOpenProjectFolder(project) else {
            serviceError = "Project folder is unavailable at \(project.path)."
            return
        }
        do {
            guard let preference = try EditorPreferenceStore().load() else {
                serviceError = "No editor is configured. Choose an installed editor in Vaelen Settings → General."
                return
            }
            let appURL = URL(fileURLWithPath: preference.applicationPath, isDirectory: true).standardizedFileURL
            guard FileManager.default.fileExists(atPath: appURL.path),
                  Bundle(url: appURL)?.bundleIdentifier == preference.bundleIdentifier else {
                serviceError = "Configured editor is unavailable. Choose it again in Vaelen Settings → General."
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([URL(fileURLWithPath: project.path, isDirectory: true)], withApplicationAt: appURL, configuration: configuration) { [weak self] _, error in
                if let error { Task { @MainActor in self?.serviceError = "Could not open project in editor: \(error.localizedDescription)" } }
            }
        } catch {
            serviceError = "Could not read the editor preference: \(error.localizedDescription)"
        }
    }

    func openProjectTinker(_ project: ProjectWire) {
        guard canOpenProjectFolder(project), FileManager.default.fileExists(atPath: project.path + "/artisan") else {
            serviceError = "Laravel Artisan is unavailable in \(project.path)."
            return
        }
        Task {
            let client = makeCoreClient()
            do {
                try await client.connect()
                let php = try await client.resolvePHPExecutable(workingDirectory: project.path)
                await client.disconnect()
                var command = [php.cliPath]
                if let cliIniPath = php.cliIniPath { command += ["-c", cliIniPath] }
                command += ["artisan", "tinker"]
                try TerminalCommandLauncher.open(command: command, workingDirectory: URL(fileURLWithPath: project.path, isDirectory: true))
            } catch {
                await client.disconnect()
                serviceError = "Could not open Tinker for \(project.name): \(error.localizedDescription)"
            }
        }
    }

    func projectEnvironmentFile(for project: ProjectWire) -> ProjectEnvironmentFileSnapshot? {
        projectEnvironmentFiles[project.path]
    }

    func loadProjectEnvironmentFile(_ project: ProjectWire) async -> Bool {
        guard !isSettingsFixture,
              project.registration == ProjectRegistrationKind.linked.rawValue,
              project.availability == PathAvailability.available.rawValue else { return false }
        projectEnvironmentFileInFlight.insert(project.path)
        projectEnvironmentFileErrors.removeValue(forKey: project.path)
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectEnvironmentFile(.init(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path))
            await client.disconnect()
            projectEnvironmentFiles[project.path] = result.fileSnapshot
            projectEnvironmentFileInFlight.remove(project.path)
            return true
        } catch {
            await client.disconnect()
            projectEnvironmentFileErrors[project.path] = error.localizedDescription
            projectEnvironmentFileInFlight.remove(project.path)
            return false
        }
    }

    func saveProjectEnvironmentFile(_ project: ProjectWire, contents: String, expectedRevision: String) async -> Bool {
        guard !isSettingsFixture,
              project.registration == ProjectRegistrationKind.linked.rawValue,
              project.availability == PathAvailability.available.rawValue,
              !projectEnvironmentFileInFlight.contains(project.path) else { return false }
        projectEnvironmentFileInFlight.insert(project.path)
        projectEnvironmentFileErrors.removeValue(forKey: project.path)
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectEnvironmentFile(.init(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, fileAction: .save, contents: contents, confirmed: true, expectedRevision: expectedRevision))
            await client.disconnect()
            projectEnvironmentFiles[project.path] = result.fileSnapshot
            projectEnvironmentFileInFlight.remove(project.path)
            return true
        } catch {
            await client.disconnect()
            projectEnvironmentFileErrors[project.path] = error.localizedDescription
            projectEnvironmentFileInFlight.remove(project.path)
            return false
        }
    }

    func refreshProjectSiteError(_ project: ProjectWire, hosts: Set<String>) {
        guard !projectSiteErrorInFlight.contains(project.path) else { return }
        projectSiteErrorInFlight.insert(project.path)
        projectSiteErrorMessages.removeValue(forKey: project.path)
        Task { @MainActor in
            defer { projectSiteErrorInFlight.remove(project.path) }
            do {
                let tail = try await CoreManagedLogsClient().tail(id: "caddy", lines: 200)
                let errors = ProjectSiteErrorParser.parse(tail.text, matchingHosts: hosts)
                projectSiteErrors[project.path] = errors.last
            } catch {
                projectSiteErrorMessages[project.path] = error.localizedDescription
            }
        }
    }

    func canOpenProjectFolder(_ project: ProjectWire) -> Bool {
        var isDirectory: ObjCBool = false
        return project.availability == PathAvailability.available.rawValue
            && FileManager.default.fileExists(atPath: project.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    func projectSiteURL(_ report: ProjectEnvironmentReport) -> URL? {
        report.usableSiteURL
    }

    func openProjectSite(_ report: ProjectEnvironmentReport) {
        guard let url = projectSiteURL(report) else { return }
        NSWorkspace.shared.open(url)
    }

    func startCloudflareTunnel(project: ProjectWire, route: RouteIntent, allowedEmails: [String]) async {
        if isSettingsFixture {
            if settingsFixtureMode == "project-sharing" {
                let scheme = route.route.tls == .local ? "https" : "http"
                cloudflareTunnelStatus = CloudflareTunnelStatus(state: .running, projectPath: project.path, originURL: "\(scheme)://\(route.route.hostname)", publicURL: "https://fixture.trycloudflare.com", allowedEmails: allowedEmails, pid: 4242, logPath: "/fixture/cloudflare-tunnel.log")
                cloudflareTunnelError = nil
            } else {
                cloudflareTunnelError = "Cloudflare sharing is simulated in this fixture."
            }
            return
        }
        guard !cloudflareTunnelInFlight, let client else {
            return
        }
        cloudflareTunnelInFlight = true
        cloudflareTunnelError = nil
        let scheme = route.route.tls == .local ? "https" : "http"
        cloudflareTunnelStatus = CloudflareTunnelStatus(state: .starting, projectPath: project.path, originURL: "\(scheme)://\(route.route.hostname)", publicURL: nil, allowedEmails: allowedEmails, pid: nil, logPath: "")
        defer { cloudflareTunnelInFlight = false }
        do { cloudflareTunnelStatus = try await client.cloudflareTunnelStart(projectPath: project.path, routeID: route.route.id, allowedEmails: allowedEmails) }
        catch {
            cloudflareTunnelStatus = try? await client.cloudflareTunnelStatus()
            cloudflareTunnelError = error.localizedDescription
        }
    }

    func stopCloudflareTunnel() async {
        if isSettingsFixture {
            cloudflareTunnelStatus = nil
            return
        }
        guard !cloudflareTunnelInFlight, let client else {
            return
        }
        cloudflareTunnelInFlight = true
        cloudflareTunnelError = nil
        defer { cloudflareTunnelInFlight = false }
        do { cloudflareTunnelStatus = try await client.cloudflareTunnelStop() }
        catch { cloudflareTunnelError = error.localizedDescription }
    }

    func refreshCloudflareTunnelStatus() async {
        guard !isSettingsFixture, !cloudflareTunnelInFlight, let client else { return }
        do {
            cloudflareTunnelStatus = try await client.cloudflareTunnelStatus()
            cloudflareTunnelError = nil
        } catch {
            cloudflareTunnelError = error.localizedDescription
        }
    }

    func copyCloudflareTunnelURL() {
        guard let value = cloudflareTunnelStatus?.publicURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    func openProjectRoute(_ route: RouteIntent) {
        guard let url = projectRouteURL(route) else { return }
        NSWorkspace.shared.open(url)
    }

    private func projectRouteURL(_ route: RouteIntent) -> URL? {
        let scheme = route.route.tls == .local ? "https" : "http"
        return URL(string: "\(scheme)://\(route.route.hostname)")
    }

    func copyProjectRouteURL(_ route: RouteIntent) {
        guard let url = projectRouteURL(route) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    func localProxyRoute(_ proxy: LocalProxyWire) -> RouteIntent? {
        configuredRoutes?.first { $0.route.id.description == proxy.routeID }
    }

    func addLocalProxy(hostname: String, upstreamURL: String) async {
        do {
            guard let client else { throw CoreClientError.coreUnavailable }
            _ = try await client.localProxyAdd(hostname: hostname, upstreamURL: upstreamURL)
            await refresh()
        } catch {
            localProxiesError = error.localizedDescription
        }
    }

    func removeLocalProxy(hostname: String) async {
        do {
            guard let client else { throw CoreClientError.coreUnavailable }
            _ = try await client.localProxyRemove(hostname: hostname)
            await refresh()
        } catch {
            localProxiesError = error.localizedDescription
        }
    }

    func tablePlusAction(_ report: ProjectEnvironmentReport) -> ProjectDatabaseViewerAction {
        ProjectDatabaseViewerAction.tablePlus(report: report, tablePlusInstalled: isTablePlusInstalled)
    }

    var isTablePlusInstalled: Bool { tablePlusApplicationURL != nil }

    func openMySQLInTablePlus(_ mysql: MySQLStatus) {
        guard let applicationURL = tablePlusApplicationURL,
              let url = MySQLDatabaseViewerAction.tablePlus(mysql: mysql, tablePlusInstalled: true).url else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        Task { try? await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration) }
    }

    func openProjectDatabaseInTablePlus(_ report: ProjectEnvironmentReport) {
        let action = tablePlusAction(report)
        guard let url = action.url, let applicationURL = tablePlusApplicationURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        Task { try? await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration) }
    }

    private var tablePlusApplicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tinyapp.TablePlus")
    }

    func databaseClientUnavailableReason(for driver: ProjectDatabaseDriver?) -> String? {
        ProjectDatabaseClientPolicy.unavailableReason(for: driver, installed: installedDatabaseClients)
    }

    private func databaseClientApplicationURL(for driver: ProjectDatabaseDriver) -> URL? {
        switch ProjectDatabaseClientPolicy.preferredClient(for: driver, installed: installedDatabaseClients) {
        case .tablePlus: tablePlusApplicationURL
        case .sequelAce: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.sequel-ace.sequel-ace")
        case nil: nil
        }
    }

    private var installedDatabaseClients: Set<ProjectDatabaseClient> {
        var clients = Set<ProjectDatabaseClient>()
        if tablePlusApplicationURL != nil { clients.insert(.tablePlus) }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.sequel-ace.sequel-ace") != nil { clients.insert(.sequelAce) }
        return clients
    }

    func projectDatabaseResult(for project: ProjectWire) -> ProjectDatabaseResult? { projectDatabaseResults[project.path] }

    func loadProjectDatabase(_ project: ProjectWire, action: ProjectDatabaseAction = .inspect, databaseName: String? = nil, confirmed: Bool = false, expectedRevision: String? = nil) async {
        guard !isSettingsFixture,
              project.registration == ProjectRegistrationKind.linked.rawValue,
              project.availability == PathAvailability.available.rawValue else { return }
        projectDatabaseInFlight.insert(project.path)
        projectDatabaseErrors.removeValue(forKey: project.path)
        if let previous = projectDatabaseResults[project.path] {
            projectDatabaseResults[project.path] = ProjectDatabaseResult(snapshot: previous.snapshot)
        }
        let client = makeCoreClient()
        do {
            try await client.connect()
            var result = try await client.projectDatabase(ProjectDatabaseRequest(
                selector: project.id?.uuidString ?? project.path,
                workingDirectory: project.path,
                action: action,
                databaseName: databaseName,
                confirmed: confirmed,
                expectedRevision: expectedRevision
            ))
            if action == .switchDatabase {
                result = try await client.projectDatabase(ProjectDatabaseRequest(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, action: .inspect))
            }
            await client.disconnect()
            projectDatabaseResults[project.path] = result
        } catch {
            await client.disconnect()
            projectDatabaseErrors[project.path] = error.localizedDescription
        }
        projectDatabaseInFlight.remove(project.path)
    }

    func copyProjectDatabaseConnection(_ project: ProjectWire) async {
        await loadProjectDatabase(project, action: .copyConnection)
        guard let value = projectDatabaseResults[project.path]?.connectionURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        if let snapshot = projectDatabaseResults[project.path]?.snapshot {
            projectDatabaseResults[project.path] = ProjectDatabaseResult(snapshot: snapshot, message: "Connection URL copied.")
        }
    }

    func openProjectDatabase(_ project: ProjectWire) async {
        await loadProjectDatabase(project, action: .copyConnection)
        guard let result = projectDatabaseResults[project.path],
              let driver = result.snapshot.environment.driver,
              let value = result.connectionURL,
              let url = URL(string: value) else { return }
        guard let applicationURL = databaseClientApplicationURL(for: driver) else {
            projectDatabaseErrors[project.path] = databaseClientUnavailableReason(for: driver)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            try await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration)
        } catch {
            projectDatabaseErrors[project.path] = error.localizedDescription
            return
        }
        if let snapshot = projectDatabaseResults[project.path]?.snapshot {
            projectDatabaseResults[project.path] = ProjectDatabaseResult(snapshot: snapshot, message: "Opened in database client.")
        }
    }

    func revealMySQLDataFiles(_ mysql: MySQLStatus) {
        guard FileManager.default.fileExists(atPath: mysql.datadir) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: mysql.datadir, isDirectory: true)])
    }

    func revealMySQLBinaries(_ mysql: MySQLStatus) {
        guard FileManager.default.fileExists(atPath: mysql.executablePath) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: mysql.executablePath)])
    }

    func copyProjectPath(_ project: ProjectWire) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(project.path, forType: .string)
    }

    var projects: [ProjectWire] {
        guard case .running(_, let projects, _, _, _, _, _, _, _) = state else { return [] }
        return projects
    }

    func parkFolder(at path: String) async {
        guard beginRelationshipMutation("Adding workspace folder…") else { return }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            _ = try await commandClient.park(path: path, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
            try await reconcileProjectRelationships(using: commandClient)
            await commandClient.disconnect()
            finishRelationshipMutation()
            Task { await refresh() }
        } catch {
            await commandClient.disconnect()
            finishRelationshipMutation(error: error)
        }
    }

    func removeParkedFolder(_ folder: ParkedPathWire) async {
        guard beginRelationshipMutation("Removing workspace folder…") else { return }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            try await commandClient.unpark(path: folder.path, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
            try await reconcileProjectRelationships(using: commandClient)
            await commandClient.disconnect()
            finishRelationshipMutation()
            Task { await refresh() }
        } catch {
            await commandClient.disconnect()
            finishRelationshipMutation(error: error)
        }
    }

    func linkProject(at path: String) async {
        guard beginRelationshipMutation("Linking project…") else { return }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            _ = try await commandClient.link(path: path, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path, name: nil)
            try await reconcileProjectRelationships(using: commandClient)
            await commandClient.disconnect()
            finishRelationshipMutation()
            Task { await refresh(); await refreshNodeSelections() }
        } catch {
            await commandClient.disconnect()
            finishRelationshipMutation(error: error)
        }
    }

    func beginLaravelProjectCreation() -> Bool {
        guard !isQuitting, !laravelProjectCreationInFlight, beginRelationshipMutation("Creating Laravel project…") else { return false }
        laravelProjectCreationInFlight = true
        return true
    }

    func linkLaravelProject(at path: String) async -> Bool {
        guard laravelProjectCreationInFlight, relationshipMutationInFlight else { return false }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            _ = try await commandClient.link(path: path, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path, name: nil)
            try await reconcileProjectRelationships(using: commandClient)
            await commandClient.disconnect()
            finishLaravelProjectCreation()
            Task { await refresh(); await refreshNodeSelections() }
            return true
        } catch {
            await commandClient.disconnect()
            finishLaravelProjectCreation(error: error)
            return false
        }
    }

    func finishLaravelProjectCreation(error: Error? = nil) {
        laravelProjectCreationInFlight = false
        finishRelationshipMutation(error: error)
    }

    func resolvePHPForNewProject(in directory: String) async throws -> PHPResolveResult {
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            let result = try await commandClient.resolvePHPExecutable(workingDirectory: directory)
            await commandClient.disconnect()
            return result
        } catch {
            await commandClient.disconnect()
            throw error
        }
    }

    func unlinkProject(_ project: ProjectWire) async {
        guard beginRelationshipMutation("Unlinking project…") else { return }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            try await commandClient.unlink(path: project.path, name: nil, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path)
            try await reconcileProjectRelationships(using: commandClient)
            await commandClient.disconnect()
            finishRelationshipMutation()
            Task { await refresh(); await refreshNodeSelections() }
        } catch {
            await commandClient.disconnect()
            finishRelationshipMutation(error: error)
        }
    }

    func setProjectPHP(_ project: ProjectWire, version: String?, useDefault: Bool = false) async {
        guard let client, beginRelationshipMutation("Updating PHP for \(project.name)…") else { return }
        do {
            _ = try await client.setProjectPHP(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, version: version, useDefault: useDefault)
            await refresh(whileRelationshipMutationInFlight: true)
            finishRelationshipMutation()
        } catch { finishRelationshipMutation(error: error) }
    }

    func refreshNodeSelections() async {
        guard !isSettingsFixture, !relationshipMutationInFlight, !nodeSelectionRefreshInFlight else { return }
        nodeSelectionRefreshInFlight = true
        defer { nodeSelectionRefreshInFlight = false }
        nodeSnapshotGeneration += 1
        let generation = nodeSnapshotGeneration
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            let snapshot = try await commandClient.nodeCommand(NodeCommandRequest(action: .list, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path))
            if generation == nodeSnapshotGeneration, !relationshipMutationInFlight {
                nodeSnapshot = snapshot
                nodeError = nil
            }
            await commandClient.disconnect()
        } catch {
            await commandClient.disconnect()
            if generation == nodeSnapshotGeneration, !relationshipMutationInFlight {
                nodeError = error.localizedDescription
            }
        }
    }

    func setProjectNode(_ project: ProjectWire, version: NodeVersion?) async {
        guard !isSettingsFixture else {
            nodeError = "Node operations are disabled in isolated Settings fixtures."
            return
        }
        let operation = version.map { "Selecting Node \($0) for \(project.name)…" } ?? "Using invocation PATH for \(project.name)…"
        guard beginRelationshipMutation(operation) else { return }
        nodeSnapshotGeneration += 1
        nodeError = nil
        let commandClient = makeCoreClient()
        let selector = project.id?.uuidString ?? project.path
        do {
            try await commandClient.connect()
            if let version, !(nodeSnapshot?.installedPackages.contains(where: { $0.version == version }) ?? false) {
                nodeSnapshot = try await commandClient.nodeCommand(NodeCommandRequest(action: .install, version: version, workingDirectory: project.path))
            }
            let action: NodeCommandAction = version == nil ? .useDefault : .isolate
            nodeSnapshot = try await commandClient.nodeCommand(NodeCommandRequest(action: action, version: version, selector: selector, workingDirectory: project.path))
            await commandClient.disconnect()
            finishRelationshipMutation()
            nodeError = nil
        } catch {
            let message = error.localizedDescription
            if let snapshot = try? await commandClient.nodeCommand(NodeCommandRequest(action: .list, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path)) {
                nodeSnapshot = snapshot
            }
            await commandClient.disconnect()
            nodeError = message
            finishRelationshipMutation(error: error)
        }
    }

    func startMonitoring() {
        guard !isSettingsFixture else { return }
        guard monitorTask == nil else { return }
        monitorTask = Task { [weak self] in await self?.monitor() }
    }

    func setProjectSettingsVisible(_ visible: Bool) {
        guard !isSettingsFixture else { return }
        guard projectSettingsVisible != visible else { return }
        projectSettingsVisible = visible
        if visible {
            Task {
                await refreshProjectRelationships()
                await refreshNodeSelections()
            }
        }
        else {
            relationshipSnapshotGeneration += 1
            projectRelationshipsRefreshRequested = false
        }
    }

    func refreshProjectRelationshipsIfVisible() async {
        guard projectSettingsVisible else { return }
        await refreshProjectRelationships()
        await refreshNodeSelections()
    }

    func projectDevProcess(_ command: ProjectDevProcessCommand, for project: ProjectWire) -> ProjectDevProcessSnapshot? {
        projectDevProcesses[project.path]?[command]
    }

    func projectDevProcessIsBusy(_ command: ProjectDevProcessCommand, for project: ProjectWire) -> Bool {
        projectDevProcessInFlight.contains(project.path + "\u{0}" + command.rawValue)
    }

    func hasActiveProjectDevProcesses(in projects: [ProjectWire]) -> Bool {
        projects.contains { project in
            projectDevProcesses[project.path]?.values.contains { $0.state == .running || $0.state == .failed || !$0.outputComplete } == true
        }
    }

    func refreshProjectDevProcesses(_ projects: [ProjectWire], includeStopped: Bool = false) async {
        guard !isSettingsFixture else { return }
        let client = makeCoreClient()
        do {
            try await client.connect()
            for project in projects where project.registration == ProjectRegistrationKind.linked.rawValue && project.availability == PathAvailability.available.rawValue {
                for command in ProjectDevProcessCommand.allCases {
                    let shouldInspect = includeStopped || projectDevProcesses[project.path]?[command].map { $0.state == .running || $0.state == .failed || !$0.outputComplete } == true
                    guard shouldInspect else { continue }
                    let snapshot = try await client.projectDevProcess(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, command: command, action: .inspect)
                    storeProjectDevProcess(snapshot)
                }
            }
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
    }

    func startProjectDevProcess(_ command: ProjectDevProcessCommand, for project: ProjectWire) async {
        await performProjectDevProcess(command, action: .start, for: project)
    }

    func stopProjectDevProcess(_ command: ProjectDevProcessCommand, for project: ProjectWire) async {
        await performProjectDevProcess(command, action: .stop, for: project)
    }

    private func performProjectDevProcess(_ command: ProjectDevProcessCommand, action: ProjectDevProcessAction, for project: ProjectWire) async {
        guard !isSettingsFixture else { return }
        let canStart = project.registration == ProjectRegistrationKind.linked.rawValue && project.availability == PathAvailability.available.rawValue
        if action == .start && !canStart { return }
        if action == .stop && projectDevProcess(command, for: project)?.state != .running && projectDevProcess(command, for: project)?.state != .failed { return }
        let key = project.path + "\u{0}" + command.rawValue
        guard !projectDevProcessInFlight.contains(key) else { return }
        projectDevProcessInFlight.insert(key)
        projectDevProcessErrors.removeValue(forKey: key)
        let client = makeCoreClient()
        do {
            try await client.connect()
            let snapshot = try await client.projectDevProcess(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, command: command, action: action)
            await client.disconnect()
            storeProjectDevProcess(snapshot)
        } catch {
            await client.disconnect()
            projectDevProcessErrors[key] = error.localizedDescription
        }
        projectDevProcessInFlight.remove(key)
    }

    private func storeProjectDevProcess(_ snapshot: ProjectDevProcessSnapshot) {
        var values = projectDevProcesses[snapshot.projectPath] ?? [:]
        values[snapshot.command] = snapshot
        projectDevProcesses[snapshot.projectPath] = values
        projectDevProcessErrors.removeValue(forKey: snapshot.projectPath + "\u{0}" + snapshot.command.rawValue)
    }

    func projectLifecycleState(for project: ProjectWire) -> ProjectLifecycleState {
        projectLifecycleStates[project.path] ?? ProjectLifecycleState()
    }

    func projectAdoptionReview(for project: ProjectWire) -> ProjectAdoptionReview {
        projectAdoptionReviews[project.path] ?? ProjectAdoptionReview()
    }

    func reviewProjectAdoption(_ project: ProjectWire) async {
        guard !isSettingsFixture,
              projectReports.first(where: { $0.identity.path == project.path })?.desired.file == .absent,
              beginRelationshipMutation("Reviewing project adoption…") else { return }
        var review = ProjectAdoptionReview(isLoading: true)
        projectAdoptionReviews[project.path] = review
        let client = makeCoreClient()
        do {
            try await client.connect()
            let selector = project.id?.uuidString ?? project.path
            let current = try await client.projectStatus(selector: selector, workingDirectory: project.path)
            guard current.desired.file == .absent else {
                await client.disconnect()
                review.error = "The project declaration changed. Refresh project details before reviewing adoption."
                review.isLoading = false
                projectAdoptionReviews[project.path] = review
                finishRelationshipMutation()
                return
            }
            review.preview = try await client.projectAdoptionPreview(selector: selector, workingDirectory: project.path)
            review.inventory = try await client.serviceInstances()
            for entry in review.inventory?.entries ?? [] where entry.eligibleForProjectBinding == true {
                if let assessedHealth = entry.assessedHealth, (entry.instance.kind == .mysql || entry.instance.kind == .mailpit) {
                    review.instanceHealth["\(entry.instance.kind.rawValue):\(entry.instance.name.value)"] = assessedHealth
                    continue
                }
                do {
                    let status = try await client.serviceInstanceLifecycle(ServiceInstanceLifecycleRequest(kind: entry.instance.kind, action: .status, name: entry.instance.name.value))
                    review.instanceHealth["\(entry.instance.kind.rawValue):\(entry.instance.name.value)"] = status.health
                } catch {
                    review.instanceHealth["\(entry.instance.kind.rawValue):\(entry.instance.name.value)"] = "unavailable · \(error.localizedDescription)"
                }
            }
            await client.disconnect()
            review.isLoading = false
            projectAdoptionReviews[project.path] = review
            finishRelationshipMutation()
        } catch {
            await client.disconnect()
            review.error = error.localizedDescription
            review.isLoading = false
            projectAdoptionReviews[project.path] = review
            finishRelationshipMutation(error: error)
        }
    }

    func applyProjectAdoption(_ project: ProjectWire, spec: ProjectEnvironmentSpec, routeIDs: [RouteID], createRoute: Bool, webChoiceConfirmed: Bool) async {
        guard !isSettingsFixture,
              !projectAdoptionReview(for: project).confirmationConsumed,
              let reviewed = projectAdoptionReview(for: project).preview,
              beginRelationshipMutation("Applying reviewed project adoption…") else { return }
        var review = projectAdoptionReview(for: project)
        review.isApplying = true
        review.confirmationConsumed = true
        review.error = nil
        review.result = nil
        projectAdoptionReviews[project.path] = review
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectAdoptionApply(ProjectAdoptionApplyRequest(
                confirmation: reviewed.confirmation,
                selector: project.id?.uuidString ?? project.path,
                workingDirectory: project.path,
                spec: spec,
                selectedRouteIDs: routeIDs,
                createRoute: createRoute,
                webChoiceConfirmed: webChoiceConfirmed
            ))
            await client.disconnect()
            review = projectAdoptionReview(for: project)
            review.result = result
            review.isApplying = false
            projectAdoptionReviews[project.path] = review
            await refreshProjectLifecycleReport(project)
            finishRelationshipMutation()
        } catch {
            await client.disconnect()
            review = projectAdoptionReview(for: project)
            review.error = error.localizedDescription
            review.isApplying = false
            projectAdoptionReviews[project.path] = review
            await refreshProjectLifecycleReport(project)
            finishRelationshipMutation(error: error)
        }
    }

    func reviewProjectStart(_ project: ProjectWire) async {
        guard !isSettingsFixture,
              !projectLifecycleState(for: project).isMutating,
              !projectLifecycleState(for: project).isLoadingPlan,
              beginRelationshipMutation("Reviewing project start plan…") else { return }
        invalidateProjectReportRefreshes()
        var lifecycle = projectLifecycleState(for: project)
        lifecycle.isLoadingPlan = true
        lifecycle.plan = nil
        lifecycle.reviewedSpec = nil
        lifecycle.execution = nil
        lifecycle.error = nil
        lifecycle.refreshError = nil
        projectLifecycleStates[project.path] = lifecycle
        let client = makeCoreClient()
        do {
            try await client.connect()
            let selector = project.id?.uuidString ?? project.path
            let report = try await client.projectStatus(selector: selector, workingDirectory: project.path)
            let plan = try await client.projectPlan(selector: selector, workingDirectory: project.path)
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.plan = plan
            lifecycle.reviewedSpec = report.projectSpec
            lifecycle.isLoadingPlan = false
            projectLifecycleStates[project.path] = lifecycle
            finishRelationshipMutation()
        } catch {
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.isLoadingPlan = false
            lifecycle.error = error.localizedDescription
            projectLifecycleStates[project.path] = lifecycle
            finishRelationshipMutation(error: error)
        }
    }

    func activateProject(_ project: ProjectWire) async {
        await runProjectLifecycle(project, stopping: false)
    }

    func stopProject(_ project: ProjectWire) async {
        await runProjectLifecycle(project, stopping: true)
    }

    private func runProjectLifecycle(_ project: ProjectWire, stopping: Bool) async {
        guard !isSettingsFixture else { return }
        let selector = project.id?.uuidString ?? project.path
        var lifecycle = projectLifecycleState(for: project)
        guard !lifecycle.isMutating, !lifecycle.isLoadingPlan,
              stopping || lifecycle.plan?.state == .actionable else { return }
        guard beginRelationshipMutation(stopping ? "Releasing project service claims…" : "Activating project…") else { return }
        invalidateProjectReportRefreshes()
        lifecycle.isMutating = true
        lifecycle.stopping = stopping
        lifecycle.execution = nil
        lifecycle.error = nil
        lifecycle.refreshError = nil
        projectLifecycleStates[project.path] = lifecycle
        let client = makeCoreClient()
        do {
            try await client.connect()
            if !stopping {
                guard let reviewedPlan = lifecycle.plan else {
                    await client.disconnect()
                    lifecycle.error = "Review a start plan before confirming."
                    projectLifecycleStates[project.path] = lifecycle
                    finishRelationshipMutation()
                    lifecycle.isMutating = false
                    projectLifecycleStates[project.path] = lifecycle
                    return
                }
                let currentReport = try await client.projectStatus(selector: selector, workingDirectory: project.path)
                let currentPlan = try await client.projectPlan(selector: selector, workingDirectory: project.path)
                guard lifecycle.reviewedSpec == currentReport.projectSpec,
                      Self.sameReviewedProjectPlan(reviewedPlan, currentPlan) else {
                    await client.disconnect()
                    lifecycle = projectLifecycleState(for: project)
                    lifecycle.plan = currentPlan
                    lifecycle.reviewedSpec = currentReport.projectSpec
                    lifecycle.error = "The project plan changed since review. Review the updated plan and confirm again."
                    projectLifecycleStates[project.path] = lifecycle
                    finishRelationshipMutation()
                    lifecycle.isMutating = false
                    projectLifecycleStates[project.path] = lifecycle
                    return
                }
            }
            let execution = stopping
                ? try await client.projectDown(selector: selector, workingDirectory: project.path)
                : try await client.projectActivate(selector: selector, workingDirectory: project.path)
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.execution = execution
            projectLifecycleStates[project.path] = lifecycle
            await refreshProjectLifecycleReport(project)
        } catch {
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.error = error.localizedDescription
            projectLifecycleStates[project.path] = lifecycle
            await refreshProjectLifecycleReport(project)
        }
        lifecycle = projectLifecycleState(for: project)
        lifecycle.isMutating = false
        projectLifecycleStates[project.path] = lifecycle
        finishRelationshipMutation()
    }

    private static func sameReviewedProjectPlan(_ lhs: ProjectReconciliationPlan, _ rhs: ProjectReconciliationPlan) -> Bool {
        lhs.identity == rhs.identity && lhs.desired == rhs.desired && lhs.operations == rhs.operations && lhs.state == rhs.state
    }

    private func invalidateProjectReportRefreshes() {
        refreshGeneration += 1
        projectReportsTask?.cancel()
        projectReportsTask = nil
    }

    private func refreshProjectLifecycleReport(_ project: ProjectWire) async {
        let selector = project.id?.uuidString ?? project.path
        var lifecycle = projectLifecycleState(for: project)
        lifecycle.isRefreshing = true
        lifecycle.refreshError = nil
        projectLifecycleStates[project.path] = lifecycle
        let client = makeCoreClient()
        do {
            try await client.connect()
            let report = try await client.projectStatus(selector: selector, workingDirectory: project.path)
            let refreshedPlan = try await client.projectPlan(selector: selector, workingDirectory: project.path)
            await client.disconnect()
            projectReports.removeAll { $0.identity.path == project.path }
            projectReports.append(report)
            projectReportErrors.removeValue(forKey: project.path)
            lifecycle = projectLifecycleState(for: project)
            lifecycle.plan = refreshedPlan
            lifecycle.reviewedSpec = report.projectSpec
            lifecycle.isRefreshing = false
            lifecycle.refreshError = nil
            projectLifecycleStates[project.path] = lifecycle
        } catch {
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.isRefreshing = false
            lifecycle.refreshError = error.localizedDescription
            projectLifecycleStates[project.path] = lifecycle
        }
    }

    private func refreshProjectRelationships() async {
        guard !isSettingsFixture else { return }
        guard !relationshipMutationInFlight else { return }

        guard !refreshInFlight else { return }
        if projectRelationshipsRefreshInFlight {
            projectRelationshipsRefreshRequested = true
            return
        }
        projectRelationshipsRefreshInFlight = true
        defer {
            projectRelationshipsRefreshInFlight = false
            if projectRelationshipsRefreshRequested && projectSettingsVisible {
                projectRelationshipsRefreshRequested = false
                Task { await refreshProjectRelationships() }
            }
        }
        relationshipSnapshotGeneration += 1
        let generation = relationshipSnapshotGeneration
        let refreshClient = makeCoreClient()
        do {
            try await refreshClient.connect()
            let projects = try await refreshClient.projectList()
            let linked = try await refreshClient.linkedProjects()
            let parked = try await refreshClient.parkedPaths()
            guard generation == relationshipSnapshotGeneration, !relationshipMutationInFlight else {
                await refreshClient.disconnect()
                return
            }
            if case .running(let status, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = state {
                state = .running(status, projects, php, routing, dns, tls, ports, mysql, mailpit)
            }
            linkedProjects = linked
            parkedFolders = parked
            projectRelationshipsRefreshError = nil
            await refreshClient.disconnect()
        } catch {
            await refreshClient.disconnect()
            if generation == relationshipSnapshotGeneration {
                projectRelationshipsRefreshError = error.localizedDescription
            }
        }
    }

    private func reconcileProjectRelationships(using client: VaelenCoreClient) async throws {
        let projects = try await client.projectList()
        let linked = try await client.linkedProjects()
        let parked = try await client.parkedPaths()
        relationshipSnapshotGeneration += 1
        linkedProjects = linked
        parkedFolders = parked
        projectRelationshipsRefreshError = nil
        if case .running(let status, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = state {
            state = .running(status, projects, php, routing, dns, tls, ports, mysql, mailpit)
        }
    }

    func quitVaelen() async {
        guard !isQuitting else { return }
        if VaelenTestRuntimePaths.hasInvalidCoreRuntime() {
            isQuitting = true
            VaelenAppDelegate.shared?.terminateAfterCleanQuit()
            return
        }
        if isSettingsFixture {
            isQuitting = true
            VaelenAppDelegate.shared?.terminateAfterCleanQuit()
            return
        }

        guard !serviceOperationIsBusy, !relationshipMutationInFlight, !laravelProjectCreationInFlight else {
            serviceError = "Vaelen is finishing the current operation. Try Quit again when it completes."
            return
        }
        isQuitting = true
        NSLog("SHUTDOWN_TIMING GUI quit begin epoch=%.3f", Date().timeIntervalSince1970)
        serviceError = nil
        refreshGeneration += 1
        monitorTask?.cancel(); monitorTask = nil

        let shutdownClient = VaelenCoreClient(
            transport: UnixSocketTransport(path: CoreEndpointPaths().socketPath),
            identity: ClientIdentity(name: "Vaelen.app", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
        do {
            try await shutdownClient.connect()
            let result = try await shutdownClient.shutdown()
            if !result.completed {
                let details = result.components.filter { !$0.succeeded }.map { "\($0.component): \($0.detail)" }.joined(separator: "\n")
                NSLog("Vaelen is quitting after best-effort cleanup; remaining issues: %@", details)
            }
        } catch {
            NSLog("Vaelen Core shutdown request failed; exiting app and relying on Core parent-exit cleanup: %@", error.localizedDescription)
        }
        _ = VaelenActivitySignal.markInactive()
        await shutdownClient.disconnect()
        NSLog("SHUTDOWN_TIMING GUI termination request epoch=%.3f", Date().timeIntervalSince1970)
        VaelenAppDelegate.shared?.terminateAfterCleanQuit()
    }

    private var serviceOperationIsBusy: Bool { serviceOperation != nil }

    var startupServiceIssueMessage: String? {
        guard !startupServiceIssues.isEmpty else { return nil }
        let details = startupServiceIssues.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        return "Saved services are blocked from starting. Resolve the issue and retry Start:\n\(details)"
    }

    private func monitor() async {

        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            if isShowingRunningSnapshot { await refreshAuthoritativeServiceState() }
            else { await refresh() }
            await checkPHPUpdatesIfDue()

        }
    }

    private func checkPHPUpdatesIfDue() async {
        guard !isQuitting, !isSettingsFixture, !phpCatalogCheckPending,
              Date().timeIntervalSince(lastAutomaticPHPCheckRequestAt ?? .distantPast) >= 12 * 60 * 60 else { return }
        phpCatalogCheckPending = true
        defer { phpCatalogCheckPending = false }
        do {
            let checkClient = makeCoreClient()
            try await checkClient.connect()
            defer { Task { await checkClient.disconnect() } }
            phpCatalog = try await checkClient.phpCatalog()
            lastAutomaticPHPCheckRequestAt = Date()
            phpCatalogCheckError = phpCatalog?.catalogCheckError
        } catch {
            phpCatalogCheckError = phpErrorMessage(error)
        }
    }

    private func refreshMessage(for error: CoreClientError) -> String {
        switch error {
        case .coreUnavailable: return "Core is temporarily unavailable."
        case .protocolIncompatible(let client, let core): return "Protocol mismatch: client \(client), Core \(core)."
        case .coreIncompatible(let reason): return reason
        default: return "Core refresh failed."
        }
    }

    private var isShowingRunningSnapshot: Bool {
        if case .running = state { return true }
        return false
    }

    private func beginRelationshipMutation(_ operation: String) -> Bool {
        guard !relationshipMutationInFlight else { return false }
        relationshipError = nil
        relationshipSnapshotGeneration += 1
        relationshipOperation = operation
        relationshipMutationInFlight = true
        return true
    }

    private func beginServiceOperation(_ operation: String) -> Bool {
        guard !isSettingsFixture else {
            serviceError = "This isolated Settings fixture cannot operate Vaelen Core."
            trustError = serviceError
            return false
        }
        guard serviceOperation == nil else { return false }
        guard client != nil else {
            serviceError = "Vaelen Core is unavailable."
            trustError = serviceError
            return false
        }
        serviceError = nil
        serviceErrorService = nil
        trustError = nil
        serviceOperation = operation
        return true
    }

    private func performServiceCommand(_ operation: String, service: String? = nil, command: @MainActor (VaelenCoreClient) async throws -> Void) async {
        guard beginServiceOperation(operation) else { return }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            try await command(commandClient)
            await commandClient.disconnect()
            await refreshAuthoritativeServiceState()
            finishServiceOperation()
        } catch {
            await commandClient.disconnect()
            await refreshAuthoritativeServiceState()
            let reconciledError = service == "dns" && operation == "Starting DNS…"
                ? ServiceControlPresentation.dnsStartFailure(error.localizedDescription, authoritativeStatus: currentDNSStatus)
                : error.localizedDescription
            finishServiceOperation(error: reconciledError, service: service)
        }
    }

    private func makeCoreClient() -> VaelenCoreClient {
        VaelenCoreClient(
            transport: UnixSocketTransport(path: CoreEndpointPaths().socketPath),
            identity: ClientIdentity(name: "Vaelen.app", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
    }

    private func refreshAuthoritativeServiceState() async {
        refreshGeneration += 1
        let generation = refreshGeneration
        let reportsStarted = ContinuousClock.now

        projectReportsTask?.cancel()
        projectReportsTask = nil
        beginServiceReadinessCheck(generation: generation)
        let refreshClient = makeCoreClient()
        do {
            try await trackedServiceOperation("Core handshake") { try await refreshClient.connect() }
            let status = try await trackedServiceOperation("Core status") { try await refreshClient.status() }
            async let phpTask = trackedIndependentCoreRead("PHP") { try await $0.phpVersions() }
            async let routingTask = trackedIndependentCoreRead("routing") { try await $0.routingStatus() }
            async let dnsTask = trackedIndependentCoreRead("DNS") { try await $0.dnsStatus() }
            async let mysqlTask = trackedIndependentCoreRead("MySQL") { try await $0.mysqlStatus() }
            async let mailpitTask = trackedIndependentCoreRead("Mailpit") { try await $0.mailpitStatus() }
            async let meilisearchTask = trackedIndependentCoreRead("Meilisearch") { try await $0.meilisearchStatus() }
            async let mariaDBTask = trackedIndependentCoreRead("MariaDB") { try await $0.mariaDBStatus() }
            async let minioTask = trackedIndependentCoreRead("MinIO") { try await $0.minioStatus() }
            async let typesenseTask = trackedIndependentCoreRead("Typesense") { try await $0.typesenseStatus() }
            async let mongoDBTask = trackedIndependentCoreRead("MongoDB") { try await $0.mongoDBStatus() }
            async let portsTask = trackedIndependentCoreRead("standard-ports") { try await $0.portsStatus() }
            let (php, routing, dns, mysql, mailpit, meilisearch, mariaDB, minio, typesense, mongoDB, observedPorts) = await (phpTask, routingTask, dnsTask, mysqlTask, mailpitTask, meilisearchTask, mariaDBTask, minioTask, typesenseTask, mongoDBTask, portsTask)
            guard generation == refreshGeneration else {
                await refreshClient.disconnect()
                return
            }

            let projects: [ProjectWire]
            let tls: TLSStatus?
            let currentPorts: StandardPortsStatus?
            if case .running(_, let currentProjects, _, _, _, let currentTLS, let cachedPorts, _, _) = state {
                projects = currentProjects; tls = currentTLS
                currentPorts = observedPorts ?? cachedPorts
            } else {
                projects = []; tls = nil; currentPorts = nil
            }
            state = .running(status, projects, php, routing, dns, tls, currentPorts, mysql, mailpit)
            meilisearchStatus = meilisearch
            mariaDBStatus = mariaDB
            minioStatus = minio
            typesenseStatus = typesense
            mongoDBStatus = mongoDB
            startupServiceIssues = status.serviceIssues ?? [:]
            let successCount = [php != nil, routing != nil, dns != nil, mysql != nil, mailpit != nil, meilisearch != nil, mariaDB != nil, minio != nil, typesense != nil, mongoDB != nil, observedPorts != nil].filter { $0 }.count
            finishServiceReadinessCheck(CoreServiceReadiness.resolve(serviceIssues: startupServiceIssues, requiredReadCount: 11, completedReadCount: 11, successfulReadCount: successCount))
            if serviceErrorService == "dns", Self.isAuthoritativelyHealthyDNS(dns) {
                let supersededError = serviceError
                serviceError = nil
                serviceErrorService = nil
                if trustError == supersededError { trustError = nil }
            }
            refreshError = nil
            await refreshClient.disconnect()

            guard generation == refreshGeneration else { return }
            if case .running(_, let refreshedProjects, _, _, _, _, _, _, _) = state {
                startProjectReports(refreshedProjects, generation: generation, refreshStarted: reportsStarted)
            }
        } catch {
            await refreshClient.disconnect()
            refreshError = error.localizedDescription
            finishServiceReadinessCheck(.unavailable)
        }
    }

    private func beginPHPRequest(version: String) -> Bool {
        guard !isSettingsFixture else { phpError = "This isolated Settings fixture cannot operate Vaelen Core."; return false }
        guard !phpRequestInFlight, !phpConfigurationSaving else { return false }
        guard client != nil else { phpError = "Vaelen Core is unavailable."; return false }

        phpOperationWatchTask?.cancel()
        phpOperationWatchTask = nil
        phpError = nil
        phpCompletionMessage = nil
        phpRequestInFlight = true
        phpRequestTarget = version
        return true
    }

    private func finishPHPRequest(error: String? = nil) async {
        refreshGeneration += 1
        phpRequestInFlight = false
        phpRequestTarget = nil
        phpError = error

        await refreshPHPSettings()

        Task { @MainActor [weak self] in await self?.refresh() }
    }

    func refreshPHPSettings() async {
        guard !isSettingsFixture, !phpRequestInFlight else { return }
        let readClient = makeCoreClient()
        phpCatalogReadPending = true
        defer { phpCatalogReadPending = false }
        do {
            try await readClient.connect()
            phpCatalog = try await readClient.phpCatalogSnapshot()
            await phpSettings.refresh { try await readClient.phpConfiguration() }
            for issue in phpDefaultProjectIssues {
                if let report = try? await readClient.projectInspect(selector: issue.projectName, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path),
                   report.routeTargets.allSatisfy({ $0.disposition == .satisfied }) {
                    phpDefaultProjectIssues.removeAll { $0.projectName == issue.projectName }
                }
            }
            await readClient.disconnect()
        } catch {
            await readClient.disconnect()
            phpConfigurationError = "Could not refresh PHP runtime inventory: \(phpErrorMessage(error)). Showing last confirmed values."
        }
    }

    private func performPHPCommand(_ version: String, kind: PHPOperationKind, command: @MainActor (VaelenCoreClient) async throws -> Void) async {
        guard beginPHPRequest(version: version) else { return }
        let initialPhase: PHPOperationPhase = switch kind {
        case .defaultSelection, .start, .xdebugUpdate: .starting
        case .stop, .remove: .removing
        default: .downloading
        }
        phpOperation = PHPOperationState(kind: kind, targetVersion: version, phase: initialPhase)
        phpSettings.invalidateReads()
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            let progressClient = makeCoreClient()
            try? await progressClient.connect()
            phpOperationPollTask?.cancel()
            phpOperationPollTask = Task { [weak self] in
                while !Task.isCancelled {
                    if let operation = try? await progressClient.phpOperation(), !Task.isCancelled,
                       operation.kind == kind, operation.targetVersion == version,
                       operation.phase != .ready && operation.phase != .failed { self?.phpOperation = operation }
                    do { try await Task.sleep(for: .milliseconds(500)) } catch { break }
                }
                await progressClient.disconnect()
            }
            try await command(commandClient)
            await commandClient.disconnect()
            phpOperationPollTask?.cancel()
            phpOperationPollTask = nil
            phpOperation = PHPOperationState(kind: kind, targetVersion: version, phase: .ready)
            phpCompletionMessage = switch kind {
            case .install: "PHP \(version) installed. It remains stopped until you choose Start."

            case .update: "PHP \(version) update completed."
            case .remove: "PHP \(version) removed. Saved settings and verified downloads are kept."
            case .defaultSelection: "PHP \(version) is now the default."
            case .start: "PHP \(version) started; saved default unchanged."
            case .stop: "PHP \(version) stopped; saved default unchanged."
            case .configurationUpdate: "PHP settings updated."
            case .xdebugUpdate: "Xdebug for PHP \(version) updated."
            }
            await finishPHPRequest()
        } catch {
            await commandClient.disconnect()
            phpOperationPollTask?.cancel()
            phpOperationPollTask = nil

            if case CoreClientError.remote = error {
                phpOperation = PHPOperationState(kind: kind, targetVersion: version, phase: .failed, message: phpErrorMessage(error))
                phpCompletionMessage = nil
                await finishPHPRequest(error: phpErrorMessage(error))
            } else if let reconciled = await reconcileUncertainPHPOutcome(version: version, kind: kind) {
                phpOperation = reconciled.operation
                phpError = reconciled.errorMessage
                phpCompletionMessage = reconciled.completionMessage
                if reconciled.confirmedUpdate, kind == .update { phpSelectionRequest = version }
                await finishPHPRequest(error: reconciled.errorMessage)
            } else {
                phpOperation = PHPOperationState(kind: kind, targetVersion: version, phase: .failed, message: phpErrorMessage(error))
                phpCompletionMessage = nil
                await finishPHPRequest(error: phpErrorMessage(error))
            }
        }
    }

    private func reconcileUncertainPHPOutcome(version: String, kind: PHPOperationKind) async -> (operation: PHPOperationState, errorMessage: String?, completionMessage: String?, confirmedUpdate: Bool)? {
        let readClient = makeCoreClient()
        do {
            try await readClient.connect()
            let recorded = try await readClient.phpOperation()
            let catalog = try? await readClient.phpCatalogSnapshot()
            await readClient.disconnect()
            guard let recorded, recorded.kind == kind, recorded.targetVersion == version else {
                return (PHPOperationState(kind: kind, targetVersion: version, phase: .failed, message: nil),
                        "PHP \(version) could not be confirmed: the request was interrupted and Core holds no record of it. Check the inventory, then retry if needed.", nil, false)
            }
            switch recorded.phase {
            case .ready:

                let installed = catalog?.installedVersions.contains { $0.version == version } ?? false
                if installed {
                    return (recorded, nil, "PHP \(version) finished successfully. The reply was lost when the connection dropped, so this was verified against Core afterwards.", kind == .update)
                }
                return (recorded, "PHP \(version) needs checking: Core reports the operation finished, but the runtime is not in the inventory. Refresh and verify before retrying.", nil, false)
            case .failed:
                let detail = recorded.message ?? "The operation did not complete."
                return (recorded, "PHP \(version) did not complete: \(detail)", nil, false)
            case .starting, .downloading, .verifying, .installing, .buildingXdebug, .startingRuntime, .converging, .removing:

                watchInterruptedPHPOperation(version: version, kind: kind)
                return (recorded, nil, "PHP \(version) is still \(Self.plainStageName(recorded.phase)). The request was interrupted, but Core kept working; watching for its outcome.", false)
            case .removed:
                return (recorded, nil, "PHP \(version) was removed. The reply was lost when the connection dropped, so this was verified against Core afterwards.", false)
            }
        } catch {
            await readClient.disconnect()
            return nil
        }
    }

    private func watchInterruptedPHPOperation(version: String, kind: PHPOperationKind) {
        phpOperationWatchTask?.cancel()
        phpOperationWatchTask = Task { [weak self] in
            let watchClient = self?.makeCoreClient()
            try? await watchClient?.connect()
            defer { Task { await watchClient?.disconnect() } }
            for _ in 0..<600 {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { break }
                guard let self, !self.phpRequestInFlight else { break }
                guard let observed = try? await watchClient?.phpOperation(),
                      observed.kind == kind, observed.targetVersion == version
                else { continue }
                switch observed.phase {
                case .ready, .removed:
                    self.phpOperation = observed
                    self.phpError = nil
                    self.phpCompletionMessage = "PHP \(version) finished after the interruption. Verified against Core."
                    if kind == .update { self.phpSelectionRequest = version }
                    await self.refreshPHPSettings()
                    break
                case .failed:
                    self.phpOperation = observed
                    self.phpCompletionMessage = nil
                    self.phpError = "PHP \(version) did not complete: \(observed.message ?? "The operation did not complete.")"
                    await self.refreshPHPSettings()
                    break
                default:
                    self.phpOperation = observed
                    continue
                }
                break
            }
            self?.phpOperationWatchTask = nil
        }
    }

    private static func plainStageName(_ phase: PHPOperationPhase) -> String {
        switch phase {
        case .starting: return "preparing"
        case .downloading: return "downloading"
        case .verifying: return "verifying"
        case .installing: return "installing"
        case .buildingXdebug: return "building Xdebug"
        case .startingRuntime: return "starting"
        case .converging: return "finishing project routing"
        case .removing: return "removing"
        case .ready: return "finishing"
        case .removed: return "finishing removal"
        case .failed: return "finishing"
        }
    }

    private func phpErrorMessage(_ error: Error) -> String {
        if case CoreClientError.remote(let payload) = error {
            switch payload.code {
            case .invalidRequest: return payload.message
            default: return payload.message
            }
        }
        return error.localizedDescription
    }

    private func finishServiceOperation(error: String? = nil, service: String? = nil) {
        serviceOperation = nil
        serviceError = error
        trustError = error
        serviceErrorService = error == nil ? nil : service
    }

    private var currentDNSStatus: DNSStatus? {
        guard case .running(_, _, _, _, let dns, _, _, _, _) = state else { return nil }
        return dns
    }

    private static func isAuthoritativelyHealthyDNS(_ dns: DNSStatus?) -> Bool {
        guard let dns else { return false }
        return dns.state == .installed && dns.ownership == .vaelen && dns.responderState == .ownedRunning && dns.health == "healthy"
    }

    private func finishRelationshipMutation(error: Error? = nil) {
        relationshipMutationInFlight = false
        relationshipOperation = nil
        relationshipError = error?.localizedDescription
        if refreshRequested {
            refreshRequested = false
            Task { @MainActor [weak self] in await self?.refresh() }
        }
    }
}

private enum HelperRegistrationError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let detail): return "Vaelen could not prepare its privileged DNS helper: \(detail)"
        }
    }
}
