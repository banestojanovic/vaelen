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
    static let startupLogger = Logger(subsystem: "dev.vaelen.app", category: "ProjectStartup")
static let quitLogger = Logger(subsystem: "dev.vaelen.app", category: "Quit")
    enum State {
        case connecting
        case running(CoreStatusResponse, [ProjectWire], PHPVersionsResult?, RouterStatus?, DNSStatus?, TLSStatus?, StandardPortsStatus?, MySQLStatus?, MailpitStatus?)
        case unavailable
        case incompatible(String)
    }

    struct ServiceSnapshot {
        var routing: RouterStatus?
        var dns: DNSStatus?
        var mysql: MySQLStatus?
        var mailpit: MailpitStatus?
    }

    var state: State = .connecting {
        didSet {
            if case .running(_, _, _, let routing, let dns, _, _, let mysql, let mailpit) = state {
                lastServiceSnapshot = ServiceSnapshot(routing: routing, dns: dns, mysql: mysql, mailpit: mailpit)
                if mailpit?.state == .running {
                    Task { await refreshMailUnread() }
                }
            }
        }
    }
    var lastServiceSnapshot: ServiceSnapshot?
    var mailUnreadCount: Int?
    var workspaceMailRequested = false
    var siteLastOpened: [String: Double] {
        get { (UserDefaults.standard.dictionary(forKey: "dev.vaelen.siteLastOpened") as? [String: Double]) ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: "dev.vaelen.siteLastOpened") }
    }
    var caddyInstalledVersions: [String] = []
    var caddyPackagesLoaded = false
    var meilisearchStatus: MeilisearchStatus?
    var mariaDBStatus: MariaDBStatus?
    var postgresqlPackageInstalled = false
    var valkeyPackageInstalled = false
    var minioStatus: MinIOStatus?
    var typesenseStatus: TypesenseStatus?
    var mongoDBStatus: MongoDBStatus?
    var cloudflareTunnelStatus: CloudflareTunnelStatus?
    var cloudflareTunnelError: String?
    var cloudflareTunnelInFlight = false

    var menuBarIconState: MenuBarIconState {
        switch state {
        case .connecting:
            return .starting
        case .unavailable:
            return .coreOff
        case .incompatible:
            return .attention
        case .running:
            if serviceError != nil || serviceReadiness == .attention || serviceReadiness == .unavailable || cloudflareTunnelError != nil || refreshError != nil {
                return .attention
            }
            if phpRequestInFlight && phpOperation?.kind == .update {
                return .updating
            }
            if cloudflareTunnelStatus?.state == .running || cloudflareTunnelStatus?.state == .starting {
                return .sharing
            }
            return .running
        }
    }
    var mailpitStatus: MailpitStatus? {
        guard case .running(_, _, _, _, _, _, _, _, let mailpit) = state else { return nil }
        return mailpit
    }
    var mailMessages: [MailpitMessageSummary] = []
    var mailMessageDetails: [String: MailpitMessageDetail] = [:]
    var mailInboxLoading = false
    var mailInboxError: String?
    var mailSelectedMessageID: String?
    var managedLogViewer = ManagedLogViewerModel(client: CoreManagedLogsClient())
    var serviceReadiness: CoreServiceReadiness = .checking
    var earlyProjectList: [ProjectWire]?
    var projectReports: [ProjectEnvironmentReport] = []
    var projectReportErrors: [String: String] = [:]
    var projectLifecycleStates: [String: ProjectLifecycleState] = [:]
    var projectDevProcesses: [String: [ProjectDevProcessCommand: ProjectDevProcessSnapshot]] = [:]
    var projectDevProcessInFlight = Set<String>()
    var projectDevProcessErrors: [String: String] = [:]
    var compiledSites: [String: CompiledSiteSnapshot] = [:]
    var compiledSiteInFlight = Set<String>()
    var compiledSiteErrors: [String: String] = [:]
    var compiledAdvisories: [String: [AdvisoryFinding]] = [:]
    var profileRecordingPaths = Set<String>()
    var profileStopTasks: [String: Task<Void, Never>] = [:]
    var laravelCLIInstalled = false
    var laravelCLIVersion: String?
    var laravelActionDetails: [String: String] = [:]
    var laravelCommandOutputs: [String: String] = [:]
    var laravelCommands: [String: [String]] = [:]
    var rustToolchainSnapshot: CompiledToolchainSnapshot?
    var goToolchainSnapshot: CompiledToolchainSnapshot?
    var rustToolchainBusy = false
    var goToolchainBusy = false
    var rustReclaimItems: [CompiledReclaimItem] = []
    var goReclaimItems: [CompiledReclaimItem] = []
    var projectDatabaseResults: [String: ProjectDatabaseResult] = [:]
    var projectDatabaseInFlight = Set<String>()
    var projectDatabaseErrors: [String: String] = [:]
    var projectEnvironmentFiles: [String: ProjectEnvironmentFileSnapshot] = [:]
    var projectEnvironmentFileInFlight = Set<String>()
    var projectEnvironmentFileErrors: [String: String] = [:]
    var projectSiteErrors: [String: ProjectSiteError?] = [:]
    var projectSiteErrorInFlight = Set<String>()
    var projectSiteErrorMessages: [String: String] = [:]
    var projectAdoptionReviews: [String: ProjectAdoptionReview] = [:]
    var projectStartupMilestones: [String: TimeInterval] = [:]
    var phpCatalog: PHPRuntimeCatalog?
    var phpCatalogReadPending = false
    let phpSettings = PHPConfigurationEditor()
    var phpConfiguration: PHPConfigurationResult? {
        get { phpSettings.snapshot }
        set { phpSettings.snapshot = newValue }
    }
    var phpConfigurationError: String? {
        get { phpSettings.readError }
        set { phpSettings.readError = newValue }
    }
    var phpConfigurationReadPending: Bool {
        get { phpSettings.readPending }
        set { phpSettings.readPending = newValue }
    }
    var phpConfigurationSaving = false
    var phpOperation: PHPOperationState?

    var phpUpdateOutcome: PHPUpdateResult?

    var phpSelectionRequest: String?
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

