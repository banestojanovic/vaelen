import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func startRouting() async { await performServiceCommand("Starting Caddy…") { client in _ = try await client.routingStart() } }
    func stopRouting() async { await performServiceCommand("Stopping Caddy…") { client in _ = try await client.routingStop() } }

    func installPHP(_ version: String) async {
        await performPHPCommand(version, kind: .install) { _ = try await $0.phpInstall(version) }
    }

    func updatePHP(_ version: String, replacing source: String? = nil) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture, settingsFixtureMode?.hasPrefix("php-update") == true {
            await performPHPUpdateFixture(version, replacing: source)
            return
        }
#endif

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
}
