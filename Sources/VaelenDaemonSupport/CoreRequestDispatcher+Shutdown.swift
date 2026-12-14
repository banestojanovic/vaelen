import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    static func waitBounded(timeout: TimeInterval, condition: @Sendable () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while await condition() {
            if Date() >= deadline { return false }
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return !(await condition()) }
        }
        return true
    }

    public func shutdownForParentExit() async -> CoreShutdownResponse {
        parentExitRequested = true
        let backupCleared = await Self.waitBounded(timeout: 30, condition: { await self.serviceDataBackupInFlight })
        if !backupCleared {
            logShutdownTiming("timed out waiting for service data backup to finish")
        }
        shutdownBegun = true
        parentExitRequested = false
        return await performShutdownOnce()
    }

    func performShutdownOnce(stopServices: Bool = true) async -> CoreShutdownResponse {
        if shutdownTask == nil || (!shutdownRunInFlight && lastShutdownResponse?.completed == false) {
            shutdownRunInFlight = true
            shutdownTask = Task { await self.performShutdown(stopServices: stopServices) }
        }
        let task = shutdownTask!
        return await task.value
    }

    func performShutdown(stopServices: Bool = true) async -> CoreShutdownResponse {
        logShutdownTiming("shutdown begin")
        logShutdownTiming("stopServices=\(stopServices)")
        php?.stopXdebugBuildsForShutdown()
        func waitForInFlight(_ component: String, _ name: String, condition: @Sendable () async -> Bool) async -> CoreShutdownComponentResult? {
            logShutdownTiming("waiting for \(name)")
            let cleared = await Self.waitBounded(timeout: 30, condition: condition)
            if cleared { return nil }
            logShutdownTiming("timed out waiting for \(name)")
            return CoreShutdownComponentResult(component: component, succeeded: false, detail: "Timed out after 30 seconds waiting for \(name) to finish; shutdown continued without it.")
        }
        let waits: [(String, String, @Sendable () async -> Bool)] = [
            ("php-package-operation", "PHP package operation", { await self.phpPackageOperationsInFlight > 0 }),
            ("node-install", "Node package installation", { await self.nodeInstallInFlight }),
            ("minio-install", "MinIO source build", { await self.minioInstallInFlight }),
            ("typesense-install", "Typesense package installation", { await self.typesenseInstallInFlight }),
            ("mongodb-install", "MongoDB package installation", { await self.mongoDBInstallInFlight }),
            ("postgresql-install", "PostgreSQL package installation", { await self.postgresqlInstallInFlight }),
            ("cloudflare-tunnel", "Cloudflare Quick Tunnel startup", { let start = await self.cloudflareTunnelStartInFlight; let stop = await self.cloudflareTunnelStopInFlight; return start || stop })
        ]
        var waitFailures = [CoreShutdownComponentResult]()
        for (component, name, condition) in waits {
            if let failure = await waitForInFlight(component, name, condition: condition) {
                waitFailures.append(failure)
            }
        }
        parkRouteMonitorTask?.cancel()
        if let parkRouteMonitorTask { await parkRouteMonitorTask.value }
        parkRouteMonitorTask = nil
        restorationTask?.cancel()
        if let restorationTask { await restorationTask.value }
        var outcomes = [CoreShutdownComponentResult]()
        outcomes.append(contentsOf: waitFailures)
        func result(_ name: String, _ body: () throws -> String) {
            do { outcomes.append(.init(component: name, succeeded: true, detail: try body())) }
            catch { outcomes.append(.init(component: name, succeeded: false, detail: String(describing: error))) }
        }
        func keptRunning(_ name: String) {
            outcomes.append(.init(component: name, succeeded: true, detail: "Kept running; stop services when quitting is off."))
        }

        do {
            let stopped = try await stopAllProjectDevProcesses()
            outcomes.append(.init(component: "project-dev-processes", succeeded: true, detail: stopped == 0 ? "No project commands were running." : "Stopped \(stopped) project command(s)."))
        } catch {
            outcomes.append(.init(component: "project-dev-processes", succeeded: false, detail: String(describing: error)))
        }

        for task in profileStopTasks.values { task.cancel() }
        profileStopTasks.removeAll()
        for recording in profileRecordings.values {
            let children = await captureToolOutput(executable: URL(fileURLWithPath: "/usr/bin/pgrep"), arguments: ["-P", String(recording.process.processIdentifier)], environment: ProcessInfo.processInfo.environment, workingDirectory: recording.root, timeout: 10)
            for line in children.text.split(separator: "\n") {
                if let childPID = Int32(line.trimmingCharacters(in: .whitespaces)) {
                    kill(childPID, SIGINT)
                }
            }
            if recording.process.isRunning { recording.process.terminate() }
        }
        profileRecordings.removeAll()
        for process in profileProcesses.values where process.isRunning {
            process.terminate()
        }
        profileProcesses.removeAll()

        if let compiledSites {
            let clean = await compiledSites.stopAll()
            outcomes.append(.init(component: "compiled-sites", succeeded: clean, detail: clean ? "Compiled site processes stopped." : "A compiled site process did not exit cleanly; check Settings → Projects."))
        }

        if let php {
            let packages = php.installedVersions()
            if packages.isEmpty { outcomes.append(.init(component: "php-fpm", succeeded: true, detail: "No installed managed PHP runtimes.")) }
            for package in packages {
                logShutdownTiming("PHP \(package.version) begin")
                result("php-fpm \(package.version)") {
                    let status = try php.stop(requestedVersion: package.version)
                    guard status.state == .stopped else { throw NSError(domain: "VaelenShutdown", code: 1, userInfo: [NSLocalizedDescriptionKey: "PHP-FPM reports \(status.health)"]) }
                    return status.health == "stopped" ? "Stopped or already stopped." : "Stopped."
                }
                logShutdownTiming("PHP \(package.version) end")
            }
        } else { outcomes.append(.init(component: "php-fpm", succeeded: true, detail: "PHP provider is not configured.")) }

        if let mysql, stopServices {
            logShutdownTiming("MySQL begin")
            result("mysql") {
                let status = try mysql.stop()
                guard status.state == .stopped || status.state == .notInstalled else { throw NSError(domain: "VaelenShutdown", code: 2, userInfo: [NSLocalizedDescriptionKey: "MySQL reports \(status.health)"]) }
                return "Stopped or already stopped."
            }
            logShutdownTiming("MySQL end")
        } else if mysql != nil { keptRunning("mysql") } else { outcomes.append(.init(component: "mysql", succeeded: true, detail: "MySQL provider is not configured.")) }

        if let mailpit, stopServices {
            logShutdownTiming("Mailpit begin")
            result("mailpit") {
                let status = try mailpit.stop()
                guard status.state == .stopped || status.state == .installed || status.state == .notInstalled else { throw NSError(domain: "VaelenShutdown", code: 3, userInfo: [NSLocalizedDescriptionKey: "Mailpit reports \(status.health)"]) }
                return "Stopped or already stopped."
            }
            logShutdownTiming("Mailpit end")
        } else if mailpit != nil { keptRunning("mailpit") } else { outcomes.append(.init(component: "mailpit", succeeded: true, detail: "Mailpit provider is not configured.")) }

        if let mariaDB, stopServices {
            result("mariadb") {
                let status = try mariaDB.stop()
                guard status.state == .stopped || status.state == .installed || status.state == .notInstalled || status.state == .conflict else { throw NSError(domain: "VaelenShutdown", code: 7, userInfo: [NSLocalizedDescriptionKey: "MariaDB reports \(status.health)"]) }
                return "MariaDB is \(status.state.rawValue)."
            }
        } else if mariaDB != nil { keptRunning("mariadb") } else { outcomes.append(.init(component: "mariadb", succeeded: true, detail: "MariaDB provider is not configured.")) }
        if let minio, stopServices {
            result("minio") {
                let status = try minio.stop()
                guard status.state == .stopped || status.state == .installed || status.state == .notInstalled || status.state == .conflict else { throw NSError(domain: "VaelenShutdown", code: 8, userInfo: [NSLocalizedDescriptionKey: "MinIO reports \(status.health)"]) }
                return "MinIO is \(status.state.rawValue)."
            }
        } else if minio != nil { keptRunning("minio") } else { outcomes.append(.init(component: "minio", succeeded: true, detail: "MinIO provider is not configured.")) }
        if let typesense, stopServices {
            result("typesense") {
                let status = try typesense.stop()
                guard status.state == .stopped || status.state == .installed || status.state == .notInstalled || status.state == .conflict else { throw NSError(domain: "VaelenShutdown", code: 9, userInfo: [NSLocalizedDescriptionKey: "Typesense reports \(status.health)"]) }
                return "Typesense is \(status.state.rawValue)."
            }
        } else if typesense != nil { keptRunning("typesense") } else { outcomes.append(.init(component: "typesense", succeeded: true, detail: "Typesense provider is not configured.")) }
        if let mongoDB, stopServices {
            result("mongodb") {
                let status = try mongoDB.stopForShutdown()
                guard status.state == .stopped || status.state == .installed || status.state == .notInstalled || status.state == .conflict else { throw NSError(domain: "VaelenShutdown", code: 10, userInfo: [NSLocalizedDescriptionKey: "MongoDB reports \(status.health)"]) }
                return "MongoDB is \(status.state.rawValue)."
            }
        } else if mongoDB != nil { keptRunning("mongodb") } else { outcomes.append(.init(component: "mongodb", succeeded: true, detail: "MongoDB provider is not configured.")) }
        if let cloudflareTunnel {
            result("cloudflare-tunnel") {
                let status = try cloudflareTunnel.stop()
                guard status.state == .stopped else { throw CloudflareTunnelError.stopUnconfirmed }
                return "Stopped the active Cloudflare Quick Tunnel."
            }
        } else { outcomes.append(.init(component: "cloudflare-tunnel", succeeded: true, detail: "Cloudflare Tunnel provider is not configured.")) }
        if let meilisearch, stopServices {
            logShutdownTiming("Meilisearch begin")
            result("meilisearch") {
                let status = try meilisearch.stop()
                guard status.state == .stopped || status.state == .installed || status.state == .notInstalled || status.state == .conflict else { throw NSError(domain: "VaelenShutdown", code: 6, userInfo: [NSLocalizedDescriptionKey: "Meilisearch reports \(status.health)"]) }
                return "Stopped or already stopped."
            }
            logShutdownTiming("Meilisearch end")
        } else if meilisearch != nil { keptRunning("meilisearch") } else { outcomes.append(.init(component: "meilisearch", succeeded: true, detail: "Meilisearch provider is not configured.")) }

        if let postgresql {
            if stopServices {
                outcomes.append(contentsOf: stopServiceInstances(kind: .postgresql) { try postgresql.stop(id: $0) })
            } else {
                keptRunning("postgresql")
            }
        } else { outcomes.append(.init(component: "postgresql", succeeded: true, detail: "PostgreSQL provider is not configured.")) }
        if let valkey {
            if stopServices {
                outcomes.append(contentsOf: stopServiceInstances(kind: .valkey) { try valkey.stop(id: $0) })
            } else {
                keptRunning("valkey")
            }
        } else { outcomes.append(.init(component: "valkey", succeeded: true, detail: "Valkey provider is not configured.")) }

        logShutdownTiming("Caddy begin")
        do {
            try await router.stop()
            let status = await router.status()
            guard status.state == .stopped else { throw NSError(domain: "VaelenShutdown", code: 4, userInfo: [NSLocalizedDescriptionKey: "Caddy reports \(status.health)"]) }
            outcomes.append(.init(component: "caddy", succeeded: true, detail: "Stopped or already stopped."))
        } catch { outcomes.append(.init(component: "caddy", succeeded: false, detail: String(describing: error))) }
        logShutdownTiming("Caddy end")

        logShutdownTiming("DNS begin")
        do {
            let status = try await dns.shutdownForQuit()
            let responderState = status.responderState
            let respondersStopped = responderState == .stopped || responderState == .exited
            guard respondersStopped else { throw NSError(domain: "VaelenShutdown", code: 5, userInfo: [NSLocalizedDescriptionKey: "DNS responder remains \(responderState.rawValue); resolver state is \(status.health)"]) }
            outcomes.append(.init(component: "dns", succeeded: true, detail: "Resolver ownership restored where recorded; owned responder is stopped."))
        } catch { outcomes.append(.init(component: "dns", succeeded: false, detail: String(describing: error))) }
        logShutdownTiming("DNS end")

        logShutdownTiming("post-DNS cleanup begin")
        do {
            let status = try await ports.shutdownCleanup()
            outcomes.append(.init(component: "standard-ports-pf", succeeded: true, detail: status.detail ?? (status.state == .absent ? "No Vaelen PF forwarding remains." : "Existing PF state was left unchanged.")))
        } catch { outcomes.append(.init(component: "standard-ports-pf", succeeded: false, detail: String(describing: error))) }
        logShutdownTiming("post-DNS cleanup end")

        let response = CoreShutdownResponse(components: outcomes)
        lastShutdownResponse = response
        shutdownRunInFlight = false
        logShutdownTiming("shutdown response ready")
        return response
    }

    func stopServiceInstances(kind: ProjectServiceKind, stop: (ServiceInstanceID) throws -> Void) -> [CoreShutdownComponentResult] {
        let component = kind.rawValue
        do {
            let entries = try assessedServiceInstanceInventory().entries.filter { $0.record.id.kind == kind }
            guard !entries.isEmpty else { return [.init(component: component, succeeded: true, detail: "No \(component) instances are registered.")] }
            return entries.map { entry in
                let name = "\(component) \(entry.record.id.name.value)"
                do {
                    try stop(entry.record.id)
                    return CoreShutdownComponentResult(component: name, succeeded: true, detail: "Stopped.")
                } catch {
                    return CoreShutdownComponentResult(component: name, succeeded: false, detail: String(describing: error))
                }
            }
        } catch {
            return [.init(component: component, succeeded: false, detail: String(describing: error))]
        }
    }
}
