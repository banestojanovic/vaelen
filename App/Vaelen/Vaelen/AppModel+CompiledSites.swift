import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func compiledSite(for project: ProjectWire) -> CompiledSiteSnapshot? {
        compiledSites[project.path]
    }

    func compiledSiteIsBusy(for project: ProjectWire) -> Bool {
        compiledSiteInFlight.contains(project.path)
    }

    func refreshCompiledSite(for project: ProjectWire) async {
        guard !isSettingsFixture else { return }
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectCompiledSite(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, action: .inspect)
            await client.disconnect()
            if let snapshot = result.compiledSite {
                compiledSites[snapshot.projectPath] = snapshot
            } else {
                compiledSites.removeValue(forKey: project.path)
            }
        } catch {
            await client.disconnect()
        }
    }

    func refreshCompiledSites(_ projects: [ProjectWire]) async {
        for project in projects where project.siteKind != nil && compiledSites[project.path] != nil {
            await refreshCompiledSite(for: project)
        }
    }

    func startCompiledSite(for project: ProjectWire) async {
        await performCompiledSite(action: .start, for: project)
    }

    func stopCompiledSite(for project: ProjectWire) async {
        await performCompiledSite(action: .stop, for: project)
    }

    func rebuildCompiledSite(for project: ProjectWire) async {
        await performCompiledSite(action: .rebuild, for: project)
    }

    func createCompiledSiteRoute(for project: ProjectWire) async {
        await performCompiledSite(action: .route, for: project)
    }

    func refreshLaravelCLI() async {
        guard !isSettingsFixture else { return }
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.laravelCommand(.inspect)
            await client.disconnect()
            laravelCLIInstalled = result.installed
            laravelCLIVersion = result.version
        } catch {
            await client.disconnect()
        }
    }

    func ensureLaravelCLIExecutable() async throws -> String {
        if isSettingsFixture { return LaravelCLIManager().executableURL.path }
        let client = makeCoreClient()
        do {
            try await client.connect()
            var result = try await client.laravelCommand(.inspect)
            if !result.installed {
                result = try await client.laravelCommand(.install)
            }
            await client.disconnect()
            laravelCLIInstalled = result.installed
            laravelCLIVersion = result.version
            if let detail = result.detail { throw NSError(domain: "VaelenLaravelWizard", code: 1, userInfo: [NSLocalizedDescriptionKey: detail]) }
            guard let path = result.executablePath else {
                throw NSError(domain: "VaelenLaravelWizard", code: 2, userInfo: [NSLocalizedDescriptionKey: "Vaelen could not install the Laravel CLI."])
            }
            return path
        } catch {
            await client.disconnect()
            throw error
        }
    }

    func ensureCompiledToolchain(for kind: CompiledSiteKind) async throws {
        switch kind {
        case .rust:
            await refreshRustToolchain()
            guard rustToolchainSnapshot?.installed.isEmpty != false else { return }
            let version = rustToolchainSnapshot?.defaultVersion ?? rustToolchainSnapshot?.available.first ?? "stable"
            let client = makeCoreClient()
            do {
                try await client.connect()
                _ = try await client.rustCommand(.install, version: version)
                await client.disconnect()
            } catch {
                await client.disconnect()
                throw error
            }
            await refreshRustToolchain()
        case .go:
            await refreshGoToolchain()
            guard goToolchainSnapshot?.installed.isEmpty != false else { return }
            let version = goToolchainSnapshot?.defaultVersion ?? goToolchainSnapshot?.available.first ?? "1.27.5"
            let client = makeCoreClient()
            do {
                try await client.connect()
                _ = try await client.goCommand(.install, version: version)
                await client.disconnect()
            } catch {
                await client.disconnect()
                throw error
            }
            await refreshGoToolchain()
        }
    }

    func laravelNewEnvironment(for kind: CompiledSiteKind) -> [String: String] {
        let layout = VaelenFilesystemLayout()
        var environment = ProcessInfo.processInfo.environment
        switch kind {
        case .rust:
            let rust = RustToolchainManager(layout: layout)
            environment["RUSTUP_HOME"] = rust.rustupHomeURL.path
            environment["CARGO_HOME"] = rust.cargoHomeURL.path
            environment["PATH"] = rust.cargoHomeURL.appendingPathComponent("bin").path + ":" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        case .go:
            let go = GoToolchainManager(layout: layout)
            let version = go.defaultVersion() ?? go.installedVersions().first ?? ""
            environment = go.environment(for: version)
        }
        if let nodeBin = wizardNodeBinDirectory(layout: layout) {
            environment["PATH"] = nodeBin + ":" + (environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
        }
        return environment
    }

func wizardNodeBinDirectory(layout: VaelenFilesystemLayout) -> String? {
        let manager = NodePackageManager(layout: layout)
        let packages = manager.packagesURL
        let versions = ((try? FileManager.default.contentsOfDirectory(atPath: packages.path)) ?? []).sorted()
        for version in versions.reversed() {
            let bin = packages.appendingPathComponent("\(version)/bin")
            if FileManager.default.isExecutableFile(atPath: bin.appendingPathComponent("node").path) { return bin.path }
        }
        return nil
    }

    func finishCompiledWizardProject(at path: String, databaseKind: String?, progress: @escaping (String) -> Void) async -> String? {
        guard laravelProjectCreationInFlight, relationshipMutationInFlight else { return "Vaelen could not add the project to Projects: another project change is in progress." }
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            _ = try await commandClient.link(path: path, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path, name: nil)
            _ = try? await commandClient.projectCompiledSite(selector: path, workingDirectory: path, action: .route, secure: true)
            _ = try? await commandClient.projectCompiledSite(selector: path, workingDirectory: path, action: .configureEnvironment)
            if let databaseKind {
                progress(databaseKind == "sqlite" ? "Creating the SQLite database file…\n" : "Creating the managed database…\n")
                let databaseResult = try await commandClient.projectCompiledSite(selector: path, workingDirectory: path, action: .useManagedDatabase, databaseKind: databaseKind)
                if let detail = databaseResult.detail { progress(detail + "\n") }
                progress("Running migrations…\n")
                let migrateResult = try await commandClient.projectCompiledSite(selector: path, workingDirectory: path, action: .runCommand, commandName: "migrate")
                if let migrateOutput = migrateResult.commandOutput, !migrateOutput.isEmpty {
                    progress(migrateOutput.hasSuffix("\n") ? migrateOutput : migrateOutput + "\n")
                }
                if let exitCode = migrateResult.commandExitCode, exitCode != 0 {
                    try await reconcileProjectRelationships(using: commandClient)
                    await commandClient.disconnect()
                    finishLaravelProjectCreation()
                    Task { await refresh(); await refreshNodeSelections() }
                    return "Migrations failed with exit code \(exitCode). The project was created and linked; run migrate again from the project view."
                }
            }
            try await reconcileProjectRelationships(using: commandClient)
            await commandClient.disconnect()
            finishLaravelProjectCreation()
            Task { await refresh(); await refreshNodeSelections() }
            return nil
        } catch {
            await commandClient.disconnect()
            finishLaravelProjectCreation(error: error)
            return "Laravel was created, but Vaelen could not finish setting it up: \(error.localizedDescription)"
        }
    }

    func runCompiledLaravelCommand(_ name: String, for project: ProjectWire) async {
        await performCompiledLaravel(action: .runCommand, for: project, commandName: name)
    }

    func loadCompiledLaravelCommands(for project: ProjectWire) async {
        await performCompiledLaravel(action: .commandList, for: project)
    }

    func configureCompiledEnvironment(for project: ProjectWire) async {
        await performCompiledLaravel(action: .configureEnvironment, for: project)
    }

    func useManagedDatabase(_ kind: String, for project: ProjectWire) async {
        await performCompiledLaravel(action: .useManagedDatabase, for: project, databaseKind: kind)
    }

    func useManagedRedis(for project: ProjectWire) async {
        await performCompiledLaravel(action: .useManagedRedis, for: project)
    }

    func profileCompiledSite(for project: ProjectWire) async {
        await performCompiledLaravel(action: .profile, for: project)
    }

    func stopProfileCompiledSite(for project: ProjectWire) async {
        await performCompiledLaravel(action: .stopProfile, for: project)
    }

    func isProfileRecording(for project: ProjectWire) -> Bool {
        profileRecordingPaths.contains(project.path)
    }

    func checkCompiledAdvisories(for project: ProjectWire) async {
        await performCompiledLaravel(action: .advisories, for: project)
    }

