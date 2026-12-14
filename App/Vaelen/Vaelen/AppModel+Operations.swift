import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
var serviceOperationIsBusy: Bool { serviceOperation != nil }

    var startupServiceIssueMessage: String? {
        guard !startupServiceIssues.isEmpty else { return nil }
        let details = startupServiceIssues.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")
        return "Saved services are blocked from starting. Resolve the issue and retry Start:\n\(details)"
    }

func monitor() async {

        await refresh()
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(30))
            guard !Task.isCancelled else { return }
            if isShowingRunningSnapshot { await refreshAuthoritativeServiceState() }
            else { await refresh() }
            await checkPHPUpdatesIfDue()

        }
    }

func checkPHPUpdatesIfDue() async {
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

func refreshMessage(for error: CoreClientError) -> String {
        switch error {
        case .coreUnavailable: return "Core is temporarily unavailable."
        case .protocolIncompatible(let client, let core): return "Protocol mismatch: client \(client), Core \(core)."
        case .coreIncompatible(let reason): return reason
        default: return "Core refresh failed."
        }
    }

var isShowingRunningSnapshot: Bool {
        if case .running = state { return true }
        return false
    }

func beginRelationshipMutation(_ operation: String) -> Bool {
        guard !relationshipMutationInFlight else { return false }
        relationshipError = nil
        relationshipSnapshotGeneration += 1
        relationshipOperation = operation
        relationshipMutationInFlight = true
        return true
    }

func beginServiceOperation(_ operation: String) -> Bool {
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

func performServiceCommand(_ operation: String, service: String? = nil, command: @MainActor (VaelenCoreClient) async throws -> Void) async {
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

func makeCoreClient() -> VaelenCoreClient {
        VaelenCoreClient(
            transport: UnixSocketTransport(path: CoreEndpointPaths().socketPath),
            identity: ClientIdentity(name: "Vaelen.app", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
    }

func refreshAuthoritativeServiceState() async {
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
            postgresqlPackageInstalled = status.postgresqlPackageInstalled
            valkeyPackageInstalled = status.valkeyPackageInstalled
            if let caddyPayload = try? await refreshClient.caddyVersions() {
                caddyInstalledVersions = caddyPayload.installed.map(\.version)
                caddyPackagesLoaded = true
            }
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

func beginPHPRequest(version: String) -> Bool {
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

func finishPHPRequest(error: String? = nil) async {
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

func performPHPCommand(_ version: String, kind: PHPOperationKind, command: @MainActor (VaelenCoreClient) async throws -> Void) async {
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

func reconcileUncertainPHPOutcome(version: String, kind: PHPOperationKind) async -> (operation: PHPOperationState, errorMessage: String?, completionMessage: String?, confirmedUpdate: Bool)? {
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

func watchInterruptedPHPOperation(version: String, kind: PHPOperationKind) {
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

static func plainStageName(_ phase: PHPOperationPhase) -> String {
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

func phpErrorMessage(_ error: Error) -> String {
        if case CoreClientError.remote(let payload) = error {
            switch payload.code {
            case .invalidRequest: return payload.message
            default: return payload.message
            }
        }
        return error.localizedDescription
    }

func finishServiceOperation(error: String? = nil, service: String? = nil) {
        serviceOperation = nil
        serviceError = error
        trustError = error
        serviceErrorService = error == nil ? nil : service
    }

var currentDNSStatus: DNSStatus? {
        guard case .running(_, _, _, _, let dns, _, _, _, _) = state else { return nil }
        return dns
    }

static func isAuthoritativelyHealthyDNS(_ dns: DNSStatus?) -> Bool {
        guard let dns else { return false }
        return dns.state == .installed && dns.ownership == .vaelen && dns.responderState == .ownedRunning && dns.health == "healthy"
    }

func finishRelationshipMutation(error: Error? = nil) {
        relationshipMutationInFlight = false
        relationshipOperation = nil
        relationshipError = error?.localizedDescription
        if refreshRequested {
            refreshRequested = false
            Task { @MainActor [weak self] in await self?.refresh() }
        }
    }
}

enum HelperRegistrationError: LocalizedError {
    case failed(String)

    var errorDescription: String? {
        switch self {
        case .failed(let detail): return "Vaelen could not prepare its privileged DNS helper: \(detail)"
        }
    }
}
