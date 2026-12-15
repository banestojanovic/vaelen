import Foundation
import VaelenCore

public enum CoreClientError: Error, Equatable, Sendable, LocalizedError {
    case coreUnavailable
    case protocolIncompatible(client: Int, core: Int)
    case coreIncompatible(reason: String)
    case invalidResponse
    case remote(IPCErrorPayload)

    public var errorDescription: String? {
        switch self {
        case .coreUnavailable:
            return "Vaelen Core is unavailable. Try again or relaunch Vaelen."
        case .protocolIncompatible(let client, let core):
            return "Vaelen Core protocol mismatch (client \(client), Core \(core)). Restart Vaelen and try again."
        case .coreIncompatible(let reason):
            return reason
        case .invalidResponse:
            return "Vaelen Core returned an invalid response. Restart Vaelen and try again."
        case .remote(let payload):
            return payload.message
        }
    }
}

public actor VaelenCoreClient {
    private let transport: any CoreTransport
    private let identity: ClientIdentity
    private let allowsConnection: @Sendable () -> Bool
    private var decoder = FrameDecoder()
    private var connected = false
    private var sendInFlight = false
    private var sendWaiters: [CheckedContinuation<Void, Never>] = []

    public init(transport: any CoreTransport, identity: ClientIdentity) {
        self.init(transport: transport, identity: identity, allowsConnection: { !VaelenTestRuntimePaths.hasInvalidCoreRuntime() })
    }

    init(transport: any CoreTransport, identity: ClientIdentity, allowsConnection: @escaping @Sendable () -> Bool) {
        self.transport = transport
        self.identity = identity
        self.allowsConnection = allowsConnection
    }

    public func connect() async throws {
        guard allowsConnection() else { throw CoreClientError.coreUnavailable }
        do {
            try await transport.connect()
            connected = true
            decoder = FrameDecoder()
            let request = IPCRequest(method: .handshake, params: .handshake(HandshakeParams(client: ClientIdentity(name: identity.name, version: identity.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity))))
            let response = try await send(request)
            do {
                guard case .handshake(let result) = try result(from: response) else { throw CoreClientError.coreIncompatible(reason: "The running Vaelen Core returned an incompatible handshake.") }
                guard result.protocolVersion == ProtocolVersion.v1.rawValue else {
                    throw CoreClientError.protocolIncompatible(client: ProtocolVersion.v1.rawValue, core: result.protocolVersion)
                }
                guard result.schemaCompatibilityVersion == VaelenBuildInfo.schemaCompatibilityVersion else {
                    throw CoreClientError.coreIncompatible(reason: "The running Vaelen Core uses an incompatible command schema.")
                }
            } catch let error as CoreClientError {
                switch error {
                case .remote(let payload):
                    if payload.code == .invalidRequest || payload.code == .coreIncompatible {
                        throw CoreClientError.coreIncompatible(reason: "The running Vaelen Core rejected the compatibility handshake.")
                    }
                    throw error
                case .invalidResponse:
                    throw CoreClientError.coreIncompatible(reason: "The running Vaelen Core returned an incompatible handshake.")
                default:
                    throw error
                }
            }
        } catch let error as CoreTransportError {
            await transport.disconnect()
            connected = false
            if case .unavailable = error { throw CoreClientError.coreUnavailable }
            throw error
        } catch {
            await transport.disconnect()
            connected = false
            throw error
        }
    }

    public func status() async throws -> CoreStatusResponse {
        guard connected else { throw CoreClientError.coreUnavailable }
        let response = try await send(IPCRequest(method: .status))
        guard case .status(let status) = try result(from: response) else { throw CoreClientError.invalidResponse }
        return status
    }

    public func shutdown(stopServices: Bool = true) async throws -> CoreShutdownResponse {
        guard connected else { throw CoreClientError.coreUnavailable }
        guard case .shutdown(let response) = try result(from: await send(IPCRequest(method: .shutdown, params: .shutdown(.init(stopServices: stopServices))))) else { throw CoreClientError.invalidResponse }
        return response
    }

    public func connectWithin(_ timeout: Duration) async throws {
        enum Outcome: Sendable {
            case connected
            case failed(CoreClientError)
            case timedOut
        }
        let outcome = await withTaskGroup(of: Outcome.self) { group in
            group.addTask {
                do {
                    try await self.connect()
                    return .connected
                } catch let error as CoreClientError {
                    return .failed(error)
                } catch {
                    return .failed(.coreUnavailable)
                }
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            if case .timedOut = first {
                await self.disconnect()
            }
            return first
        }
        switch outcome {
        case .connected:
            break
        case .failed(let error):
            throw error
        case .timedOut:
            throw CoreClientError.coreUnavailable
        }
    }

    public func shutdownWithin(stopServices: Bool = true, timeout: Duration) async -> CoreShutdownResponse? {
        enum Outcome: Sendable {
            case responded(CoreShutdownResponse?)
            case timedOut
        }
        return await withTaskGroup(of: Outcome.self) { group in
            group.addTask {
                .responded(try? await self.shutdown(stopServices: stopServices))
            }
            group.addTask {
                try? await Task.sleep(for: timeout)
                return .timedOut
            }
            let first = await group.next() ?? .timedOut
            group.cancelAll()
            switch first {
            case .responded(let response):
                return response
            case .timedOut:
                await self.disconnect()
                return nil
            }
        }
    }

    public func link(path: String?, workingDirectory: String, name: String?) async throws -> ProjectMutationResult {
        let request = IPCRequest(method: .projectLink, params: .link(LinkProjectRequest(path: path, workingDirectory: workingDirectory, name: name)))
        guard case .projectMutation(let result) = try result(from: await send(request)) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func unlink(path: String?, name: String?, workingDirectory: String) async throws {
        let request = IPCRequest(method: .projectUnlink, params: .unlink(UnlinkProjectRequest(path: path, name: name, workingDirectory: workingDirectory)))
        guard case .projectMutation = try result(from: await send(request)) else { throw CoreClientError.invalidResponse }
    }

    public func linkedProjects() async throws -> [ProjectWire] {
        let request = IPCRequest(method: .projectLinks, params: .listProjects(.init()))
        guard case .projectList(let result) = try result(from: await send(request)) else { throw CoreClientError.invalidResponse }
        return result.projects
    }

    public func projectList() async throws -> [ProjectWire] {
        let request = IPCRequest(method: .projectList, params: .listProjects(.init()))
        guard case .projectList(let result) = try result(from: await send(request)) else { throw CoreClientError.invalidResponse }
        return result.projects
    }

    public func projectObservationSnapshot() async throws -> UUID {
        guard case .projectObservationSnapshot(let result) = try result(from: await send(IPCRequest(method: .projectObservationSnapshot))) else { throw CoreClientError.invalidResponse }
        return result.snapshotID
    }

    public func projectStatus(selector: String?, workingDirectory: String, snapshotID: UUID? = nil) async throws -> ProjectEnvironmentReport {
        try await projectEnvironment(method: .projectStatus, selector: selector, workingDirectory: workingDirectory, snapshotID: snapshotID)
    }

    public func projectInspect(selector: String?, workingDirectory: String, snapshotID: UUID? = nil) async throws -> ProjectEnvironmentReport {
        try await projectEnvironment(method: .projectInspect, selector: selector, workingDirectory: workingDirectory, snapshotID: snapshotID)
    }

    public func projectAdoptionPreview(selector: String?, workingDirectory: String) async throws -> ProjectAdoptionPreviewResult {
        let request = IPCRequest(method: .projectAdoptionPreview, params: .projectAdoptionPreview(.init(selector: selector, workingDirectory: workingDirectory)))
        guard case .projectAdoptionPreview(let result) = try result(from: await send(request)) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func projectAdoptionApply(_ request: ProjectAdoptionApplyRequest) async throws -> ProjectAdoptionApplyResult {
        guard case .projectAdoptionApply(let result) = try result(from: await send(IPCRequest(method: .projectAdoptionApply, params: .projectAdoptionApply(request)))) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func projectDoctor(selector: String?, workingDirectory: String, snapshotID: UUID? = nil) async throws -> ProjectEnvironmentReport {
        try await projectEnvironment(method: .projectDoctor, selector: selector, workingDirectory: workingDirectory, snapshotID: snapshotID)
    }

    public func projectPlan(selector: String?, workingDirectory: String) async throws -> ProjectReconciliationPlan {
        guard case .projectPlan(let result) = try result(from: await send(IPCRequest(method: .projectPlan, params: .projectEnvironment(.init(selector: selector, workingDirectory: workingDirectory))))) else { throw CoreClientError.invalidResponse }
        return result.plan
    }

    public func projectActivate(selector: String?, workingDirectory: String) async throws -> ProjectReconciliationExecutionResult {
        guard case .projectActivation(let result) = try result(from: await send(IPCRequest(method: .projectActivate, params: .projectEnvironment(.init(selector: selector, workingDirectory: workingDirectory))))) else { throw CoreClientError.invalidResponse }
        return result.execution
    }

    public func projectDown(selector: String?, workingDirectory: String) async throws -> ProjectReconciliationExecutionResult {
        guard case .projectActivation(let result) = try result(from: await send(IPCRequest(method: .projectDown, params: .projectEnvironment(.init(selector: selector, workingDirectory: workingDirectory))))) else { throw CoreClientError.invalidResponse }
        return result.execution
    }

    public func projectDevProcess(selector: String?, workingDirectory: String, command: ProjectDevProcessCommand, action: ProjectDevProcessAction) async throws -> ProjectDevProcessSnapshot {
        let request = ProjectDevProcessRequest(selector: selector, workingDirectory: workingDirectory, command: command, action: action)
        guard case .projectDevProcess(let result) = try result(from: await send(IPCRequest(method: .projectDevProcess, params: .projectDevProcess(request)))) else { throw CoreClientError.invalidResponse }
        return result.process
    }

    public func rustCommand(_ action: RustCommandAction, version: String? = nil, ids: [String]? = nil) async throws -> RustCommandResult {
        guard case .rustCommand(let result) = try result(from: await send(IPCRequest(method: .rustCommand, params: .rustCommand(.init(rustAction: action, version: version, ids: ids))))) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func goCommand(_ action: GoCommandAction, version: String? = nil, ids: [String]? = nil) async throws -> GoCommandResult {
        guard case .goCommand(let result) = try result(from: await send(IPCRequest(method: .goCommand, params: .goCommand(.init(goAction: action, version: version, ids: ids))))) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func projectCompiledSite(selector: String?, workingDirectory: String, action: ProjectCompiledSiteAction, rebuildOnSave: Bool? = nil, hostname: String? = nil, secure: Bool? = nil, commandName: String? = nil, commandArguments: [String]? = nil, databaseKind: String? = nil) async throws -> ProjectCompiledSiteResult {
        let request = ProjectCompiledSiteParams(selector: selector, workingDirectory: workingDirectory, compiledAction: action, rebuildOnSave: rebuildOnSave, hostname: hostname, secure: secure, commandName: commandName, commandArguments: commandArguments, databaseKind: databaseKind)
        guard case .projectCompiledSite(let result) = try result(from: await send(IPCRequest(method: .projectCompiledSite, params: .projectCompiledSite(request)))) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func laravelCommand(_ action: LaravelCommandAction) async throws -> LaravelCommandResult {
        guard case .laravelCommand(let result) = try result(from: await send(IPCRequest(method: .laravelCommand, params: .laravelCommand(.init(laravelAction: action))))) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func projectDatabase(_ request: ProjectDatabaseRequest) async throws -> ProjectDatabaseResult {
        guard case .projectDatabase(let result) = try result(from: await send(IPCRequest(method: .projectDatabase, params: .projectDatabase(request)))) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func projectEnvironmentFile(_ request: ProjectEnvironmentFileRequest) async throws -> ProjectEnvironmentFileResult {
        guard case .projectEnvironmentFile(let result) = try result(from: await send(IPCRequest(method: .projectEnvironmentFile, params: .projectEnvironmentFile(request)))) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func projectPHP(selector: String?, workingDirectory: String) async throws -> ProjectPHPSelection {
        guard case .projectPHP(let result) = try result(from: await send(IPCRequest(method: .projectPHP, params: .projectPHP(.init(selector: selector, workingDirectory: workingDirectory))))) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func nodeCommand(_ request: NodeCommandRequest) async throws -> NodeCommandSnapshot {
        guard case .nodeCommand(let result) = try result(from: await send(IPCRequest(method: .nodeCommand, params: .nodeCommand(.init(request))))) else { throw CoreClientError.invalidResponse }
        return result.nodeResult
    }

    public func projectPHPSelections() async throws -> [ProjectPHPSelection] {
        guard case .projectPHPSelections(let result) = try result(from: await send(IPCRequest(method: .projectPHPSelections))) else { throw CoreClientError.invalidResponse }
        return result.selections
    }

    public func setProjectPHP(selector: String?, workingDirectory: String, version: String?, useDefault: Bool = false) async throws -> ProjectPHPSelection {
        guard case .projectPHP(let result) = try result(from: await send(IPCRequest(method: .projectPHP, params: .projectPHP(.init(selector: selector, workingDirectory: workingDirectory, version: version, useDefault: useDefault))))) else { throw CoreClientError.invalidResponse }
        return result
    }

    private func projectEnvironment(method: CoreMethod, selector: String?, workingDirectory: String, snapshotID: UUID? = nil) async throws -> ProjectEnvironmentReport {
        do {
            guard case .projectEnvironment(let result) = try result(from: await send(IPCRequest(method: method, params: .projectEnvironment(.init(selector: selector, workingDirectory: workingDirectory, snapshotID: snapshotID))))) else { throw CoreClientError.invalidResponse }
            return result.report
        } catch CoreClientError.remote(let payload) where snapshotID != nil && payload.code == .projectObservationSnapshotExpired {

            return try await projectEnvironment(method: method, selector: selector, workingDirectory: workingDirectory)
        } catch CoreClientError.coreUnavailable where snapshotID != nil {

            try await reconnectForSnapshotFallback()
            return try await projectEnvironment(method: method, selector: selector, workingDirectory: workingDirectory)
        }
    }

    private func reconnectForSnapshotFallback() async throws {
        for attempt in 0..<20 {
            do { try await connect(); return }
            catch let error as CoreClientError {
                guard case .coreUnavailable = error, attempt < 19 else { throw error }
                try await Task.sleep(for: .milliseconds(100))
            }
        }
        throw CoreClientError.coreUnavailable
    }

    public func park(path: String?, workingDirectory: String) async throws -> ParkedPathMutationResult {
        let request = IPCRequest(method: .pathPark, params: .park(ParkPathRequest(path: path, workingDirectory: workingDirectory)))
        guard case .parkedPathMutation(let result) = try result(from: await send(request)) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func unpark(path: String?, workingDirectory: String) async throws -> ParkedPathMutationResult {
        let request = IPCRequest(method: .pathUnpark, params: .unpark(UnparkPathRequest(path: path, workingDirectory: workingDirectory)))
        guard case .parkedPathMutation(let result) = try result(from: await send(request)) else { throw CoreClientError.invalidResponse }
        return result
    }

    public func parkedPaths() async throws -> [ParkedPathWire] {
        let request = IPCRequest(method: .pathList, params: .listProjects(.init()))
        guard case .parkedPathList(let result) = try result(from: await send(request)) else { throw CoreClientError.invalidResponse }
        return result.paths
    }

    public func phpVersions() async throws -> PHPVersionsResult {
        guard case .phpVersions(let result) = try result(from: await send(IPCRequest(method: .phpVersions))) else { throw CoreClientError.invalidResponse }; return result
    }
    public func phpCatalog() async throws -> PHPRuntimeCatalog {
        guard case .phpCatalog(let result) = try result(from: await send(IPCRequest(method: .phpCatalog))) else { throw CoreClientError.invalidResponse }; return result.catalog
    }

    public func phpCatalogSnapshot() async throws -> PHPRuntimeCatalog {
        guard case .phpCatalog(let result) = try result(from: await send(IPCRequest(method: .phpCatalogSnapshot))) else { throw CoreClientError.invalidResponse }; return result.catalog
    }
    public func checkPHPUpdates() async throws -> PHPRuntimeCatalog {
        guard case .phpCatalog(let result) = try result(from: await send(IPCRequest(method: .phpCatalogCheck))) else { throw CoreClientError.invalidResponse }; return result.catalog
    }
    public func phpInstall(_ version: String) async throws -> PHPPackageWire {
        guard case .phpVersions(let result) = try result(from: await send(IPCRequest(method: .phpInstall, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; guard let package = result.installed.first(where: { $0.version == version }) ?? result.installed.last else { throw CoreClientError.invalidResponse }; return package
    }

    public func phpUpdate(_ version: String, sourceVersion: String? = nil) async throws -> PHPUpdateResult {
        switch try result(from: await send(IPCRequest(method: .phpUpdate, params: .phpVersion(.init(version: version, sourceVersion: sourceVersion))))) {
        case .phpUpdateResult(let result): return result
        case .phpVersions(let result):

            guard result.installed.contains(where: { $0.version == version }) else { throw CoreClientError.invalidResponse }
            return PHPUpdateResult(version: version, replacedVersion: nil, wasDefault: result.default == version, isDefault: result.default == version, isRunning: false, convergence: [], convergenceError: nil)
        default: throw CoreClientError.invalidResponse
        }
    }
    public func phpRemove(_ version: String) async throws -> PHPVersionsResult {
        guard case .phpVersions(let result) = try result(from: await send(IPCRequest(method: .phpRemove, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result
    }
    public func phpOperation() async throws -> PHPOperationState? {
        guard case .phpOperation(let result) = try result(from: await send(IPCRequest(method: .phpOperation))) else { throw CoreClientError.invalidResponse }; return result.operation
    }
    public func phpDefaultSet(_ version: String) async throws -> PHPRuntimeCatalog {
        switch try result(from: await send(IPCRequest(method: .phpDefaultSet, params: .phpVersion(.init(version: version))))) {
        case .phpDefaultSelection(let result): return result.catalog
        case .phpCatalog(let result): return result.catalog
        default: throw CoreClientError.invalidResponse
        }
    }
    public func phpDefaultSelect(_ version: String) async throws -> PHPDefaultSelectionResult {
        guard case .phpDefaultSelection(let result) = try result(from: await send(IPCRequest(method: .phpDefaultSet, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result
    }
    public func phpUse(_ version: String) async throws -> PHPPackageWire {
        guard case .phpVersions(let result) = try result(from: await send(IPCRequest(method: .phpUse, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; guard let resolved = PHPVersionResolver.resolve(version, versionStrings: result.installed.map(\.version)), let package = result.installed.first(where: { $0.version == resolved }) else { throw CoreClientError.invalidResponse }; return package
    }
    public func phpExec(version: String? = nil, workingDirectory: String, arguments: [String]) async throws -> PHPExecResult {
        guard case .phpExec(let result) = try result(from: await send(IPCRequest(method: .phpExec, params: .phpExec(.init(version: version, workingDirectory: workingDirectory, arguments: arguments))))) else { throw CoreClientError.invalidResponse }; return result
    }

    public func resolvePHPExecutable(workingDirectory: String) async throws -> PHPResolveResult {
        guard case .phpResolve(let result) = try result(from: await send(IPCRequest(method: .phpResolve, params: .phpResolve(.init(workingDirectory: workingDirectory))))) else { throw CoreClientError.invalidResponse }
        return result
    }
    public func phpStart(_ version: String) async throws -> PHPStatus { guard case .phpStatus(let result) = try result(from: await send(IPCRequest(method: .phpStart, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result.status }
    public func phpStop(_ version: String) async throws -> PHPStatus { guard case .phpStatus(let result) = try result(from: await send(IPCRequest(method: .phpStop, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result.status }
    public func phpStatus(_ version: String) async throws -> PHPStatus { guard case .phpStatus(let result) = try result(from: await send(IPCRequest(method: .phpStatus, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result.status }
    public func phpConfiguration() async throws -> PHPConfigurationResult {
        guard case .phpConfiguration(let result) = try result(from: await send(IPCRequest(method: .phpConfiguration, params: .empty))) else { throw CoreClientError.invalidResponse }
        return result
    }
    public func updatePHPConfiguration(version: String?, settings: PHPSettingsValues?) async throws -> PHPConfigurationResult {
        guard case .phpConfiguration(let result) = try result(from: await send(IPCRequest(method: .phpConfigurationUpdate, params: .phpConfigurationUpdate(.init(version: version, settings: settings))))) else { throw CoreClientError.invalidResponse }
        return result
    }
    public func updatePHPXdebug(version: String, enabled: Bool) async throws -> PHPConfigurationResult {
        guard case .phpConfiguration(let result) = try result(from: await send(IPCRequest(method: .phpConfigurationUpdate, params: .phpConfigurationUpdate(.init(version: version, settings: nil, xdebugEnabled: enabled))))) else { throw CoreClientError.invalidResponse }
        return result
    }
    public func mysqlVersions() async throws -> MySQLVersionsPayload { guard case .mysqlVersions(let result) = try result(from: await send(IPCRequest(method: .mysqlVersions))) else { throw CoreClientError.invalidResponse }; return result.mysql }
    public func mysqlInstall(_ version: String) async throws -> MySQLVersionsPayload { guard case .mysqlVersions(let result) = try result(from: await send(IPCRequest(method: .mysqlInstall, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result.mysql }
    public func mysqlRemove(_ version: String) async throws -> MySQLVersionsPayload { guard case .mysqlVersions(let result) = try result(from: await send(IPCRequest(method: .mysqlRemove, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result.mysql }
    public func mysqlUse(_ version: String) async throws -> MySQLVersionsPayload { guard case .mysqlVersions(let result) = try result(from: await send(IPCRequest(method: .mysqlUse, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result.mysql }
    public func mysqlInitialize() async throws -> MySQLStatus { guard case .mysqlStatus(let result) = try result(from: await send(IPCRequest(method: .mysqlInitialize))) else { throw CoreClientError.invalidResponse }; return result.mysql }
    public func mysqlStart() async throws -> MySQLStatus { guard case .mysqlStatus(let result) = try result(from: await send(IPCRequest(method: .mysqlStart))) else { throw CoreClientError.invalidResponse }; return result.mysql }
    public func mysqlStop() async throws -> MySQLStatus { guard case .mysqlStatus(let result) = try result(from: await send(IPCRequest(method: .mysqlStop))) else { throw CoreClientError.invalidResponse }; return result.mysql }
    public func mysqlStatus() async throws -> MySQLStatus { guard case .mysqlStatus(let result) = try result(from: await send(IPCRequest(method: .mysqlStatus))) else { throw CoreClientError.invalidResponse }; return result.mysql }
    public func mailpitVersions() async throws -> MailpitVersionsPayload { guard case .mailpitVersions(let result) = try result(from: await send(IPCRequest(method: .mailpitVersions))) else { throw CoreClientError.invalidResponse }; return result.mailpit }
    public func mailpitInstall(_ version: String) async throws -> MailpitPackageWire { guard case .mailpitVersions(let result) = try result(from: await send(IPCRequest(method: .mailpitInstall, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; guard let package = result.mailpit.installed.first(where: { $0.version == version }) ?? result.mailpit.installed.last else { throw CoreClientError.invalidResponse }; return package }
    public func postgresqlInstall() async throws -> PostgreSQLInstallResult { guard case .postgresqlInstall(let result) = try result(from: await send(IPCRequest(method: .postgresqlInstall))) else { throw CoreClientError.invalidResponse }; return result }
    public func valkeyInstall() async throws -> PostgreSQLInstallResult { guard case .postgresqlInstall(let result) = try result(from: await send(IPCRequest(method: .valkeyInstall))) else { throw CoreClientError.invalidResponse }; return result }
    public func mailpitRemove(_ version: String) async throws -> MailpitVersionsPayload { guard case .mailpitVersions(let result) = try result(from: await send(IPCRequest(method: .mailpitRemove, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result.mailpit }
    public func mailpitStart() async throws -> MailpitStatus { guard case .mailpitStatus(let result) = try result(from: await send(IPCRequest(method: .mailpitStart))) else { throw CoreClientError.invalidResponse }; return result.mailpit }
    public func mailpitStop() async throws -> MailpitStatus { guard case .mailpitStatus(let result) = try result(from: await send(IPCRequest(method: .mailpitStop))) else { throw CoreClientError.invalidResponse }; return result.mailpit }
    public func mailpitStatus() async throws -> MailpitStatus { guard case .mailpitStatus(let result) = try result(from: await send(IPCRequest(method: .mailpitStatus))) else { throw CoreClientError.invalidResponse }; return result.mailpit }
    public func caddyVersions() async throws -> CaddyVersionsPayload { guard case .caddyVersions(let result) = try result(from: await send(IPCRequest(method: .caddyVersions))) else { throw CoreClientError.invalidResponse }; return result.caddy }
    public func caddyInstall(_ version: String) async throws -> CaddyVersionsPayload { guard case .caddyVersions(let result) = try result(from: await send(IPCRequest(method: .caddyInstall, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }; return result.caddy }
    public func meilisearchInstall(_ version: String) async throws -> MeilisearchStatus { try await meilisearchVersionOperation(.meilisearchInstall, version: version) }
    public func meilisearchRemove(_ version: String) async throws -> MeilisearchStatus { try await meilisearchVersionOperation(.meilisearchRemove, version: version) }
    public func meilisearchStart() async throws -> MeilisearchStatus { try await meilisearchStatusOperation(.meilisearchStart) }
    public func meilisearchStop() async throws -> MeilisearchStatus { try await meilisearchStatusOperation(.meilisearchStop) }
    public func meilisearchStatus() async throws -> MeilisearchStatus { try await meilisearchStatusOperation(.meilisearchStatus) }
    private func meilisearchVersionOperation(_ method: CoreMethod, version: String) async throws -> MeilisearchStatus {
        guard case .meilisearchStatus(let result) = try result(from: await send(IPCRequest(method: method, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }
        return result.meilisearch
    }
    private func meilisearchStatusOperation(_ method: CoreMethod) async throws -> MeilisearchStatus {
        guard case .meilisearchStatus(let result) = try result(from: await send(IPCRequest(method: method))) else { throw CoreClientError.invalidResponse }
        return result.meilisearch
    }
    public func mariaDBInstall(_ version: String) async throws -> MariaDBStatus { try await mariaDBVersionOperation(.mariaDBInstall, version: version) }
    public func mariaDBRemove(_ version: String) async throws -> MariaDBStatus { try await mariaDBVersionOperation(.mariaDBRemove, version: version) }
    public func mariaDBStart() async throws -> MariaDBStatus { try await mariaDBStatusOperation(.mariaDBStart) }
    public func mariaDBStop() async throws -> MariaDBStatus { try await mariaDBStatusOperation(.mariaDBStop) }
    public func mariaDBStatus() async throws -> MariaDBStatus { try await mariaDBStatusOperation(.mariaDBStatus) }
    private func mariaDBVersionOperation(_ method: CoreMethod, version: String) async throws -> MariaDBStatus {
        guard case .mariaDBStatus(let result) = try result(from: await send(IPCRequest(method: method, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }
        return result.mariadb
    }
    private func mariaDBStatusOperation(_ method: CoreMethod) async throws -> MariaDBStatus {
        guard case .mariaDBStatus(let result) = try result(from: await send(IPCRequest(method: method))) else { throw CoreClientError.invalidResponse }
        return result.mariadb
    }
    public func minioInstall(_ version: String) async throws -> MinIOStatus { try await minioVersionOperation(.minioInstall, version: version) }
    public func minioRemove(_ version: String) async throws -> MinIOStatus { try await minioVersionOperation(.minioRemove, version: version) }
    public func minioStart() async throws -> MinIOStatus { try await minioStatusOperation(.minioStart) }
    public func minioStop() async throws -> MinIOStatus { try await minioStatusOperation(.minioStop) }
    public func minioStatus() async throws -> MinIOStatus { try await minioStatusOperation(.minioStatus) }
    private func minioVersionOperation(_ method: CoreMethod, version: String) async throws -> MinIOStatus {
        guard case .minioStatus(let result) = try result(from: await send(IPCRequest(method: method, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }
        return result.minio
    }
    private func minioStatusOperation(_ method: CoreMethod) async throws -> MinIOStatus {
        guard case .minioStatus(let result) = try result(from: await send(IPCRequest(method: method))) else { throw CoreClientError.invalidResponse }
        return result.minio
    }
    public func typesenseInstall(_ version: String) async throws -> TypesenseStatus { try await typesenseVersionOperation(.typesenseInstall, version: version) }
    public func typesenseRemove(_ version: String) async throws -> TypesenseStatus { try await typesenseVersionOperation(.typesenseRemove, version: version) }
    public func typesenseStart() async throws -> TypesenseStatus { try await typesenseStatusOperation(.typesenseStart) }
    public func typesenseStop() async throws -> TypesenseStatus { try await typesenseStatusOperation(.typesenseStop) }
    public func typesenseStatus() async throws -> TypesenseStatus { try await typesenseStatusOperation(.typesenseStatus) }
    public func mongoDBInstall(_ version: String) async throws -> MongoDBStatus { try await mongoDBVersionOperation(.mongoDBInstall, version: version) }
    public func mongoDBRemove(_ version: String) async throws -> MongoDBStatus { try await mongoDBVersionOperation(.mongoDBRemove, version: version) }
    public func mongoDBStart() async throws -> MongoDBStatus { try await mongoDBStatusOperation(.mongoDBStart) }
    public func mongoDBStop() async throws -> MongoDBStatus { try await mongoDBStatusOperation(.mongoDBStop) }
    public func mongoDBStatus() async throws -> MongoDBStatus { try await mongoDBStatusOperation(.mongoDBStatus) }
    public func cloudflareTunnelStart(projectPath: String, routeID: RouteID, allowedEmails: [String] = []) async throws -> CloudflareTunnelStatus {
        guard case .cloudflareTunnelStatus(let result) = try result(from: await send(IPCRequest(method: .cloudflareTunnelStart, params: .cloudflareTunnelStart(.init(projectPath: projectPath, routeID: routeID, allowedEmails: allowedEmails))))) else { throw CoreClientError.invalidResponse }
        return result.tunnel
    }
    public func cloudflareTunnelStop() async throws -> CloudflareTunnelStatus { try await cloudflareTunnelStatusOperation(.cloudflareTunnelStop) }
    public func cloudflareTunnelStatus() async throws -> CloudflareTunnelStatus { try await cloudflareTunnelStatusOperation(.cloudflareTunnelStatus) }
    private func cloudflareTunnelStatusOperation(_ method: CoreMethod) async throws -> CloudflareTunnelStatus {
        guard case .cloudflareTunnelStatus(let result) = try result(from: await send(IPCRequest(method: method))) else { throw CoreClientError.invalidResponse }
        return result.tunnel
    }
    private func mongoDBVersionOperation(_ method: CoreMethod, version: String) async throws -> MongoDBStatus {
        guard case .mongoDBStatus(let result) = try result(from: await send(IPCRequest(method: method, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }
        return result.mongodb
    }
    private func mongoDBStatusOperation(_ method: CoreMethod) async throws -> MongoDBStatus {
        guard case .mongoDBStatus(let result) = try result(from: await send(IPCRequest(method: method))) else { throw CoreClientError.invalidResponse }
        return result.mongodb
    }
    private func typesenseVersionOperation(_ method: CoreMethod, version: String) async throws -> TypesenseStatus {
        guard case .typesenseStatus(let result) = try result(from: await send(IPCRequest(method: method, params: .phpVersion(.init(version: version))))) else { throw CoreClientError.invalidResponse }
        return result.typesense
    }
    private func typesenseStatusOperation(_ method: CoreMethod) async throws -> TypesenseStatus {
        guard case .typesenseStatus(let result) = try result(from: await send(IPCRequest(method: method))) else { throw CoreClientError.invalidResponse }
        return result.typesense
    }
    public func routingStatus() async throws -> RouterStatus { guard case .routingStatus(let result) = try result(from: await send(IPCRequest(method: .routingStatus))) else { throw CoreClientError.invalidResponse }; return result.router }
    public func routingStart() async throws -> RouterStatus { guard case .routingStatus(let result) = try result(from: await send(IPCRequest(method: .routingStart))) else { throw CoreClientError.invalidResponse }; return result.router }
    public func routingStop() async throws -> RouterStatus { guard case .routingStatus(let result) = try result(from: await send(IPCRequest(method: .routingStop))) else { throw CoreClientError.invalidResponse }; return result.router }
    public func routeList() async throws -> [RouteIntent] { guard case .routeList(let result) = try result(from: await send(IPCRequest(method: .routeList))) else { throw CoreClientError.invalidResponse }; return result.routes }
    public func routeObservedList() async throws -> RouteObservedListResult { guard case .routeObservedList(let result) = try result(from: await send(IPCRequest(method: .routeObservedList))) else { throw CoreClientError.invalidResponse }; return result }
    public func routeAdd(_ intent: RouteIntent) async throws -> RouteIntent { guard case .routeMutation(let result) = try result(from: await send(IPCRequest(method: .routeAdd, params: .route(intent)))) else { throw CoreClientError.invalidResponse }; return result }
    public func routeRemove(_ id: RouteID) async throws -> [RouteIntent] { guard case .routeList(let result) = try result(from: await send(IPCRequest(method: .routeRemove, params: .routeRemove(.init(id: id))))) else { throw CoreClientError.invalidResponse }; return result.routes }
    public func routeAssociate(routeID: RouteID, projectID: ProjectID) async throws -> RouteProjectAssociationResult { guard case .routeAssociation(let result) = try result(from: await send(IPCRequest(method: .routeProjectAssociationAttach, params: .routeAssociation(.init(routeID: routeID, projectID: projectID))))) else { throw CoreClientError.invalidResponse }; return result }
    public func routePHPTargetUpdate(routeID: RouteID, projectID: ProjectID, expectedCurrentSocket: String) async throws -> RoutePHPTargetUpdateResult { guard case .routePHPTargetUpdate(let result) = try result(from: await send(IPCRequest(method: .routePHPTargetUpdate, params: .routePHPTargetUpdate(.init(routeID: routeID, projectID: projectID, expectedCurrentSocket: expectedCurrentSocket))))) else { throw CoreClientError.invalidResponse }; return result }
    public func localProxyList() async throws -> [LocalProxyWire] { guard case .localProxyList(let result) = try result(from: await send(IPCRequest(method: .localProxyList))) else { throw CoreClientError.invalidResponse }; return result.proxies }
    public func localProxyAdd(hostname: String, upstreamURL: String) async throws -> LocalProxyMutationResult { guard case .localProxyMutation(let result) = try result(from: await send(IPCRequest(method: .localProxyAdd, params: .localProxyCreate(.init(hostname: hostname, upstreamURL: upstreamURL))))) else { throw CoreClientError.invalidResponse }; return result }
    public func localProxyRemove(hostname: String) async throws -> [LocalProxyWire] { guard case .localProxyList(let result) = try result(from: await send(IPCRequest(method: .localProxyRemove, params: .localProxyRemove(.init(hostname: hostname))))) else { throw CoreClientError.invalidResponse }; return result.proxies }
    public func dnsStatus() async throws -> DNSStatus { guard case .dnsStatus(let result) = try result(from: await send(IPCRequest(method: .dnsStatus))) else { throw CoreClientError.invalidResponse }; return result.dns }
    public func dnsInstall(takeover: Bool = false) async throws -> DNSStatus { guard case .dnsStatus(let result) = try result(from: await send(IPCRequest(method: .dnsInstall, params: .dnsInstall(.init(takeover: takeover))))) else { throw CoreClientError.invalidResponse }; return result.dns }
    public func dnsRemove() async throws -> DNSStatus { guard case .dnsStatus(let result) = try result(from: await send(IPCRequest(method: .dnsRemove))) else { throw CoreClientError.invalidResponse }; return result.dns }
    public func tlsStatus() async throws -> TLSStatus { guard case .tlsStatus(let result) = try result(from: await send(IPCRequest(method: .tlsStatus))) else { throw CoreClientError.invalidResponse }; return result.tls }
    public func tlsInstall() async throws -> TLSStatus { guard case .tlsStatus(let result) = try result(from: await send(IPCRequest(method: .tlsInstall))) else { throw CoreClientError.invalidResponse }; return result.tls }
    public func tlsRemove() async throws -> TLSStatus { guard case .tlsStatus(let result) = try result(from: await send(IPCRequest(method: .tlsRemove))) else { throw CoreClientError.invalidResponse }; return result.tls }
    public func tlsTrustLocalCA() async throws -> TLSTrustResult { guard case .tlsTrust(let result) = try result(from: await send(IPCRequest(method: .tlsTrustLocalCA))) else { throw CoreClientError.invalidResponse }; return result.result }
    public func tlsRemoveLocalCATrust() async throws -> TLSTrustResult { guard case .tlsTrust(let result) = try result(from: await send(IPCRequest(method: .tlsRemoveLocalCATrust))) else { throw CoreClientError.invalidResponse }; return result.result }
    public func portsStatus() async throws -> StandardPortsStatus { guard case .portsStatus(let result) = try result(from: await send(IPCRequest(method: .portsStatus))) else { throw CoreClientError.invalidResponse }; return result.ports }
    public func portsInstall() async throws -> StandardPortsStatus { guard case .portsStatus(let result) = try result(from: await send(IPCRequest(method: .portsInstall))) else { throw CoreClientError.invalidResponse }; return result.ports }
    public func portsRemove() async throws -> StandardPortsStatus { guard case .portsStatus(let result) = try result(from: await send(IPCRequest(method: .portsRemove))) else { throw CoreClientError.invalidResponse }; return result.ports }
    public func logsCatalog() async throws -> [CoreLogEntry] { guard case .logsCatalog(let result) = try result(from: await send(IPCRequest(method: .logsCatalog))) else { throw CoreClientError.invalidResponse }; return result.logs }
    public func serviceInstances() async throws -> ServiceInstanceInventoryResult { guard case .serviceInstances(let result) = try result(from: await send(IPCRequest(method: .serviceInstances))) else { throw CoreClientError.invalidResponse }; return result }
    public func serviceInstanceLifecycle(_ request: ServiceInstanceLifecycleRequest) async throws -> ServiceInstanceLifecycleResult { guard case .serviceInstanceLifecycle(let result) = try result(from: await send(IPCRequest(method: .serviceInstanceLifecycle, params: .serviceInstanceLifecycle(request)))) else { throw CoreClientError.invalidResponse }; return result }
    public func serviceDataBackup(_ request: ServiceDataBackupRequest) async throws -> ServiceDataBackupResult { guard case .serviceDataBackup(let result) = try result(from: await send(IPCRequest(method: .serviceDataBackup, params: .serviceDataBackup(request)))) else { throw CoreClientError.invalidResponse }; return result }
    public func logsTail(id: String, lines: Int) async throws -> CoreLogTail { guard case .logsTail(let result) = try result(from: await send(IPCRequest(method: .logsTail, params: .logsTail(.init(id: id, lines: lines))))) else { throw CoreClientError.invalidResponse }; return result.tail }
    public func logsFollow(id: String, lines: Int, cursor: CoreLogCursor?) async throws -> CoreLogTail { guard case .logsTail(let result) = try result(from: await send(IPCRequest(method: .logsFollow, params: .logsTail(.init(id: id, lines: lines, cursor: cursor))))) else { throw CoreClientError.invalidResponse }; return result.tail }

    public func logsProjectSources(projectPath: String) async throws -> [CoreLogEntry] {
        guard case .projectLogs(let result) = try result(from: await send(IPCRequest(method: .logsProjectSources, params: .logsProjectSources(.init(projectPath: projectPath))))) else { throw CoreClientError.invalidResponse }
        return result.projectLogs
    }

    public func logsProjectSource(projectPath: String, relativePath: String) async throws -> CoreLogEntry {
        guard case .projectLogSource(let result) = try result(from: await send(IPCRequest(method: .logsProjectSource, params: .logsProjectSource(.init(projectPath: projectPath, relativePath: relativePath))))) else { throw CoreClientError.invalidResponse }
        return result.source
    }

    public func logsProjectTail(projectPath: String, relativePath: String, lines: Int) async throws -> CoreLogTail {
        guard case .logsTail(let result) = try result(from: await send(IPCRequest(method: .logsProjectTail, params: .logsProjectTail(.init(projectPath: projectPath, relativePath: relativePath, lines: lines))))) else { throw CoreClientError.invalidResponse }
        return result.tail
    }

    public func logsProjectFollow(projectPath: String, relativePath: String, lines: Int, cursor: CoreLogCursor?) async throws -> CoreLogTail {
        guard case .logsTail(let result) = try result(from: await send(IPCRequest(method: .logsProjectFollow, params: .logsProjectTail(.init(projectPath: projectPath, relativePath: relativePath, lines: lines, cursor: cursor))))) else { throw CoreClientError.invalidResponse }
        return result.tail
    }

    public func disconnect() async {
        connected = false
        await transport.disconnect()
    }

    private func send(_ request: IPCRequest) async throws -> IPCResponse {

        await acquireSendSlot()
        defer { releaseSendSlot() }
        do {
            let payload = try IPCCodec.encode(request)
            let frame = try FrameEncoder().encode(payload)
            try await transport.write(frame)

            while true {
                let data = try await transport.read()
                let frames = try decoder.append(data)
                for frame in frames {
                    let response = try IPCCodec.decode(IPCResponse.self, from: frame)
                    if response.id == request.id { return response }
                }
            }
        } catch let error as CoreTransportError {
            connected = false
            await transport.disconnect()
            if case .unavailable = error { throw CoreClientError.coreUnavailable }
            throw error
        } catch is DecodingError {
            throw CoreClientError.invalidResponse
        } catch is IPCModelError {
            throw CoreClientError.invalidResponse
        }
    }

    private func acquireSendSlot() async {
        if !sendInFlight {
            sendInFlight = true
            return
        }
        await withCheckedContinuation { continuation in
            sendWaiters.append(continuation)
        }
    }

    private func releaseSendSlot() {
        if sendWaiters.isEmpty {
            sendInFlight = false
        } else {
            sendWaiters.removeFirst().resume()
        }
    }

    private func result(from response: IPCResponse) throws -> ResponseResult {
        if let error = response.error { throw map(error) }
        guard let result = response.result else { throw CoreClientError.invalidResponse }
        return result
    }

    private func map(_ error: IPCErrorPayload) -> CoreClientError {
        if error.code == .protocolIncompatible,
           let details = error.details,
           let client = Int(details["clientProtocolVersion"] ?? ""),
           let core = Int(details["coreProtocolVersion"] ?? "") {
            return .protocolIncompatible(client: client, core: core)
        }
        if error.code == .coreIncompatible { return .coreIncompatible(reason: error.message) }
        return .remote(error)
    }
}