func phpIsNewer(_ lhs: String, _ rhs: String) -> Bool {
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
    var phpCompletionMessage: String?
    var phpCatalogCheckPending = false
    var phpCatalogCheckError: String?
    var phpError: String?
    var phpDefaultProjectIssues: [PHPDefaultProjectIssue] = []
    var phpDefaultRoutingIssues: [String] = []
    var phpRequestInFlight = false
    var phpRequestTarget: String?
    var parkedFolders: [ParkedPathWire] = []
    var linkedProjects: [ProjectWire] = []
    var nodeSnapshot: NodeCommandSnapshot?
    var nodeError: String?
    var configuredRoutes: [RouteIntent]?
    var configuredRoutesError: String?
    var localProxies: [LocalProxyWire]?
    var localProxiesError: String?
    var trustError: String?
    var serviceOperation: String?
    var serviceError: String?
    var popoverServiceInstanceInventory: ServiceInstanceInventoryResult?
    var popoverServiceInstanceInventoryPending = false
    var popoverServiceInstanceInventoryError: String?
    var serviceDataBackupInventory: ServiceInstanceInventoryResult?
    var serviceDataBackupInventoryError: String?
    var serviceDataBackupInspection: ServiceDataBackupInspection?
    var serviceDataBackupPreview: ServiceDataBackupResult?
    var serviceDataBackupRecoveryPath: String?
    var serviceDataBackupNotice: String?
var serviceDataBackupReviewGeneration: UInt64 = 0
var serviceErrorService: String?
    var startupServiceIssues: [String: String] = [:]
    var isQuitting = false
    var laravelProjectCreationInFlight = false
    var refreshError: String?
    var coreLaunchError: String?
    var relationshipError: String?
    var relationshipOperation: String?
    var relationshipMutationInFlight = false
    var client: VaelenCoreClient?
var refreshGeneration = 0
var relationshipSnapshotGeneration = 0
var nodeSnapshotGeneration = 0
var nodeSelectionRefreshInFlight = false
var refreshInFlight = false
var refreshRequested = false
var monitorTask: Task<Void, Never>?
var phpOperationPollTask: Task<Void, Never>?
var phpOperationWatchTask: Task<Void, Never>?
var lastAutomaticPHPCheckRequestAt: Date?
var serviceCheckTimeoutTask: Task<Void, Never>?
var serviceCheckStartedAt: ContinuousClock.Instant?
    var pendingServiceReads = Set<String>()
var projectReportsTask: Task<Void, Never>?
var projectSettingsVisible = false
var projectRelationshipsRefreshInFlight = false
var projectRelationshipsRefreshRequested = false
    var projectRelationshipsRefreshError: String?
    var isSettingsFixture = false
    var settingsFixtureDark = false
    var settingsFixtureLight = false
    var settingsFixtureMode: String?
    var settingsFixturePopover = false
    var settingsFixturePopoverTab: String?
    var settingsFixturePopoverAttention = false
    var settingsFixtureReduceMotion = false
    var settingsFixtureReduceTransparency = false
    var settingsFixtureMenu = false
    var settingsFixturePHPSelection: String?
    var settingsFixtureWorkspaceSection: String?
    var settingsFixtureWorkspaceProject: String?
    var settingsFixtureMailMessageIndex: Int?
    var settingsFixtureWorkspaceRelease = false
    var settingsFixtureWorkspaceWizard = false
    var settingsFixturePage: SettingsPage?
    var settingsFixtureOperationFailure = false
    var verificationOpenSettingsPage: SettingsPage?

    static func modelForApplicationLaunch(arguments: [String]) -> AppModel {
        #if VAELEN_SETTINGS_FIXTURES
        if let model = settingsFixtureModel(arguments: arguments) { return model }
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
            postgresqlPackageInstalled = status.postgresqlPackageInstalled
            valkeyPackageInstalled = status.valkeyPackageInstalled
            if let caddyPayload = try? await client.caddyVersions() {
                caddyInstalledVersions = caddyPayload.installed.map(\.version)
                caddyPackagesLoaded = true
            }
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
            if generation == refreshGeneration {
                await refreshRustToolchain()
                await refreshGoToolchain()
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

}