func performCompiledLaravel(action: ProjectCompiledSiteAction, for project: ProjectWire, commandName: String? = nil, databaseKind: String? = nil) async {
        guard !isSettingsFixture else { return }
        let key = project.path
        guard !compiledSiteInFlight.contains(key) else { return }
        compiledSiteInFlight.insert(key)
        compiledSiteErrors.removeValue(forKey: key)
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectCompiledSite(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, action: action, commandName: commandName, databaseKind: databaseKind)
            await client.disconnect()
            if let snapshot = result.compiledSite {
                compiledSites[snapshot.projectPath] = snapshot
            }
            if let detail = result.detail { laravelActionDetails[key] = detail }
            if let output = result.commandOutput { laravelCommandOutputs[key] = output }
            if let commands = result.availableCommands { laravelCommands[key] = commands }
            if let advisories = result.advisories { compiledAdvisories[key] = advisories }
            if let recording = result.profileRecording {
                if recording {
                    profileRecordingPaths.insert(key)
                    profileStopTasks[key]?.cancel()
                    profileStopTasks[key] = Task { [weak self] in
                        try? await Task.sleep(for: .seconds(30))
                        guard let self, self.profileRecordingPaths.contains(key) else { return }
                        await self.stopProfileCompiledSite(for: project)
                    }
                } else {
                    profileRecordingPaths.remove(key)
                    profileStopTasks.removeValue(forKey: key)?.cancel()
                }
            }
            if let profileURL = result.profileURL, let url = URL(string: profileURL) {
                NSWorkspace.shared.open(url)
            }
        } catch {
            await client.disconnect()
            compiledSiteErrors[key] = error.localizedDescription
        }
        compiledSiteInFlight.remove(key)
    }

func performCompiledSite(action: ProjectCompiledSiteAction, for project: ProjectWire) async {
        guard !isSettingsFixture else { return }
        let key = project.path
        guard !compiledSiteInFlight.contains(key) else { return }
        compiledSiteInFlight.insert(key)
        compiledSiteErrors.removeValue(forKey: key)
        let rebuildOnSave: Bool?
        switch project.siteKind {
        case "rust": rebuildOnSave = UserDefaults.standard.object(forKey: "dev.vaelen.settings.rustRebuildOnSave") as? Bool ?? true
        case "go": rebuildOnSave = UserDefaults.standard.object(forKey: "dev.vaelen.settings.goRebuildOnSave") as? Bool ?? true
        default: rebuildOnSave = true
        }
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectCompiledSite(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, action: action, rebuildOnSave: rebuildOnSave, secure: action == .route ? true : nil)
            await client.disconnect()
            if let snapshot = result.compiledSite {
                compiledSites[snapshot.projectPath] = snapshot
            }
            if action == .route {
                await refresh()
            }
        } catch {
            await client.disconnect()
            compiledSiteErrors[key] = error.localizedDescription
        }
        compiledSiteInFlight.remove(key)
    }
}
