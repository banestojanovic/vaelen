import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    func conflictsWithServiceDataBackup(_ method: CoreMethod, params: RequestParams?) -> Bool {
        switch method {
        case .projectLink, .projectUnlink, .projectAdoptionApply, .projectActivate, .projectDown,
             .mysqlInstall, .mysqlRemove, .mysqlUse, .mysqlInitialize, .mysqlStart, .mysqlStop,
            .mailpitStart, .mailpitStop:
            return true
        case .serviceInstanceLifecycle:
            guard let params, let lifecycle = try? params.decode(ServiceInstanceLifecycleRequest.self) else { return true }
            return lifecycle.action != .status
        case .projectPHP:
            guard let params, let request = try? params.decode(ProjectPHPRequest.self) else { return false }
            return request.version != nil || request.useDefault
        default:
            return false
        }
    }

    func serviceDataBackup(_ request: ServiceDataBackupRequest) async throws -> ServiceDataBackupResult {
        let path = URL(fileURLWithPath: request.path, isDirectory: request.backupAction != .apply).standardizedFileURL
        switch request.backupAction {
        case .inspect, .verify:
            let inspected = try await Task.detached(priority: .utility) { try ServiceDataBackupStore.verify(path) }.value
            return ServiceDataBackupResult(backupAction: request.backupAction, backup: inspected)
        case .create:
            guard let id = try backupTarget(kind: request.kind, name: request.name) else { throw IPCErrorPayload(code: .invalidRequest, message: "The exact service instance is not registered.") }
            let record = try backupTargetRecord(id)
            let destination = path
            let backup = try await Task.detached(priority: .utility) {
                try ServiceDataBackupStore.create(from: URL(fileURLWithPath: record.dataDirectory, isDirectory: true), at: destination, engine: record.id.kind.rawValue, instance: record.id.name.value, packageIdentifier: record.packageIdentifier)
            }.value
            return ServiceDataBackupResult(backupAction: .create, backup: backup)
        case .preview:
            guard let id = try backupTarget(kind: request.kind, name: request.name) else { throw IPCErrorPayload(code: .invalidRequest, message: "The exact service instance is not registered.") }
            let record = try backupTargetRecord(id)
            let inspectionAndDigest = try await Task.detached(priority: .utility) {
                let inspection = try ServiceDataBackupStore.verify(path)
                guard inspection.manifest.engine == record.id.kind.rawValue, inspection.manifest.instance == record.id.name.value, inspection.manifest.packageIdentifier == record.packageIdentifier else { throw ServiceDataBackupError.identityMismatch }
                return (inspection, try ServiceDataBackupStore.digestTree(URL(fileURLWithPath: record.dataDirectory, isDirectory: true)))
            }.value
            let token = UUID().uuidString
            let expiry = Date().addingTimeInterval(300)
            let targetPath = URL(fileURLWithPath: record.dataDirectory, isDirectory: true)
            let recovery = targetPath.deletingLastPathComponent().appendingPathComponent("data-recovery-\(UUID().uuidString).bundle", isDirectory: true)
            serviceDataBackupPreviews[token] = ServiceDataBackupPreview(expiresAt: expiry, bundlePath: path.path, bundleDigest: inspectionAndDigest.0.bundleSHA256, target: record, targetDigest: inspectionAndDigest.1, recoveryPath: recovery.path)
            serviceDataBackupPreviews = serviceDataBackupPreviews.filter { $0.value.expiresAt > Date() }
            return ServiceDataBackupResult(backupAction: .preview, backup: inspectionAndDigest.0, token: token, expiresAt: expiry, recoveryPath: recovery.path)
        case .apply:
            guard let token = request.token, let preview = serviceDataBackupPreviews.removeValue(forKey: token), preview.expiresAt > Date(), path.path == preview.bundlePath else { throw IPCErrorPayload(code: .invalidRequest, message: "The restore preview is expired, missing, or already used.") }
            guard let id = try backupTarget(kind: request.kind, name: request.name), id == preview.target.id else { throw IPCErrorPayload(code: .invalidRequest, message: "The restore preview belongs to a different service instance.") }
            let record = try backupTargetRecord(id)
            guard record == preview.target else { throw ServiceDataBackupError.targetChanged }
            let source = path
            let operation = preview
            let restored: (recoveryPath: String, retainedRollbackPath: String?)
            do { restored = try await Task.detached(priority: .utility) {
                let currentDigest = try ServiceDataBackupStore.digestTree(URL(fileURLWithPath: record.dataDirectory, isDirectory: true))
                let inspected = try ServiceDataBackupStore.verify(source)
                guard inspected.bundleSHA256 == operation.bundleDigest, currentDigest == operation.targetDigest else { throw ServiceDataBackupError.targetChanged }
                guard inspected.manifest.engine == record.id.kind.rawValue, inspected.manifest.instance == record.id.name.value, inspected.manifest.packageIdentifier == record.packageIdentifier else { throw ServiceDataBackupError.identityMismatch }
                let target = URL(fileURLWithPath: record.dataDirectory, isDirectory: true)
                let parent = target.deletingLastPathComponent()
                let recover = URL(fileURLWithPath: operation.recoveryPath, isDirectory: true)
                guard recover.deletingLastPathComponent().standardizedFileURL.path == parent.standardizedFileURL.path else { throw ServiceDataBackupError.invalidPath("recovery path changed") }
                let stage = parent.appendingPathComponent(".data-restore-\(UUID().uuidString)", isDirectory: true)
                let rollback = parent.appendingPathComponent(".data-rollback-\(UUID().uuidString)", isDirectory: true)
                _ = try ServiceDataBackupStore.create(from: target, at: recover, engine: record.id.kind.rawValue, instance: record.id.name.value, packageIdentifier: record.packageIdentifier)
                guard try ServiceDataBackupStore.digestTree(target) == operation.targetDigest else { throw ServiceDataBackupError.targetChanged }
                _ = try ServiceDataBackupStore.restoreData(from: source, to: stage, expectedEngine: record.id.kind.rawValue, expectedInstance: record.id.name.value, expectedPackage: record.packageIdentifier)
                let expectedRestoredDigest = inspected.dataTreeSHA256
                guard try ServiceDataBackupStore.digestTree(stage) == expectedRestoredDigest else { throw ServiceDataBackupError.invalidBundle("restore staging changed after verification") }
                let retainedRollbackPath = try Self.installVerifiedServiceData(from: stage, replacing: target, rollback: rollback, expectedCurrentDigest: operation.targetDigest, expectedRestoredDigest: expectedRestoredDigest)
                return (recoveryPath: recover.path, retainedRollbackPath: retainedRollbackPath)
            }.value } catch {
                throw IPCErrorPayload(code: .internalError, message: "Restore failed. The service data was rolled back when possible. Recovery bundle path: \(operation.recoveryPath). Error: \(error)", details: ["recoveryPath": operation.recoveryPath])
            }
            return ServiceDataBackupResult(backupAction: .apply, recoveryPath: restored.recoveryPath, retainedRollbackPath: restored.retainedRollbackPath)
        }
    }

    nonisolated static func installVerifiedServiceData(from stage: URL, replacing target: URL, rollback: URL, expectedCurrentDigest: String, expectedRestoredDigest: String, removeRollback: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) throws -> String? {
        guard try ServiceDataBackupStore.digestTree(target) == expectedCurrentDigest else { throw ServiceDataBackupError.targetChanged }
        try FileManager.default.moveItem(at: target, to: rollback)
        do {
            try FileManager.default.moveItem(at: stage, to: target)
            guard try ServiceDataBackupStore.digestTree(target) == expectedRestoredDigest else { throw ServiceDataBackupError.invalidBundle("restored data did not match the verified bundle") }
        } catch {
            if FileManager.default.fileExists(atPath: target.path) { try FileManager.default.removeItem(at: target) }
            try FileManager.default.moveItem(at: rollback, to: target)
            throw error
        }
        do {
            try removeRollback(rollback)
            return nil
        } catch {
            return rollback.path
        }
    }

    func backupTarget(kind: ProjectServiceKind?, name: String?) throws -> ServiceInstanceID? {
        guard let kind, [.mysql, .postgresql, .valkey].contains(kind), let name, let parsed = try? ProjectInstanceName(name) else { return nil }
        if kind == .mysql && parsed.value != "default" { return nil }
        return ServiceInstanceID(kind: kind, name: parsed)
    }

    func backupTargetRecord(_ id: ServiceInstanceID) throws -> ServiceInstanceRecord {
        if id.kind == .mysql {
            guard let mysql else { throw IPCErrorPayload(code: .invalidRequest, message: "MySQL is unavailable.") }
            let observed = mysql.status()
            guard observed.health == "stopped", let record = mysql.projectBindingSnapshot().record, record.id == id, record.dataDirectory == observed.datadir else { throw IPCErrorPayload(code: .invalidRequest, message: "The exact MySQL default instance must be registered and verifiably stopped.") }
            if let registered = try serviceInstances?.instance(id), registered != record { throw IPCErrorPayload(code: .invalidRequest, message: "The registered MySQL identity does not match its verified runtime identity.") }
            let claims = try serviceInstances?.claims(for: id) ?? []
            guard !claims.contains(where: { if case .project = $0 { true } else { false } }) else { throw IPCErrorPayload(code: .invalidRequest, message: "A project currently claims this service instance.") }
            return record
        }
        guard let serviceInstances, let record = try serviceInstances.instance(id) else { throw IPCErrorPayload(code: .invalidRequest, message: "The exact named service instance is not registered.") }
        let claims = try serviceInstances.claims(for: id)
        guard !claims.contains(where: { if case .project = $0 { true } else { false } }) else { throw IPCErrorPayload(code: .invalidRequest, message: "A project currently claims this service instance.") }
        if id.kind == .postgresql {
            guard let postgresql else { throw IPCErrorPayload(code: .invalidRequest, message: "PostgreSQL is unavailable.") }
            let status = try postgresql.status(id: id)
            guard status.record == record, status.health == "stopped" else { throw IPCErrorPayload(code: .invalidRequest, message: "The exact PostgreSQL instance must be verifiably stopped.") }
        } else {
            guard let valkey else { throw IPCErrorPayload(code: .invalidRequest, message: "Valkey is unavailable.") }
            let status = try valkey.backupReadiness(id: id)
            guard status.record == record, status.pid == nil, ["stopped", "recovery-required"].contains(status.health) else { throw IPCErrorPayload(code: .invalidRequest, message: "The exact Valkey instance must be verifiably stopped with no live process, process evidence, or port conflict.") }
        }
        return record
    }

    func requiresStartupRecoveryBarrier(_ method: CoreMethod, params: RequestParams?) -> Bool {
        switch method {
        case .serviceDataBackup:
            return true
        case .projectLink, .projectUnlink, .projectAdoptionApply, .projectActivate, .projectDown,
             .mysqlStart, .mysqlStop, .mailpitStart, .mailpitStop:
            return true
        case .projectPHP:
            guard let params, let request = try? params.decode(ProjectPHPRequest.self) else { return false }
            return request.version != nil || request.useDefault
        case .serviceInstanceLifecycle:
            guard let params, let lifecycle = try? params.decode(ServiceInstanceLifecycleRequest.self) else { return false }
            return lifecycle.action != .status
        default:
            return false
        }
    }

    var secureSitesByDefault: Bool {
        Self.secureSitesByDefault(preferenceValue: CFPreferencesCopyAppValue("dev.vaelen.settings.sitesSecureHTTPS" as CFString, "dev.vaelen.app" as CFString) as? Bool)
    }

    static func secureSitesByDefault(preferenceValue: Bool?) -> Bool {
        preferenceValue ?? true
    }
}
