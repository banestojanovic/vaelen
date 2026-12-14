import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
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
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            serviceDataBackupInventory = Self.serviceDataBackupFixtureInventory()
            serviceDataBackupInventoryError = nil
            return
        }
#endif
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
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            serviceDataBackupInspection = Self.serviceDataBackupFixtureInspection(for: entry)
            serviceDataBackupNotice = "Fixture simulation only. No backup files were written."
            return true
        }
#endif
        let request = ServiceDataBackupRequest(backupAction: .create, kind: entry.instance.kind, name: entry.instance.name.value, path: path)
        guard let result = await requestServiceDataBackup(request, operation: "Creating service data backup…", reviewGeneration: generation), serviceDataBackupReviewGeneration == generation, let backup = result.backup else { return false }
        serviceDataBackupInspection = backup
        serviceDataBackupNotice = "Backup created and verified."
        return true
    }

    func verifyServiceDataBackup(at path: String, for entry: ServiceInstanceInventoryEntryWire) async {
        clearServiceDataBackupReview()
        let generation = serviceDataBackupReviewGeneration
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            serviceDataBackupInspection = Self.serviceDataBackupFixtureInspection(for: entry)
            serviceDataBackupNotice = "Fixture simulation only. Bundle verification is not connected to Core."
            return
        }
#endif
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
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            let inspection = Self.serviceDataBackupFixtureInspection(for: entry)
            serviceDataBackupInspection = inspection
            serviceDataBackupPreview = ServiceDataBackupResult(backupAction: .preview, backup: inspection, token: "fixture-one-use-token", expiresAt: Date().addingTimeInterval(300), recoveryPath: "\(entry.instance.dataDirectory)/data-recovery-fixture.bundle")
            serviceDataBackupNotice = "Fixture simulation only. Restore was previewed without changing files."
            return
        }
#endif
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

func requestServiceDataBackup(_ request: ServiceDataBackupRequest, operation: String, reviewGeneration: UInt64) async -> ServiceDataBackupResult? {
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
}
