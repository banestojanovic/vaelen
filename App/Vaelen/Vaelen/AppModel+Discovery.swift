import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
func discoverProjects() async throws -> [ProjectWire] {
        let paths = CoreEndpointPaths()
        let discoveryClient = VaelenCoreClient(
            transport: UnixSocketTransport(path: paths.socketPath),
            identity: ClientIdentity(name: "Vaelen.app.project-list", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
        do {
            let handshakeStarted = ContinuousClock.now
            try await discoveryClient.connect()
            Self.startupLogger.info("startup phase=ipc-handshake label=project-list elapsed_ms=\(Self.elapsedMilliseconds(since: handshakeStarted))")
            let requestStarted = ContinuousClock.now
            let projects = try await discoveryClient.projectList()
            Self.startupLogger.info("startup phase=ipc-request label=project-list elapsed_ms=\(Self.elapsedMilliseconds(since: requestStarted))")
            await discoveryClient.disconnect()
            return projects
        } catch {
            await discoveryClient.disconnect()
            throw error
        }
    }

static func elapsedMilliseconds(since start: ContinuousClock.Instant) -> Int {
        let components = start.duration(to: .now).components
        return Int(components.seconds * 1_000 + components.attoseconds / 1_000_000_000_000_000)
    }

    func trustLocalCA() async {
        guard beginServiceOperation("Trusting Local HTTPS…"), let client else { return }
        do { _ = try await client.tlsTrustLocalCA(); await refresh() } catch { trustError = error.localizedDescription }
        finishServiceOperation(error: trustError)
    }

    func removeLocalCATrust() async {
        guard beginServiceOperation("Removing Local HTTPS trust…"), let client else { return }
        do { _ = try await client.tlsRemoveLocalCATrust(); await refresh(); finishServiceOperation() } catch { finishServiceOperation(error: error.localizedDescription) }
    }

    func installStandardPorts() async {
        await performServiceCommand("Enabling standard ports…", service: "standard-ports") { [self] client in
            try await preparePrivilegedHelper(using: client)
            _ = try await client.portsInstall()
        }
    }

    func refreshPopoverServiceInstanceInventory(force: Bool = false) async {
        guard !isSettingsFixture, !popoverServiceInstanceInventoryPending, force || popoverServiceInstanceInventory == nil else { return }
        popoverServiceInstanceInventoryPending = true
        defer { popoverServiceInstanceInventoryPending = false }
        let inventoryClient = makeCoreClient()
        do {
            try await inventoryClient.connect()
            popoverServiceInstanceInventory = try await inventoryClient.serviceInstances()
            popoverServiceInstanceInventoryError = nil
            await inventoryClient.disconnect()
        } catch {
            await inventoryClient.disconnect()
            popoverServiceInstanceInventoryError = error.localizedDescription
        }
    }

    func setPopoverServiceInstanceRunning(_ entry: ServiceInstanceInventoryEntryWire, running: Bool) async {
        let kind = entry.instance.kind
        guard kind == .postgresql || kind == .valkey else { return }
        let action: ServiceInstanceLifecycleAction = running ? .start : .stop
        let label = "\(running ? "Starting" : "Stopping") \(kind.rawValue.capitalized)…"
        await performServiceCommand(label, service: kind.rawValue) { client in
            _ = try await client.serviceInstanceLifecycle(.init(kind: kind, action: action, name: entry.instance.name.value))
        }
        popoverServiceInstanceInventory = nil
        await refreshPopoverServiceInstanceInventory()
    }

    func removeServiceInstance(_ entry: ServiceInstanceInventoryEntryWire) async {
        let kind = entry.instance.kind
        guard kind == .postgresql || kind == .valkey else { return }
        await performServiceCommand("Removing \(kind.rawValue.capitalized) instance…", service: kind.rawValue) { client in
            _ = try await client.serviceInstanceLifecycle(.init(kind: kind, action: .remove, name: entry.instance.name.value))
        }
        popoverServiceInstanceInventory = nil
        await refreshPopoverServiceInstanceInventory()
    }

    func installValkey() async {
        if isSettingsFixture {
            if settingsFixtureOperationFailure { serviceError = "Fixture: install failed; Core inventory is unchanged."; return }
            serviceError = nil
            return
        }
        await performServiceCommand("Installing Valkey…", service: "valkey") { client in
            _ = try await client.valkeyInstall()
            valkeyPackageInstalled = true
        }
    }

    func createValkeyInstance() async {
        await performServiceCommand("Creating Valkey instance…", service: "valkey") { client in
            _ = try await client.serviceInstanceLifecycle(.init(kind: .valkey, action: .create, name: "default"))
        }
        popoverServiceInstanceInventory = nil
        await refreshPopoverServiceInstanceInventory()
    }

    func createPostgreSQLInstance() async {
        await performServiceCommand("Creating PostgreSQL instance…", service: "postgresql") { client in
            _ = try await client.serviceInstanceLifecycle(.init(kind: .postgresql, action: .create, name: "default"))
        }
        popoverServiceInstanceInventory = nil
        await refreshPopoverServiceInstanceInventory()
    }

    func removeStandardPorts() async {
        await performServiceCommand("Disabling standard ports…", service: "standard-ports") { client in
            _ = try await client.portsRemove()
        }
    }

    func startDNS() async {
        await performServiceCommand("Starting DNS…", service: "dns") { [self] client in
            try await preparePrivilegedHelper(using: client)
            _ = try await client.dnsInstall(takeover: false)
        }
    }

static let helperApprovalGuidance = "Approve Vaelen’s privileged daemon in System Settings → General → Login Items & Extensions → Allow in the Background, then retry."
static let registeredHelperDigestKey = "registeredPrivilegedHelperSHA256"
static let pendingHelperDigestKey = "pendingPrivilegedHelperSHA256"

func registerCurrentPrivilegedHelper() async throws -> Bool {
        guard ProcessInfo.processInfo.environment["VAELEN_TEST_ALLOW_CORE_START"] != "1",
              VaelenTestRuntimePaths.isolatedSupportRoot() == nil else { return false }
        guard #available(macOS 13, *) else { return true }
        let service = SMAppService.daemon(plistName: "dev.vaelen.privileged-helper.plist")
        let digest = try helperRegistrationDigest()
        let defaults = UserDefaults.standard
        let registeredDigest = defaults.string(forKey: Self.registeredHelperDigestKey)
        let pendingDigest = defaults.string(forKey: Self.pendingHelperDigestKey)

        switch HelperRegistrationDigestPolicy.resolve(
            serviceEnabled: service.status == .enabled,
            serviceRequiresApproval: service.status == .requiresApproval,
            packagedDigest: digest,
            registeredDigest: registeredDigest,
            pendingDigest: pendingDigest
        ) {
        case .useCurrentRegistration:

            return true
        case .approvalRequired:
            return false
        case .reconcile:
            break
        }

        if (service.status == .enabled || service.status == .requiresApproval), registeredDigest != digest {
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    service.unregister { error in
                        if let error { continuation.resume(throwing: error) }
                        else {

                            DispatchQueue.main.async { continuation.resume() }
                        }
                    }
                }
            } catch {
                throw HelperRegistrationError.failed("macOS could not replace the registered helper: \(error.localizedDescription)")
            }
        }

        if service.status != .enabled && service.status != .requiresApproval {
            do { try service.register() }
            catch { throw HelperRegistrationError.failed("\(error.localizedDescription) \(Self.helperApprovalGuidance)") }
        }

        switch service.status {
        case .enabled:
            defaults.set(digest, forKey: Self.pendingHelperDigestKey)
            return true
        case .requiresApproval:
            defaults.set(digest, forKey: Self.pendingHelperDigestKey)
            return false
        case .notRegistered:
            throw HelperRegistrationError.failed("macOS did not register Vaelen’s privileged daemon.")
        case .notFound:
            throw HelperRegistrationError.failed("macOS could not find Vaelen’s packaged privileged daemon.")
        @unknown default:
            throw HelperRegistrationError.failed("macOS could not find Vaelen’s packaged privileged daemon.")
        }
    }

func helperRegistrationDigest() throws -> String {
        let manifestURL = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/vaelen-privileged-helper.manifest")
        return try String(contentsOf: manifestURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }

func preparePrivilegedHelper(using client: VaelenCoreClient) async throws {
        guard try await registerCurrentPrivilegedHelper() else { throw HelperRegistrationError.failed(Self.helperApprovalGuidance) }
        let helperProbe = try await client.dnsStatus()
        guard helperProbe.health != "privilege-unavailable" else {
            throw HelperRegistrationError.failed("The registered privileged helper did not respond to Core’s XPC inspection.")
        }
        let digest = try helperRegistrationDigest()
        UserDefaults.standard.set(digest, forKey: Self.registeredHelperDigestKey)
        UserDefaults.standard.removeObject(forKey: Self.pendingHelperDigestKey)
    }

    func stopDNS() async {
        await performServiceCommand("Stopping DNS…", service: "dns") { client in _ = try await client.dnsRemove() }
    }
}
