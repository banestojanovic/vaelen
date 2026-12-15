import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    public func restoreServicesOnStartup() {
        guard !restorationStarted else { return }
        restorationStarted = true
        let intents = serviceIntents
        let php = self.php, mysql = self.mysql, mailpit = self.mailpit
        let postgresql = self.postgresql, valkey = self.valkey
        let router = self.router, dns = self.dns, ports = self.ports
        let projectServices = self.projectServiceBindings
        let routes = servedRoutes
        restorationTask = Task.detached { [weak self] in

            if let php {
                try? await Task.detached { try php.refreshCatalogIfNeeded() }.value
            }
            let enabled: Set<String>
            do { enabled = try intents.enabledServices() }
            catch {
                enabled = []
                Logger(subsystem: "dev.vaelen.daemon", category: "service-restoration").error("Saved service intents could not be read; project-owned service recovery will still run.")
            }
            func note(_ service: String, _ operation: () async throws -> Void) async {
                do {
                    try await operation()
                    try? intents.clearFailure(service)
                } catch {
                    let detail: String
                    if let error = error as? DNSCapabilityError {
                        switch error {
                        case .externalConflict: detail = "An external /etc/resolver/test file exists; it was left unchanged."
                        case .ownershipMismatch: detail = "The resolver no longer matches Vaelen's saved preimage; it was left unchanged."
                        case .privilegeUnavailable: detail = "macOS authorization for resolver changes is unavailable."
                        case .authorizationRequired(let message): detail = "Resolver authorization failed: \(message)"
                        case .responderUnverified(let message), .responderShutdownFailed(let message), .ownershipUncertain(let message), .resolverConflict(let message), .processFailed(let message): detail = message
                        case .invalidPort(let port): detail = "DNS port \(port) is invalid."
                        }
                    } else if let error = error as? StandardPortsError {
                        switch error {
                        case .helperUnavailable: detail = "Standard Ports require approval in Vaelen.app."
                        case .authorizationRequired(let message): detail = "PF authorization failed: \(message)"
                        case .externalConflict(let message): detail = "External PF/port conflict: \(message)"
                        case .ownershipMismatch: detail = "PF ownership no longer matches Vaelen's saved record; external rules were left unchanged."
                        case .incomplete(let message): detail = "Vaelen's PF integration is incomplete and cannot be repaired automatically: \(message)"
                        case .backendUnavailable: detail = "Caddy must be healthy before Standard Ports can be enabled."
                        case .unavailable(let message): detail = message
                        }
                    } else { detail = Self.startupFailureDetail(error) }
                    try? intents.setFailure(service, detail: detail)
                    Logger(subsystem: "dev.vaelen.daemon", category: "service-restoration").error("Saved \(service, privacy: .public) service could not start: \(detail, privacy: .public)")
                }
            }

            var usedPHPFamilyFallback = false
            for item in enabled.sorted() where item.hasPrefix("php:") {
                guard !Task.isCancelled else { return }
                let version = String(item.dropFirst(4))
                if let php {
                    await note(item) {
                        let status = try php.start(requestedVersion: version)
                        if status.version != version {
                            usedPHPFamilyFallback = true
                            try? intents.set("php:\(status.version)", enabled: true)
                            try? intents.set(item, enabled: false)
                            try? intents.clearFailure(item)
                        }
                    }
                }
            }
            if usedPHPFamilyFallback, let self {
                var failures: [String] = []
                _ = await self.reconcileInheritedPHPRoutes(failures: &failures)
                for failure in failures {
                    Logger(subsystem: "dev.vaelen.daemon", category: "service-restoration").error("PHP family fallback route convergence: \(failure, privacy: .public)")
                }
            }
            guard !Task.isCancelled else { return }
            if enabled.contains("mysql"), let mysql { await note("mysql") { _ = try mysql.start() } }
            guard !Task.isCancelled else { return }
            if enabled.contains("mailpit"), let mailpit { await note("mailpit") { _ = try mailpit.start() } }
            guard !Task.isCancelled else { return }
            do {
                let failures = try projectServices.recoverClaimedInstances()
                let failedKeys = Set(failures.map(\.serviceKey))
                for failure in failures {
                    try? intents.setFailure(failure.serviceKey, detail: failure.detail)
                    Logger(subsystem: "dev.vaelen.daemon", category: "service-restoration").error("Claimed project service recovery failed for \(failure.serviceKey, privacy: .public).")
                }
                let inventory = try projectServices.inventorySnapshot()
                let claimedKeys = Set(inventory.entries.flatMap { entry in
                    entry.claims.compactMap { claim -> String? in
                        guard case .project(_, let binding) = claim else { return nil }
                        return "project-service.\(binding.kind.rawValue).\(binding.instance.value)"
                    }
                })
                for key in claimedKeys.subtracting(failedKeys) { try? intents.clearFailure(key) }
                for key in intents.failures().keys where key.hasPrefix("project-service.") && !claimedKeys.contains(key) {
                    try? intents.clearFailure(key)
                }
                try? intents.clearFailure("project-service-inventory")
            } catch {
                let key = "project-service-inventory"
                try? intents.setFailure(key, detail: "Project service claims could not be read during startup recovery.")
                Logger(subsystem: "dev.vaelen.daemon", category: "service-restoration").error("Project service claims could not be read during startup recovery.")
            }
            guard !Task.isCancelled else { return }
            for item in enabled.sorted() where item.hasPrefix("postgresql:") || item.hasPrefix("valkey:") {
                guard !Task.isCancelled else { return }
                let nameString = String(item.dropFirst(item.hasPrefix("postgresql:") ? 11 : 7))
                guard let instanceName = try? ProjectInstanceName(nameString) else { continue }
                if item.hasPrefix("postgresql:") {
                    if let postgresql {
                        await note(item) {
                            let id = ServiceInstanceID(kind: .postgresql, name: instanceName)
                            let observed = try postgresql.status(id: id)
                            if observed.health != "healthy" { try postgresql.start(id: id) }
                        }
                    }
                } else if let valkey {
                    await note(item) {
                        let id = ServiceInstanceID(kind: .valkey, name: instanceName)
                        let observed = try valkey.status(id: id)
                        if observed.health != "healthy" { try valkey.start(id: id) }
                    }
                }
            }
            guard !Task.isCancelled else { return }
            if enabled.contains("caddy") {
                await note("caddy") { try await router.start(); try await router.reconcile(routes: routes) }
            }
            guard !Task.isCancelled else { return }
            if enabled.contains("dns") { await note("dns") { _ = try await dns.install() } }
            guard !Task.isCancelled else { return }
            if enabled.contains("standard-ports") { await note("standard-ports") { _ = try await ports.install() } }
            if let self { _ = try? await self.completeProxyDeletionsIfConverged() }
        }
    }

    public func shouldExitAfterShutdownResponse() -> Bool {
        shutdownTask != nil && shutdownBegun && !shutdownRunInFlight && lastShutdownResponse != nil
    }

    public func isShutdownInProgress() -> Bool { shutdownBegun || parentExitRequested }

    func logShutdownTiming(_ event: String) {
        let timestamp = String(format: "%.3f", Date().timeIntervalSince1970)
        shutdownTimingLogger.notice("SHUTDOWN_TIMING \(event, privacy: .public) epoch=\(timestamp, privacy: .public)")
    }

    func phpModule() throws -> PHPModule { guard let php else { throw IPCErrorPayload(code: .internalError, message: "PHP distribution manifest is not configured.") }; return php }

    func map(_ error: PHPModuleError) -> IPCErrorPayload {
        switch error {
        case .invalidWorkingDirectory(let path):
            return .init(code: .invalidRequest, message: "PHP working directory is unavailable: \(path)")
        case .packageMissing(let version):
            return .init(code: .invalidRequest, message: "PHP \(version) is not an installed managed runtime.")
        case .invalidUpdateSource(let reason):

            return .init(code: .invalidRequest, message: "PHP update rejected: \(reason)")
        case .unsupportedVersion(let version):
            return .init(code: .invalidRequest, message: "PHP version \(version) is not supported.")
        case .operationInProgress(let version):
            return .init(code: .invalidRequest, message: "Another PHP operation is in progress for \(version). Please wait and try again.")
        case .cannotRemoveDefaultRuntime(let version):
            return .init(code: .invalidRequest, message: "PHP \(version) is the current default runtime and cannot be removed.")
        case .cannotRemoveActiveRuntime(let version):
            return .init(code: .invalidRequest, message: "PHP \(version) is running and cannot be removed.")
        case .verificationFailed:
            return .init(code: .invalidRequest, message: "PHP package could not be verified. Existing PHP runtimes were not changed.")
        case .manifestUnavailable:
            return .init(code: .invalidRequest, message: "PHP package metadata is unavailable. Installed runtimes remain usable.")
        case .catalogUnavailable(let reason):
            return .init(code: .invalidRequest, message: reason)
        case .invalidManifest:
            return .init(code: .invalidRequest, message: "PHP package metadata is invalid and cannot be installed.")
        case .validationFailed(let detail):
            return .init(code: .invalidRequest, message: detail)
        case .processFailed(let detail):
            return .init(code: .internalError, message: "PHP runtime operation failed: \(detail)")
        case .processIdentityMismatch:
            return .init(code: .invalidRequest, message: "PHP-FPM could not be verified safely; no process was changed.")
        default:
            return .init(code: .internalError, message: "PHP operation could not be completed.")
        }
    }
    func mysqlModule() throws -> MySQLModule { guard let mysql else { throw IPCErrorPayload(code: .internalError, message: "MySQL module is not configured.") }; return mysql }
    func mailpitModule() throws -> MailpitModule { guard let mailpit else { throw IPCErrorPayload(code: .internalError, message: "Mailpit module is not configured.") }; return mailpit }
    func caddyModule() throws -> CaddyModule { guard let caddy else { throw IPCErrorPayload(code: .internalError, message: "Caddy module is not configured.") }; return caddy }
    static func startupFailureDetail(_ error: Error) -> String {
        if let error = error as? CaddyRuntimeError {
            switch error {
            case .packageUnavailable: return "Caddy package is not installed. Install Caddy in Settings › Services › Web server, then restart Vaelen."
            case .portConflict(let port): return "Caddy port \(port) is already in use."
            case .processIdentityMismatch: return "The running Caddy process identity could not be verified; it was left untouched."
            case .processFailed(let message): return message
            case .invalidConfiguration(let message): return "Caddy configuration is invalid: \(message)"
            }
        }
        if let error = error as? MySQLModuleError {
            switch error {
            case .packageMissing(let version): return "MySQL \(version) is not installed. Install it in Settings › Services › MySQL."
            case .unsupportedVersion(let version): return "MySQL \(version) is not a supported version."
            case .unsupportedArchitecture(let architecture): return "MySQL package architecture \(architecture) is not supported."
            case .verificationFailed(let detail): return "MySQL package verification failed: \(detail)"
            case .validationFailed(let detail): return "MySQL package validation failed: \(detail)"
            case .instanceVersionMismatch(let expected, let actual): return "MySQL data was initialized with version \(actual), not \(expected); it was left unchanged."
            case .notInitialized: return "MySQL is installed but not initialized. Initialize it in Settings › Services › MySQL."
            case .alreadyInitialized: return "MySQL data is already initialized."
            case .partialInitialization: return "MySQL initialization is incomplete. Reinitialize it in Settings › Services › MySQL."
            case .portConflict(let port): return "MySQL port \(port) is already in use."
            case .processIdentityMismatch: return "The running MySQL process identity could not be verified; it was left untouched."
            case .processFailed(let message): return message
            case .credentialsUnavailable: return "MySQL credentials are unavailable. Check Keychain access for Vaelen."
            }
        }
        if let error = error as? MailpitModuleError {
            switch error {
            case .packageMissing(let version): return "Mailpit \(version) is not installed. Install it in Settings › Services › Mailpit."
            case .unsupportedVersion(let version): return "Mailpit \(version) is not a supported version."
            case .verificationFailed(let detail): return "Mailpit package verification failed: \(detail)"
            case .validationFailed(let detail): return "Mailpit package validation failed: \(detail)"
            case .portConflict(let port): return "Mailpit port \(port) is already in use."
            case .processIdentityMismatch: return "The running Mailpit process identity could not be verified; it was left untouched."
            case .processFailed(let message): return message
            case .unhealthy(let message): return message
            }
        }
        if let error = error as? PHPModuleError {
            switch error {
            case .packageMissing(let version): return "PHP \(version) is not installed. Install it in Settings › PHP."
            case .unsupportedVersion(let version): return "PHP \(version) is not a supported version."
            case .unsupportedArchitecture(let architecture): return "PHP package architecture \(architecture) is not supported."
            case .verificationFailed(let detail): return "PHP package verification failed: \(detail)"
            case .validationFailed(let detail): return "PHP package validation failed: \(detail)"
            case .alreadyRunning(let version): return "PHP \(version) is already running."
            case .processIdentityMismatch: return "The running PHP-FPM process identity could not be verified; it was left untouched."
            case .processFailed(let message): return message
            case .operationInProgress(let message): return message
            default: return "PHP could not start. Open Settings › PHP and retry, or check the PHP log."
            }
        }
        if let error = error as? PostgreSQLServiceError { return error.errorDescription ?? "PostgreSQL could not start." }
        if let error = error as? ValkeyServiceError { return error.errorDescription ?? "Valkey could not start." }
        if let error = error as? LocalizedError, let description = error.errorDescription { return description }
        return String(describing: error)
    }
    func caddyInstallErrorMessage(_ error: CaddyModuleError) -> String {
        switch error {
        case .verificationUnavailable:
            return "Caddy could not be installed because no cosign verifier is available. Install cosign (brew install cosign) or set VAELEN_COSIGN_PATH, then retry."
        case .checksumMismatch:
            return "The Caddy download did not match its published checksum; nothing was installed."
        case .verificationFailed(let detail):
            return "Caddy signature verification failed: \(detail)"
        case .validationFailed(let detail):
            return "Caddy install failed validation: \(detail)"
        case .packageMissing(let version):
            return "Caddy \(version) is not installed."
        case .invalidManifest(let detail):
            return "Caddy install failed: invalid package manifest (\(detail))."
        case .unsupportedPlatform(let platform):
            return "Caddy install failed: unsupported platform \(platform)."
        case .unsupportedArchitecture(let architecture):
            return "Caddy install failed: unsupported architecture \(architecture)."
        }
    }
    func mariaDBModule() throws -> MariaDBModule { guard let mariaDB else { throw IPCErrorPayload(code: .internalError, message: "MariaDB module is not configured.") }; return mariaDB }
    func meilisearchModule() throws -> MeilisearchModule { guard let meilisearch else { throw IPCErrorPayload(code: .internalError, message: "Meilisearch module is not configured.") }; return meilisearch }
    func minioModule() throws -> MinIOModule { guard let minio else { throw IPCErrorPayload(code: .internalError, message: "MinIO module is not configured.") }; return minio }
    func typesenseModule() throws -> TypesenseModule { guard let typesense else { throw IPCErrorPayload(code: .internalError, message: "Typesense module is not configured.") }; return typesense }
    func mongoDBModule() throws -> MongoDBModule { guard let mongoDB else { throw IPCErrorPayload(code: .internalError, message: "MongoDB module is not configured.") }; return mongoDB }
    func cloudflareTunnelModule() throws -> CloudflareTunnelModule { guard let cloudflareTunnel else { throw IPCErrorPayload(code: .internalError, message: "Cloudflare Tunnel module is not configured.") }; return cloudflareTunnel }
}
