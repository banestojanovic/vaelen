import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func refreshRustToolchain() async {
        guard !isSettingsFixture else { return }
        let client = makeCoreClient()
        do {
            try await client.connect()
            rustToolchainSnapshot = try await client.rustCommand(.inspect).rustToolchain
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
    }

    func refreshGoToolchain() async {
        guard !isSettingsFixture else { return }
        let client = makeCoreClient()
        do {
            try await client.connect()
            goToolchainSnapshot = try await client.goCommand(.inspect).goToolchain
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
    }

    func installRustToolchain(_ version: String) async {
        await performRustToolchain { try await $0.rustCommand(.install, version: version).rustToolchain }
    }

    func removeRustToolchain(_ version: String) async {
        await performRustToolchain { try await $0.rustCommand(.remove, version: version).rustToolchain }
    }

    func setDefaultRustToolchain(_ version: String) async {
        await performRustToolchain { try await $0.rustCommand(.setDefault, version: version).rustToolchain }
    }

func performRustToolchain(_ operation: (VaelenCoreClient) async throws -> CompiledToolchainSnapshot) async {
        guard !isSettingsFixture, !rustToolchainBusy else { return }
        rustToolchainBusy = true
        let client = makeCoreClient()
        do {
            try await client.connect()
            rustToolchainSnapshot = try await operation(client)
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
        rustToolchainBusy = false
    }

    func previewRustReclaim() async {
        guard !isSettingsFixture else { return }
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.rustCommand(.reclaimPreview)
            rustReclaimItems = result.reclaimItems
            rustToolchainSnapshot = result.rustToolchain
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
    }

    func performRustReclaim() async {
        guard !isSettingsFixture, !rustToolchainBusy else { return }
        rustToolchainBusy = true
        let ids = rustReclaimItems.map(\.id)
        let client = makeCoreClient()
        do {
            try await client.connect()
            rustToolchainSnapshot = try await client.rustCommand(.reclaim, ids: ids).rustToolchain
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
        rustReclaimItems = []
        rustToolchainBusy = false
    }

    func installGoToolchain(_ version: String) async {
        await performGoToolchain { try await $0.goCommand(.install, version: version).goToolchain }
    }

    func removeGoToolchain(_ version: String) async {
        await performGoToolchain { try await $0.goCommand(.remove, version: version).goToolchain }
    }

    func setDefaultGoToolchain(_ version: String) async {
        await performGoToolchain { try await $0.goCommand(.setDefault, version: version).goToolchain }
    }

func performGoToolchain(_ operation: (VaelenCoreClient) async throws -> CompiledToolchainSnapshot) async {
        guard !isSettingsFixture, !goToolchainBusy else { return }
        goToolchainBusy = true
        let client = makeCoreClient()
        do {
            try await client.connect()
            goToolchainSnapshot = try await operation(client)
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
        goToolchainBusy = false
    }

    func previewGoReclaim() async {
        guard !isSettingsFixture else { return }
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.goCommand(.reclaimPreview)
            goReclaimItems = result.reclaimItems
            goToolchainSnapshot = result.goToolchain
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
    }

    func performGoReclaim() async {
        guard !isSettingsFixture, !goToolchainBusy else { return }
        goToolchainBusy = true
        let ids = goReclaimItems.map(\.id)
        let client = makeCoreClient()
        do {
            try await client.connect()
            goToolchainSnapshot = try await client.goCommand(.reclaim, ids: ids).goToolchain
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
        goReclaimItems = []
        goToolchainBusy = false
    }
}
