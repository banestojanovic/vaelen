import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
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

    func installNodeVersion(_ version: NodeVersion) async {
        guard !isSettingsFixture else {
            nodeError = "Node operations are disabled in isolated Settings fixtures."
            return
        }
        guard beginRelationshipMutation("Installing Node \(version)…") else { return }
        nodeSnapshotGeneration += 1
        let generation = nodeSnapshotGeneration
        let commandClient = makeCoreClient()
        do {
            try await commandClient.connect()
            let snapshot = try await commandClient.nodeCommand(NodeCommandRequest(action: .install, version: version, workingDirectory: FileManager.default.homeDirectoryForCurrentUser.path))
            if generation == nodeSnapshotGeneration { nodeSnapshot = snapshot }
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
}
