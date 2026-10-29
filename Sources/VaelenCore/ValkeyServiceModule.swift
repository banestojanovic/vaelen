import Foundation
import Darwin

public enum ValkeyServiceError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {
    case unsupportedPackage
    case invalidPackage(String)
    case missingInstance
    case existingInstanceMismatch
    case nonemptyDataDirectory
    case invalidDataDirectory
    case recoveryRequired
    case portConflict(Int)
    case processIdentityMismatch
    case processFailure(String)
    case runningOrClaimed
    case updateSourceUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedPackage: "Valkey package valkey-9.1.2 is unavailable."
        case .invalidPackage(let reason): "Valkey package validation failed: \(reason)"
        case .missingInstance: "The named Valkey instance does not exist."
        case .existingInstanceMismatch: "The named Valkey instance already exists with different settings."
        case .nonemptyDataDirectory: "The Valkey data directory is not empty; existing files were preserved."
        case .invalidDataDirectory: "The Valkey data directory is missing or unsafe; existing files were preserved."
        case .recoveryRequired: "The Valkey data directory has an RDB snapshot but no append-only manifest. The snapshot was left untouched; restore the append-only files or handle recovery explicitly."
        case .portConflict(let port): "Loopback port \(port) is already in use."
        case .processIdentityMismatch: "The Valkey process identity could not be verified; it was left untouched."
        case .processFailure(let reason): reason
        case .runningOrClaimed: "The Valkey instance must be stopped and unclaimed before removal."
        case .updateSourceUnavailable(let reason): "The Valkey update source is not safe to copy: \(reason)"
        }
    }

    public var description: String { errorDescription ?? "Valkey operation failed." }
}

public struct ValkeyServiceStatus: Equatable, Sendable {
    public let record: ServiceInstanceRecord?
    public let health: String
    public let pid: Int32?
    public let queryOutput: String?
}

public final class ValkeyServiceModule: @unchecked Sendable {
    public static let packageIdentifier = "valkey-9.1.2"
    private let layout: VaelenFilesystemLayout
    private let repository: ServiceInstanceRepository
    private let packageSource: URL
    private let shutdownTimeout: TimeInterval
    private let manager = FileManager.default
    private let lock = NSRecursiveLock()
    private var ownedProcesses: [String: Process] = [:]

    public init(layout: VaelenFilesystemLayout, repository: ServiceInstanceRepository, packageRoot: URL? = nil, shutdownTimeout: TimeInterval = 10) {
        self.layout = layout
        self.repository = repository
        self.packageSource = (packageRoot ?? layout.valkeyPackagesDirectoryURL.appendingPathComponent(Self.packageIdentifier, isDirectory: true)).resolvingSymlinksInPath().standardizedFileURL
        self.shutdownTimeout = shutdownTimeout
    }

    /// Converts update work left by a previous Core lifetime to a durable,
    /// fail-closed state without starting or signalling any service process.
    public func recoverInterruptedUpdates() throws -> [ValkeyUpdateOperation] {
        lock.lock(); defer { lock.unlock() }
        let pending = try repository.unfinishedValkeyUpdates()
        var recovered = [ValkeyUpdateOperation]()
        for operation in pending where operation.phase != .recoveryRequired {
            let evidence = operation.targetProcessEvidence ?? (try? Data(contentsOf: instancePaths(operation.target.id).evidence))
            let interrupted = try ValkeyUpdateOperation(id: operation.id, source: operation.source, target: operation.target,
                recoveryBundlePath: operation.recoveryBundlePath, recoveryBundleSHA256: operation.recoveryBundleSHA256,
                copiedDataSHA256: operation.copiedDataSHA256, targetProcessEvidence: evidence,
                probeResults: operation.probeResults, phase: .recoveryRequired,
                failure: "Core restarted while the update was in phase \(operation.phase.rawValue); explicit recovery is required.",
                createdAt: operation.createdAt)
            try repository.advanceValkeyUpdate(interrupted, expectedPhase: operation.phase)
            recovered.append(interrupted)
        }
        return recovered
    }

    public static func availableLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw ValkeyServiceError.processFailure("Could not allocate a loopback socket.") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw ValkeyServiceError.processFailure("Could not reserve a loopback port.") }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let read = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard read == 0 else { throw ValkeyServiceError.processFailure("Could not read the reserved loopback port.") }
        return Int(UInt16(bigEndian: actual.sin_port))
    }

    public func create(id: ServiceInstanceID, port: Int) throws -> ServiceInstanceRecord {
        lock.lock(); defer { lock.unlock() }
        guard id.kind == .valkey, (1...65535).contains(port) else { throw SQLiteStateError.invalidRecord }
        _ = try validatedPackage()
        let paths = instancePaths(id)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: Self.packageIdentifier, endpoint: .valkey(port: port), dataDirectory: paths.data.path)
        if let existing = try repository.instance(id) {
            guard existing == record else { throw ValkeyServiceError.existingInstanceMismatch }
            try repository.saveManuallyClaimedInstance(existing)
            return existing
        }
        try manager.createDirectory(at: paths.root, withIntermediateDirectories: true)
        if manager.fileExists(atPath: paths.data.path) {
            let contents = try manager.contentsOfDirectory(atPath: paths.data.path)
            guard contents.isEmpty else { throw ValkeyServiceError.nonemptyDataDirectory }
        } else {
            try manager.createDirectory(at: paths.data, withIntermediateDirectories: true)
        }
        try repository.saveManuallyClaimedInstance(record)
        return record
    }

    public func status(id: ServiceInstanceID) throws -> ValkeyServiceStatus {
        lock.lock(); defer { lock.unlock() }
        return try statusLocked(id: id, permittingUpdateOperationID: nil)
    }

    private func statusLocked(id: ServiceInstanceID, permittingUpdateOperationID: UUID?) throws -> ValkeyServiceStatus {
        guard let record = try repository.instance(id) else { return ValkeyServiceStatus(record: nil, health: "not-created", pid: nil, queryOutput: nil) }
        if let update = try pendingUpdateTouching(id), update.id != permittingUpdateOperationID {
            return ValkeyServiceStatus(record: record, health: "update-in-progress", pid: nil, queryOutput: nil)
        }
        guard let evidence = readEvidence(id) else {
            guard dataDirectoryIsReady(record, id: id) else { return ValkeyServiceStatus(record: record, health: "data-directory-invalid", pid: nil, queryOutput: nil) }
            if hasSnapshotWithoutAppendOnlyManifest(id) { return ValkeyServiceStatus(record: record, health: "recovery-required", pid: nil, queryOutput: nil) }
            return ValkeyServiceStatus(record: record, health: portIsFree(record.endpoint.portNumbers.first) ? "stopped" : "identity-unverified", pid: nil, queryOutput: nil)
        }
        guard processExists(evidence.pid) else {
            try? manager.removeItem(at: instancePaths(id).evidence)
            guard dataDirectoryIsReady(record, id: id) else { return ValkeyServiceStatus(record: record, health: "data-directory-invalid", pid: nil, queryOutput: nil) }
            return ValkeyServiceStatus(record: record, health: hasSnapshotWithoutAppendOnlyManifest(id) ? "recovery-required" : "stopped", pid: nil, queryOutput: nil)
        }
        guard processMatches(evidence, record: record) else { return ValkeyServiceStatus(record: record, health: "identity-unverified", pid: evidence.pid, queryOutput: nil) }
        guard let package = try? validatedPackage(for: record.packageIdentifier), package.appendingPathComponent("bin/valkey-cli").path == evidence.cliPath else {
            return ValkeyServiceStatus(record: record, health: "identity-unverified", pid: evidence.pid, queryOutput: nil)
        }
        let cli = package.appendingPathComponent("bin/valkey-cli")
        let args = ["-h", "127.0.0.1", "-p", "\(record.endpoint.portNumbers.first)", "--raw"]
        let info = try? run(cli, args + ["INFO", "server"], timeout: 8)
        let directory = try? run(cli, args + ["CONFIG", "GET", "dir"], timeout: 8)
        let output = info?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let values = directory?.output.split(whereSeparator: \.isNewline).map(String.init) ?? []
        let infoLines = output.split(whereSeparator: \.isNewline).map(String.init)
        let version = infoLines.first(where: { $0.hasPrefix("valkey_version:") }).map { $0.dropFirst("valkey_version:".count) }
        let expectedPort = record.endpoint.portNumbers.first
        guard info?.status == 0, directory?.status == 0, version.map(String.init) == Self.version(from: record.packageIdentifier), infoLines.contains("tcp_port:\(expectedPort)"), infoLines.contains(where: { $0.contains("bind=127.0.0.1,port=\(expectedPort)") }), infoLines.contains("process_id:\(evidence.pid)"), values.count >= 2, values[0] == "dir",
              URL(fileURLWithPath: values[1]).standardizedFileURL.path == URL(fileURLWithPath: record.dataDirectory).standardizedFileURL.path else {
            return ValkeyServiceStatus(record: record, health: "unhealthy", pid: evidence.pid, queryOutput: output)
        }
        return ValkeyServiceStatus(record: record, health: "healthy", pid: evidence.pid, queryOutput: output)
    }

    /// Reports whether an explicit backup or restore may safely inspect this
    /// instance. Unlike `status`, this always checks the endpoint and rejects
    /// any process evidence, including stale evidence that needs reconciliation.
    public func backupReadiness(id: ServiceInstanceID) throws -> ValkeyServiceStatus {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { return ValkeyServiceStatus(record: nil, health: "not-created", pid: nil, queryOutput: nil) }
        guard dataDirectoryIsReady(record, id: id) else { return ValkeyServiceStatus(record: record, health: "data-directory-invalid", pid: nil, queryOutput: nil) }
        var evidenceInfo = stat()
        let evidenceLookup = lstat(instancePaths(id).evidence.path, &evidenceInfo)
        let evidenceLookupError = errno
        guard evidenceLookup != 0, evidenceLookupError == ENOENT, portIsFree(record.endpoint.portNumbers.first) else {
            return ValkeyServiceStatus(record: record, health: "identity-unverified", pid: nil, queryOutput: nil)
        }
        let health = hasSnapshotWithoutAppendOnlyManifest(id) ? "recovery-required" : "stopped"
        return ValkeyServiceStatus(record: record, health: health, pid: nil, queryOutput: nil)
    }

    public func prepareUpdate(sourceID: ServiceInstanceID, targetID: ServiceInstanceID, targetPackageIdentifier: String, targetPort: Int, recoveryBundleURL: URL) throws -> ValkeyUpdatePreparation {
        lock.lock(); defer { lock.unlock() }
        guard sourceID.kind == .valkey, targetID.kind == .valkey, sourceID != targetID,
              targetPackageIdentifier == "valkey-9.1.3", (1...65535).contains(targetPort) else {
            throw ValkeyServiceError.updateSourceUnavailable("the requested identities or exact target package are unsupported")
        }
        guard let source = try repository.instance(sourceID) else { throw ValkeyServiceError.missingInstance }
        guard source.packageIdentifier == Self.packageIdentifier else { throw ValkeyServiceError.invalidPackage("the source record is not the exact \(Self.packageIdentifier) package") }
        let readiness = try backupReadiness(id: sourceID)
        guard readiness.record == source, readiness.health == "stopped" else {
            throw ValkeyServiceError.updateSourceUnavailable("source health is \(readiness.health); a stopped source without process evidence is required")
        }
        _ = try validatedPackage(for: source.packageIdentifier)
        _ = try validatedPackage(for: targetPackageIdentifier)
        guard portIsFree(targetPort) else { throw ValkeyServiceError.portConflict(targetPort) }

        let targetPaths = instancePaths(targetID)
        guard try repository.instance(targetID) == nil,
              !pathExistsIncludingSymlink(targetPaths.root) else {
            throw ValkeyServiceError.updateSourceUnavailable("the target identity or data path already exists")
        }

        let requestedBundle = recoveryBundleURL.standardizedFileURL
        let resolvedParent = requestedBundle.deletingLastPathComponent().resolvingSymlinksInPath().standardizedFileURL
        let parentValues = try resolvedParent.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard requestedBundle.isFileURL, requestedBundle.path.hasPrefix("/"), parentValues.isDirectory == true,
              parentValues.isSymbolicLink != true else {
            throw ValkeyServiceError.updateSourceUnavailable("the recovery bundle parent must be an existing local directory")
        }
        let bundleURL = resolvedParent.appendingPathComponent(requestedBundle.lastPathComponent, isDirectory: true)
        guard !pathExistsIncludingSymlink(bundleURL) else { throw ServiceDataBackupError.existingDestination }

        let target = try ServiceInstanceRecord(id: targetID, packageIdentifier: targetPackageIdentifier, endpoint: .valkey(port: targetPort), dataDirectory: targetPaths.data.path)
        let operation = try ValkeyUpdateOperation(source: source, target: target, recoveryBundlePath: bundleURL.path)
        let claims = try repository.claims(for: sourceID)
        try repository.beginValkeyUpdate(operation)

        let backup: ServiceDataBackupInspection
        do {
            backup = try ServiceDataBackupStore.create(from: URL(fileURLWithPath: source.dataDirectory, isDirectory: true), at: bundleURL, engine: "valkey", instance: sourceID.name.value, packageIdentifier: source.packageIdentifier)
            guard backup.manifest.engine == "valkey", backup.manifest.instance == sourceID.name.value,
                  backup.manifest.packageIdentifier == source.packageIdentifier else { throw ServiceDataBackupError.identityMismatch }
        } catch {
            let failed = try ValkeyUpdateOperation(id: operation.id, source: source, target: target, recoveryBundlePath: bundleURL.path, phase: .failed, failure: String(describing: error), createdAt: operation.createdAt)
            try? repository.advanceValkeyUpdate(failed, expectedPhase: .prepared)
            throw error
        }
        let backedUp = try ValkeyUpdateOperation(id: operation.id, source: source, target: target, recoveryBundlePath: bundleURL.path, recoveryBundleSHA256: backup.bundleSHA256, phase: .backupReady, createdAt: operation.createdAt)
        try repository.advanceValkeyUpdate(backedUp, expectedPhase: .prepared)
        return ValkeyUpdatePreparation(operation: backedUp, recoveryBundle: backup, sourceClaims: claims)
    }

    /// Copies a prepared source-version recovery bundle into a distinct target.
    /// The target remains unclaimed and is not started or promoted here.
    public func materializeUpdateTarget(operationID: UUID) throws -> ValkeyUpdateOperation {
        lock.lock(); defer { lock.unlock() }
        guard let operation = try repository.valkeyUpdate(id: operationID), operation.phase == .backupReady,
              let bundleDigest = operation.recoveryBundleSHA256 else {
            throw ValkeyServiceError.updateSourceUnavailable("the update is not waiting for target materialization")
        }
        guard try repository.instance(operation.source.id) == operation.source else {
            throw ValkeyServiceError.updateSourceUnavailable("the source identity changed after backup preparation")
        }
        let readiness = try backupReadiness(id: operation.source.id)
        guard readiness.record == operation.source, readiness.health == "stopped" else {
            throw ValkeyServiceError.updateSourceUnavailable("source health is \(readiness.health); a stopped source without process evidence is required")
        }
        let targetPort = operation.target.endpoint.portNumbers.first
        guard portIsFree(targetPort) else { throw ValkeyServiceError.portConflict(targetPort) }
        guard try repository.instances().allSatisfy({ $0.id == operation.source.id || $0.endpoint.portNumbers.first != targetPort }) else {
            throw ValkeyServiceError.updateSourceUnavailable("the target port was claimed by another catalogued service after preparation")
        }
        _ = try validatedPackage(for: operation.target.packageIdentifier)
        let bundleURL = URL(fileURLWithPath: operation.recoveryBundlePath, isDirectory: true)
        let inspection = try ServiceDataBackupStore.verify(bundleURL)
        guard inspection.bundleSHA256 == bundleDigest, inspection.manifest.engine == "valkey",
              inspection.manifest.instance == operation.source.id.name.value,
              inspection.manifest.packageIdentifier == operation.source.packageIdentifier else { throw ServiceDataBackupError.identityMismatch }
        let paths = instancePaths(operation.target.id)
        guard try repository.instance(operation.target.id) == nil, !pathExistsIncludingSymlink(paths.root) else {
            throw ValkeyServiceError.updateSourceUnavailable("the target identity or data path already exists")
        }

        let creating = try ValkeyUpdateOperation(id: operation.id, source: operation.source, target: operation.target,
            recoveryBundlePath: operation.recoveryBundlePath, recoveryBundleSHA256: bundleDigest,
            phase: .targetCreated, createdAt: operation.createdAt)
        try repository.advanceValkeyUpdate(creating, expectedPhase: .backupReady)
        do {
            try manager.createDirectory(at: paths.root, withIntermediateDirectories: false)
            let staging = paths.root.appendingPathComponent(".data-staging-\(operation.id.uuidString)", isDirectory: true)
            _ = try ServiceDataBackupStore.restoreData(from: bundleURL, to: staging, expectedEngine: "valkey",
                expectedInstance: operation.source.id.name.value, expectedPackage: operation.source.packageIdentifier)
            try manager.moveItem(at: staging, to: paths.data)
            let copiedDigest = try ServiceDataBackupStore.digestTree(paths.data)
            guard copiedDigest == inspection.dataTreeSHA256 else { throw ServiceDataBackupError.targetChanged }
            try repository.saveUpdateTarget(operation.target)
            let copied = try ValkeyUpdateOperation(id: operation.id, source: operation.source, target: operation.target,
                recoveryBundlePath: operation.recoveryBundlePath, recoveryBundleSHA256: bundleDigest,
                copiedDataSHA256: copiedDigest, phase: .dataCopied, createdAt: operation.createdAt)
            try repository.advanceValkeyUpdate(copied, expectedPhase: .targetCreated)
            return copied
        } catch {
            let interrupted = try ValkeyUpdateOperation(id: operation.id, source: operation.source, target: operation.target,
                recoveryBundlePath: operation.recoveryBundlePath, recoveryBundleSHA256: bundleDigest,
                phase: .recoveryRequired, failure: String(describing: error), createdAt: operation.createdAt)
            try? repository.advanceValkeyUpdate(interrupted, expectedPhase: .targetCreated)
            throw error
        }
    }

    /// Starts only the target named by a copied update operation and verifies
    /// exact package health plus caller-selected key/value equality probes.
    public func startAndVerifyUpdateTarget(operationID: UUID, probes: [ValkeyUpdateProbe]) throws -> ValkeyUpdateOperation {
        lock.lock(); defer { lock.unlock() }
        guard !probes.isEmpty, Set(probes.map(\.key)).count == probes.count else {
            throw ValkeyServiceError.updateSourceUnavailable("at least one unique caller-selected key/value probe is required")
        }
        guard let operation = try repository.valkeyUpdate(id: operationID), operation.phase == .dataCopied,
              let bundleDigest = operation.recoveryBundleSHA256, let copiedDigest = operation.copiedDataSHA256 else {
            throw ValkeyServiceError.updateSourceUnavailable("the update target is not ready for explicit verification")
        }
        guard try repository.instance(operation.source.id) == operation.source,
              try repository.instance(operation.target.id) == operation.target else {
            throw ValkeyServiceError.updateSourceUnavailable("source or target identity changed after data copy")
        }
        let sourceReadiness = try backupReadiness(id: operation.source.id)
        guard sourceReadiness.health == "stopped", sourceReadiness.record == operation.source else {
            throw ValkeyServiceError.updateSourceUnavailable("source health is \(sourceReadiness.health); a stopped source is required")
        }
        let backup = try ServiceDataBackupStore.verify(URL(fileURLWithPath: operation.recoveryBundlePath, isDirectory: true))
        guard backup.bundleSHA256 == bundleDigest, backup.manifest.instance == operation.source.id.name.value,
              backup.manifest.packageIdentifier == operation.source.packageIdentifier else { throw ServiceDataBackupError.identityMismatch }
        let targetData = URL(fileURLWithPath: operation.target.dataDirectory, isDirectory: true)
        guard try ServiceDataBackupStore.digestTree(targetData) == copiedDigest,
              copiedDigest == backup.dataTreeSHA256 else { throw ServiceDataBackupError.targetChanged }
        let targetPort = operation.target.endpoint.portNumbers.first
        guard portIsFree(targetPort) else { throw ValkeyServiceError.portConflict(targetPort) }
        guard try repository.instances().allSatisfy({ $0.id == operation.source.id || $0.id == operation.target.id || $0.endpoint.portNumbers.first != targetPort }) else {
            throw ValkeyServiceError.updateSourceUnavailable("the target port is claimed by another catalogued service")
        }

        var results = [ValkeyUpdateProbeResult]()
        var recordedEvidence: Data?
        var launchedTarget = false
        do {
            try startLocked(id: operation.target.id, updateOperationID: operation.id, onLaunch: { launchedTarget = true })
            recordedEvidence = try Data(contentsOf: instancePaths(operation.target.id).evidence)
            let started = try ValkeyUpdateOperation(id: operation.id, source: operation.source, target: operation.target,
                recoveryBundlePath: operation.recoveryBundlePath, recoveryBundleSHA256: bundleDigest,
                copiedDataSHA256: copiedDigest, targetProcessEvidence: recordedEvidence,
                phase: .targetStarted, createdAt: operation.createdAt)
            try repository.advanceValkeyUpdate(started, expectedPhase: .dataCopied)
            let package = try validatedPackage(for: operation.target.packageIdentifier)
            let cli = package.appendingPathComponent("bin/valkey-cli")
            let script = "local v=redis.call('GET',KEYS[1]); if v==ARGV[1] then return '1' else return '0' end"
            for probe in probes {
                let result = try run(cli, ["-h", "127.0.0.1", "-p", "\(targetPort)", "--raw", "EVAL", script, "1", probe.key, probe.expectedValue], timeout: 8)
                let matched = result.status == 0 && result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "1"
                results.append(ValkeyUpdateProbeResult(key: probe.key, matched: matched))
                guard matched else { throw ValkeyServiceError.updateSourceUnavailable("caller-selected Valkey data probe failed for key \(probe.key)") }
            }
            let verified = try ValkeyUpdateOperation(id: operation.id, source: operation.source, target: operation.target,
                recoveryBundlePath: operation.recoveryBundlePath, recoveryBundleSHA256: bundleDigest,
                copiedDataSHA256: copiedDigest, targetProcessEvidence: recordedEvidence,
                probeResults: results, phase: .verified, createdAt: operation.createdAt)
            try repository.advanceValkeyUpdate(verified, expectedPhase: .targetStarted)
            return verified
        } catch {
            var failure = String(describing: error)
            let diskEvidence = try? Data(contentsOf: instancePaths(operation.target.id).evidence)
            if launchedTarget {
                do { try stopUpdateProcessIfOwned(operation.target.id) }
                catch { failure += "; verified target process could not be stopped: \(error)" }
            }
            let current = try? repository.valkeyUpdate(id: operation.id)
            let evidence = current?.targetProcessEvidence ?? recordedEvidence ?? diskEvidence
            let failed = try ValkeyUpdateOperation(id: operation.id, source: operation.source, target: operation.target,
                recoveryBundlePath: operation.recoveryBundlePath, recoveryBundleSHA256: bundleDigest,
                copiedDataSHA256: copiedDigest, targetProcessEvidence: evidence, probeResults: results,
                phase: .recoveryRequired, failure: failure, createdAt: operation.createdAt)
            try? repository.advanceValkeyUpdate(failed, expectedPhase: current?.phase ?? .dataCopied)
            throw error
        }
    }

    public func start(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        try startLocked(id: id, updateOperationID: nil)
    }

    private func startLocked(id: ServiceInstanceID, updateOperationID: UUID?, onLaunch: (() -> Void)? = nil) throws {
        guard let record = try repository.instance(id) else { throw ValkeyServiceError.missingInstance }
        if let update = try pendingUpdateTouching(id), update.id != updateOperationID {
            throw ValkeyServiceError.updateSourceUnavailable("an unfinished update operation must be explicitly resumed or resolved before start")
        }
        if let status = try? statusLocked(id: id, permittingUpdateOperationID: updateOperationID), status.health == "healthy" { return }
        if let evidence = readEvidence(id), processExists(evidence.pid) { throw ValkeyServiceError.processIdentityMismatch }
        guard dataDirectoryIsReady(record, id: id) else { throw ValkeyServiceError.invalidDataDirectory }
        guard !hasSnapshotWithoutAppendOnlyManifest(id) else { throw ValkeyServiceError.recoveryRequired }
        let package = try validatedPackage(for: record.packageIdentifier)
        let port = record.endpoint.portNumbers.first
        guard portIsFree(port) else { throw ValkeyServiceError.portConflict(port) }
        let paths = instancePaths(id)
        try manager.createDirectory(at: paths.runtime, withIntermediateDirectories: true)
        try manager.createDirectory(at: paths.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: paths.log.path) { manager.createFile(atPath: paths.log.path, contents: nil) }
        let log = try FileHandle(forWritingTo: paths.log)
        try log.seekToEnd()
        let server = Process(); server.executableURL = package.appendingPathComponent("bin/valkey-server")
        server.arguments = ["--dir", paths.data.path, "--bind", "127.0.0.1", "--port", "\(port)", "--save", "900", "1", "--appendonly", "yes", "--appendfilename", "appendonly.aof", "--dbfilename", "dump.rdb", "--daemonize", "no"]
        server.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": layout.rootURL.path, "LC_ALL": "C", "TZ": "UTC"]
        server.standardOutput = log; server.standardError = log
        try server.run()
        let pid = server.processIdentifier
        onLaunch?()
        let identityDeadline = Date().addingTimeInterval(5)
        var identity: (startedAt: String, executable: String, command: String)?
        while Date() < identityDeadline {
            identity = processIdentity(pid)
            if identity != nil { break }
            usleep(20_000)
        }
        guard let identity, canonicalPath(identity.executable) == canonicalPath(package.appendingPathComponent("bin/valkey-server").path) else {
            if server.isRunning { server.terminate(); server.waitUntilExit() }
            let logText = (try? String(contentsOf: paths.log, encoding: .utf8)) ?? ""
            throw ValkeyServiceError.processFailure("Valkey process identity did not match after start. pid=\(pid) observed=\(String(describing: identity)) expected=\(package.appendingPathComponent("bin/valkey-server").path) log=\(logText)")
        }
        let evidence = ProcessEvidence(pid: pid, startedAt: identity.startedAt, executable: identity.executable, command: identity.command, dataDirectory: paths.data.path, port: port, cliPath: package.appendingPathComponent("bin/valkey-cli").path)
        do {
            try JSONEncoder().encode(evidence).write(to: paths.evidence, options: .atomic)
        } catch {
            if server.isRunning { server.terminate(); server.waitUntilExit() }
            throw ValkeyServiceError.processFailure("Could not publish Valkey process evidence; the directly launched child was stopped.")
        }
        ownedProcesses[id.name.value] = server
        let deadline = Date().addingTimeInterval(15)
        var lastStatus: ValkeyServiceStatus?
        while Date() < deadline {
            do { lastStatus = try statusLocked(id: id, permittingUpdateOperationID: updateOperationID) }
            catch { throw ValkeyServiceError.processFailure("Valkey health observation failed: \(error); process evidence was retained.") }
            if lastStatus?.health == "healthy" { return }
            usleep(100_000)
        }
        throw ValkeyServiceError.processFailure("Valkey started but did not pass its exact data-directory and version health check (\(lastStatus?.health ?? "no status")): \(lastStatus?.queryOutput ?? "no query output"); process evidence was retained.")
    }

    public func stop(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { throw ValkeyServiceError.missingInstance }
        guard let evidence = readEvidence(id) else {
            guard portIsFree(record.endpoint.portNumbers.first) else { throw ValkeyServiceError.processIdentityMismatch }
            return
        }
        guard processExists(evidence.pid) else {
            try? manager.removeItem(at: instancePaths(id).evidence)
            ownedProcesses.removeValue(forKey: id.name.value)
            return
        }
        guard processMatches(evidence, record: record), try status(id: id).health == "healthy" else { throw ValkeyServiceError.processIdentityMismatch }
        guard kill(evidence.pid, SIGTERM) == 0 || errno == ESRCH else { throw ValkeyServiceError.processFailure("Valkey graceful shutdown signal failed; process evidence and data were retained.") }
        let deadline = Date().addingTimeInterval(shutdownTimeout)
        while Date() < deadline && processExists(evidence.pid) { usleep(50_000) }
        guard !processExists(evidence.pid) else { throw ValkeyServiceError.processFailure("Valkey did not stop before the deadline; process evidence and data were retained.") }
        ownedProcesses.removeValue(forKey: id.name.value)
        try? manager.removeItem(at: instancePaths(id).evidence)
    }

    private func stopUpdateProcessIfOwned(_ id: ServiceInstanceID) throws {
        guard let record = try repository.instance(id), let evidence = readEvidence(id) else { return }
        guard processExists(evidence.pid) else {
            try? manager.removeItem(at: instancePaths(id).evidence)
            ownedProcesses.removeValue(forKey: id.name.value)
            return
        }
        guard processMatches(evidence, record: record) else { throw ValkeyServiceError.processIdentityMismatch }
        guard kill(evidence.pid, SIGTERM) == 0 || errno == ESRCH else { throw ValkeyServiceError.processFailure("Verified Valkey update target could not be signalled; evidence and data were retained.") }
        let deadline = Date().addingTimeInterval(shutdownTimeout)
        while Date() < deadline && processExists(evidence.pid) { usleep(50_000) }
        guard !processExists(evidence.pid) else { throw ValkeyServiceError.processFailure("Verified Valkey update target did not stop; evidence and data were retained.") }
        ownedProcesses.removeValue(forKey: id.name.value)
        try? manager.removeItem(at: instancePaths(id).evidence)
    }

    public func remove(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { throw ValkeyServiceError.missingInstance }
        guard try !updateOperationTouches(id) else { throw ValkeyServiceError.updateSourceUnavailable("an unfinished update operation must be explicitly resolved before removal") }
        let health = try status(id: id).health
        guard (health == "stopped" || health == "data-directory-invalid"),
              portIsFree(record.endpoint.portNumbers.first) else { throw ValkeyServiceError.runningOrClaimed }
        do { try repository.removeStoppedInstance(id) }
        catch { throw ValkeyServiceError.runningOrClaimed }
        _ = record
    }

    private struct ProcessEvidence: Codable {
        let pid: Int32
        let startedAt: String
        let executable: String
        let command: String
        let dataDirectory: String
        let port: Int
        let cliPath: String
    }
    private struct Paths {
        let root: URL; let data: URL; let runtime: URL; let log: URL; let evidence: URL
    }
    private func instancePaths(_ id: ServiceInstanceID) -> Paths {
        let root = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true)
        let runtime = layout.rootURL.appendingPathComponent("runtime/valkey/\(id.name.value)", isDirectory: true)
        return Paths(root: root, data: root.appendingPathComponent("data", isDirectory: true), runtime: runtime, log: layout.logsDirectoryURL.appendingPathComponent("valkey/\(id.name.value).log"), evidence: runtime.appendingPathComponent("process.json"))
    }
    private func dataDirectoryIsReady(_ record: ServiceInstanceRecord, id: ServiceInstanceID) -> Bool {
        let data = instancePaths(id).data
        guard URL(fileURLWithPath: record.dataDirectory).standardizedFileURL.path == data.standardizedFileURL.path,
              let values = try? data.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return false }
        return true
    }
    private func hasSnapshotWithoutAppendOnlyManifest(_ id: ServiceInstanceID) -> Bool {
        let data = instancePaths(id).data
        guard manager.fileExists(atPath: data.appendingPathComponent("dump.rdb").path) else { return false }
        let appendOnlyDirectory = data.appendingPathComponent("appendonlydir", isDirectory: true)
        guard let values = try? appendOnlyDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return true }
        return !manager.fileExists(atPath: appendOnlyDirectory.appendingPathComponent("appendonly.aof.manifest").path)
    }
    private func validatedPackage() throws -> URL { try validatedPackage(for: Self.packageIdentifier) }

    private func validatedPackage(for identifier: String) throws -> URL {
        guard let version = Self.version(from: identifier) else { throw ValkeyServiceError.invalidPackage("unsupported Valkey package identity") }
        let root = packageSource.lastPathComponent == identifier ? packageSource : layout.valkeyPackagesDirectoryURL.appendingPathComponent(identifier, isDirectory: true)
        if isExecutable(root.appendingPathComponent("bin/valkey-server")), isExecutable(root.appendingPathComponent("bin/valkey-cli")) {
            guard root.lastPathComponent == identifier,
                  (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw ValkeyServiceError.invalidPackage("package root must be the exact \(identifier) directory") }
            let observed = try? run(root.appendingPathComponent("bin/valkey-server"), ["--version"], timeout: 3)
            let reportedTokens = (observed?.output ?? "").split(whereSeparator: \.isWhitespace)
            guard observed?.status == 0, reportedTokens.contains("v=\(version)") else { throw ValkeyServiceError.invalidPackage("unexpected Valkey executable version for \(identifier)") }
            return root
        }
        throw ValkeyServiceError.unsupportedPackage
    }

    private static func version(from identifier: String) -> String? {
        guard identifier.hasPrefix("valkey-"), identifier.count > "valkey-".count else { return nil }
        let version = String(identifier.dropFirst("valkey-".count))
        guard version.split(separator: ".").count == 3, version.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return version
    }

    private func pendingUpdateTouching(_ id: ServiceInstanceID) throws -> ValkeyUpdateOperation? {
        try repository.unfinishedValkeyUpdates().first { $0.source.id == id || $0.target.id == id }
    }

    private func updateOperationTouches(_ id: ServiceInstanceID) throws -> Bool {
        try pendingUpdateTouching(id) != nil
    }

    private func isExecutable(_ url: URL) -> Bool { manager.isExecutableFile(atPath: url.path) }
    private func pathExistsIncludingSymlink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }
    private func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) throws -> (status: Int32, output: String) {
        try manager.createDirectory(at: layout.cacheDirectoryURL.appendingPathComponent("valkey-command-logs", isDirectory: true), withIntermediateDirectories: true)
        let logURL = layout.cacheDirectoryURL.appendingPathComponent("valkey-command-logs", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let fd = open(logURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { throw ValkeyServiceError.processFailure("Could not create a private command log.") }
        close(fd)
        defer { try? manager.removeItem(at: logURL) }
        var actions: posix_spawn_file_actions_t? = nil
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ValkeyServiceError.processFailure("Could not initialize command output redirection.") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        _ = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, logURL.path, O_WRONLY | O_APPEND, 0o600)
        _ = posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)
        var argv: [UnsafeMutablePointer<CChar>?] = ([executable.path] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable.path, &actions, nil, &argv, environ)
        guard spawnResult == 0 else { throw ValkeyServiceError.processFailure("Could not launch command \(executable.path): \(spawnResult)") }
        let deadline = Date().addingTimeInterval(timeout)
        var waitStatus: Int32 = 0
        while true {
            let waited = waitpid(pid, &waitStatus, WNOHANG)
            if waited == pid { break }
            if waited < 0 {
                if errno == EINTR { continue }
                throw ValkeyServiceError.processFailure("Could not observe command exit: \(executable.path)")
            }
            if Date() >= deadline {
                _ = kill(pid, SIGTERM)
                let terminationDeadline = Date().addingTimeInterval(1)
                repeat {
                    let reaped = waitpid(pid, &waitStatus, WNOHANG)
                    if reaped == pid { break }
                    if reaped < 0 && errno != EINTR { break }
                    usleep(20_000)
                } while Date() < terminationDeadline
                if waitpid(pid, &waitStatus, WNOHANG) == 0 { _ = kill(pid, SIGKILL); _ = waitpid(pid, &waitStatus, 0) }
                throw ValkeyServiceError.processFailure("Command timed out: \(executable.path)")
            }
            usleep(20_000)
        }
        let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let code = (waitStatus & 0x7f) == 0 ? (waitStatus >> 8) & 0xff : 128 + (waitStatus & 0x7f)
        return (code, output)
    }
    private func portIsFree(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return false }; defer { close(fd) }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian); address.sin_port = in_port_t(port).bigEndian
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }
    private func readEvidence(_ id: ServiceInstanceID) -> ProcessEvidence? { try? JSONDecoder().decode(ProcessEvidence.self, from: Data(contentsOf: instancePaths(id).evidence)) }
    private func processExists(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        var status: Int32 = 0
        let waited = waitpid(pid, &status, WNOHANG)
        return waited != pid
    }
    private func processIdentity(_ pid: Int32) -> (startedAt: String, executable: String, command: String)? {
        guard let ps = try? run(URL(fileURLWithPath: "/bin/ps"), ["-p", "\(pid)", "-o", "lstart=,command="], timeout: 3), ps.status == 0,
              let executable = procPath(pid) else { return nil }
        let parts = ps.output.trimmingCharacters(in: .whitespacesAndNewlines).split(maxSplits: 5, whereSeparator: \.isWhitespace)
        guard parts.count >= 6 else { return nil }
        return (parts.prefix(5).joined(separator: " "), canonicalPath(executable), parts.dropFirst(5).joined(separator: " "))
    }
    private func procPath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return count > 0 ? String(cString: buffer) : nil
    }
    private func processMatches(_ evidence: ProcessEvidence, record: ServiceInstanceRecord) -> Bool {
        guard evidence.dataDirectory == record.dataDirectory, evidence.port == record.endpoint.portNumbers.first,
              let identity = processIdentity(evidence.pid) else { return false }
        guard let package = try? validatedPackage(for: record.packageIdentifier) else { return false }
        let executable = package.appendingPathComponent("bin/valkey-server").path
        return identity.startedAt == evidence.startedAt && identity.executable == evidence.executable
            && identity.executable == canonicalPath(executable)
    }
    private func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
