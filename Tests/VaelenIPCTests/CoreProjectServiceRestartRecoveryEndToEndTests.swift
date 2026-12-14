import Foundation
import Darwin
import CryptoKit
import XCTest
@testable import VaelenCore
import VaelenIPC
import VaelenDaemonSupport

private struct CoreStatusAcceptanceEnvelope: Decodable {
    let core: CoreRuntimeStatus
}

private struct RecoveryDNSHelper: PrivilegedDNSHelper {
    func inspectTestResolver() async throws -> ResolverInspection { ResolverInspection(exists: false, content: nil, ownership: .none) }
    func installTestResolver(port: Int, replacing: ResolverFileSnapshot?) async throws -> ResolverFileSnapshot { throw DNSCapabilityError.privilegeUnavailable }
    func removeTestResolver(expected: ResolverFileSnapshot, restore: ResolverFileSnapshot) async throws { throw DNSCapabilityError.privilegeUnavailable }
}

private struct RecoveryDNSResponder: DNSResponderControlling {
    func validateExecutable() async throws {}
    func status() async -> DNSResponderStatus { DNSResponderStatus(state: .stopped) }
    func start() async throws -> DNSResponderIdentity { throw DNSCapabilityError.processFailed("recovery fixture responder is disabled") }
    func stop(expected: DNSResponderIdentity, timeout: TimeInterval) async throws -> DNSResponderStatus { DNSResponderStatus(state: .stopped) }
}

private struct DefaultServiceObservation: Decodable {
    let health: String
    let pid: Int32?
    let packageIdentifier: String?
    let executablePath: String
    let dataDirectory: String
    let endpoints: [String: String]
}

final class CoreProjectServiceRestartRecoveryEndToEndTests: XCTestCase {
    func testActualCoreProcessRestartRecoversAllProjectServicesThroughVal() async throws {
        guard let core = ProcessInfo.processInfo.environment["VAELEN_CORE_EXECUTABLE"] else {
            throw XCTSkip("Set VAELEN_CORE_EXECUTABLE to opt into the dedicated Core process restart acceptance.")
        }
        guard FileManager.default.isExecutableFile(atPath: core) else {
            XCTFail("Dedicated runner must build and provide the actual vaelend executable.")
            return
        }
        guard let val = ProcessInfo.processInfo.environment["VAELEN_VAL_EXECUTABLE"] else {
            throw XCTSkip("Set VAELEN_VAL_EXECUTABLE to opt into the dedicated Core process restart acceptance.")
        }
        guard FileManager.default.isExecutableFile(atPath: val) else {
            XCTFail("Dedicated runner must build and provide the actual val executable.")
            return
        }
        guard let supportPath = ProcessInfo.processInfo.environment["VAELEN_RESTART_FIXTURE_ROOT"] else {
            throw XCTSkip("Set VAELEN_RESTART_FIXTURE_ROOT to opt into the dedicated Core process restart acceptance.")
        }
        let fm = FileManager.default
        let support = URL(fileURLWithPath: supportPath, isDirectory: true)
        let root = support.deletingLastPathComponent()
        let layout = VaelenFilesystemLayout(rootURL: support)
        let paths = CoreEndpointPaths(layout: layout)
        guard paths.socketPath.utf8.count < 104 else { XCTFail("Private Core socket path exceeds macOS limit."); return }
        let evidence = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VAELEN_SERVICE_RECOVERY_EVIDENCE"] ?? root.appendingPathComponent("evidence").path, isDirectory: true)
        try fm.createDirectory(at: evidence, withIntermediateDirectories: true)
        var preserve = true
        var coreOne: Process?
        var coreTwo: Process?
        var records: [String: ServiceInstanceRecord] = [:]
        let project = LinkedProjectRecord(id: ProjectID(), name: "process-restart-fixture", canonicalPath: root.appendingPathComponent("project", isDirectory: true).path)
        let projectID = project.id
        do {
            for port in [3306, 1025, 8025, MailpitModule.smtpPort, MailpitModule.httpPort] { try requireAvailableLoopbackPort(port) }
            try fm.createDirectory(at: layout.stateDirectoryURL, withIntermediateDirectories: true)
            let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
            let repository = ServiceInstanceRepository(store: store)
            try ProjectRepository(store: store).upsert(project)
            let pgID = ServiceInstanceID(kind: .postgresql, name: try ProjectInstanceName("primary"))
            let vkID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("cache"))
            let mysqlID = ServiceInstanceID(kind: .mysql, name: try ProjectInstanceName("default"))
            let mailpitID = ServiceInstanceID(kind: .mailpit, name: try ProjectInstanceName("default"))
            let pgBinding = try ProjectServiceBinding(alias: ProjectBindingAlias("database"), kind: .postgresql, instance: pgID.name, version: PostgreSQLServiceModule.packageIdentifier)
            let vkBinding = try ProjectServiceBinding(alias: ProjectBindingAlias("cache"), kind: .valkey, instance: vkID.name, version: ValkeyServiceModule.packageIdentifier)
            let mysqlBinding = try ProjectServiceBinding(alias: ProjectBindingAlias("mysql"), kind: .mysql, instance: mysqlID.name, version: "mysql-8.4.11")
            let mailpitBinding = try ProjectServiceBinding(alias: ProjectBindingAlias("mail"), kind: .mailpit, instance: mailpitID.name, version: "mailpit-1.31.1")
            let pgPort = try PostgreSQLServiceModule.availableLoopbackPort()
            let vkPort = try ValkeyServiceModule.availableLoopbackPort()
            let pg = PostgreSQLServiceModule(layout: layout, repository: repository, packageRoot: layout.postgresqlPackagesDirectoryURL.appendingPathComponent(PostgreSQLServiceModule.packageIdentifier))
            let vk = ValkeyServiceModule(layout: layout, repository: repository, packageRoot: layout.valkeyPackagesDirectoryURL.appendingPathComponent(ValkeyServiceModule.packageIdentifier))
            let mysql = MySQLModule(layout: layout, manifest: .official8_4_11, port: 3306, instanceName: "default", tcpEnabled: true)
            let mailpit = MailpitModule(layout: layout)
            try mysql.initialize()
            guard let mysqlRecord = mysql.projectBindingSnapshot().record, let mailpitRecord = mailpit.projectBindingSnapshot().record else { throw FixtureError.missingRecord }
            do { records["postgresql"] = try pg.create(id: pgID, port: pgPort) } catch { throw NSError(domain: "fixture", code: 11, userInfo: [NSLocalizedDescriptionKey: "PostgreSQL fixture package validation failed at \(layout.postgresqlPackagesDirectoryURL.appendingPathComponent(PostgreSQLServiceModule.packageIdentifier).path): \(error)"]) }
            do { records["valkey"] = try vk.create(id: vkID, port: vkPort) } catch { throw NSError(domain: "fixture", code: 12, userInfo: [NSLocalizedDescriptionKey: "Valkey fixture package validation failed at \(layout.valkeyPackagesDirectoryURL.appendingPathComponent(ValkeyServiceModule.packageIdentifier).path): \(error)"]) }
            try repository.setManualClaim(for: pgID, claimed: false)
            try repository.setManualClaim(for: vkID, claimed: false)
            records["mysql"] = mysqlRecord
            records["mailpit"] = mailpitRecord
            let bindings = [pgBinding, vkBinding, mysqlBinding, mailpitBinding]
            try repository.replaceProjectClaims(bindings, materializing: [records["postgresql"]!, records["valkey"]!, mysqlRecord, mailpitRecord], for: projectID)
            let claimsBefore = try repository.projectClaims(for: projectID)
            XCTAssertEqual(Set(claimsBefore), Set(bindings))
            for (id, binding) in [(pgID, pgBinding), (vkID, vkBinding), (mysqlID, mysqlBinding), (mailpitID, mailpitBinding)] {
                XCTAssertEqual(try repository.claims(for: id), [.project(projectID: projectID, binding: binding)], "\(id.kind.rawValue) must have only its project claim")
            }
            XCTAssertTrue(try ServiceIntentStore(url: layout.stateDirectoryURL.appendingPathComponent("service-intents.json")).enabledServices().isEmpty)
            XCTAssertTrue(try RouteIntentRepository(store: store).all().isEmpty, "process restart fixture has no route state")
            let ledger = SystemModificationLedger(store: store)
            XCTAssertNil(try ledger.dnsRecord(), "process restart fixture has no DNS resolver ownership")
            XCTAssertNil(try ledger.standardPortsRecord(), "process restart fixture has no standard-port/PF ownership")
            let globalBefore = try globalNetworkSnapshot()

            let first = try launchCore(core, support: support, evidence: evidence, label: "core-one")
            coreOne = first
            try waitForSocket(paths.socketPath, process: first)
            let coreExecutable = URL(fileURLWithPath: core).resolvingSymlinksInPath().standardizedFileURL.path
            XCTAssertEqual(try processExecutablePath(first.processIdentifier), coreExecutable)
            let firstSocketIdentity = try socketIdentity(paths.socketPath)
            let firstBarrier = try runVal(val, support: support, cwd: root, args: ["status", "--json"], evidence: evidence, label: "core-one-restoration-barrier")
            XCTAssertEqual(try IPCCodec.decode(CoreStatusAcceptanceEnvelope.self, from: Data(firstBarrier.output.utf8)).core.pid, first.processIdentifier)
            let pgBefore = try waitForHealthy(val, kind: "postgresql", name: "primary", support: support, cwd: root, evidence: evidence, label: "postgresql-before")
            let vkBefore = try waitForHealthy(val, kind: "valkey", name: "cache", support: support, cwd: root, evidence: evidence, label: "valkey-before")
            let mysqlBefore = try waitForDefaultService(val, kind: "mysql", support: support, cwd: root, evidence: evidence, label: "mysql-before")
            let mailpitBefore = try waitForDefaultService(val, kind: "mailpit", support: support, cwd: root, evidence: evidence, label: "mailpit-before")
            XCTAssertEqual(pgBefore.health, "healthy"); XCTAssertEqual(vkBefore.health, "healthy")
            let pgOldPID = try XCTUnwrap(pgBefore.pid); let vkOldPID = try XCTUnwrap(vkBefore.pid)
            let mysqlOldPID = try XCTUnwrap(mysqlBefore.pid); let mailpitOldPID = try XCTUnwrap(mailpitBefore.pid)
            let pgExecutable = layout.postgresqlPackagesDirectoryURL.appendingPathComponent(PostgreSQLServiceModule.packageIdentifier).appendingPathComponent("bin/postgres").standardizedFileURL.path
            let vkExecutable = layout.valkeyPackagesDirectoryURL.appendingPathComponent(ValkeyServiceModule.packageIdentifier).appendingPathComponent("bin/valkey-server").standardizedFileURL.path
            let mysqlExecutable = layout.mysqlPackagesDirectoryURL.appendingPathComponent("8.4.11/bin/mysqld").standardizedFileURL.path
            let mailpitExecutable = layout.mailpitPackagesDirectoryURL.appendingPathComponent("1.31.1/mailpit").standardizedFileURL.path
            XCTAssertEqual(try processExecutablePath(pgOldPID), pgExecutable)
            XCTAssertEqual(try processExecutablePath(vkOldPID), vkExecutable)
            XCTAssertEqual(try processExecutablePath(mysqlOldPID), mysqlExecutable)
            XCTAssertEqual(try processExecutablePath(mailpitOldPID), mailpitExecutable)
            let pgStop = try runVal(val, support: support, cwd: root, args: ["service", "postgresql", "stop", "primary", "--json"], evidence: evidence, label: "postgresql-stop-before-restart")
            let vkStop = try runVal(val, support: support, cwd: root, args: ["service", "valkey", "stop", "cache", "--json"], evidence: evidence, label: "valkey-stop-before-restart")
            XCTAssertEqual(try IPCCodec.decode(ServiceInstanceLifecycleResult.self, from: Data(pgStop.output.utf8)).health, "stopped")
            XCTAssertEqual(try IPCCodec.decode(ServiceInstanceLifecycleResult.self, from: Data(vkStop.output.utf8)).health, "stopped")
            _ = try runVal(val, support: support, cwd: root, args: ["mysql", "stop"], evidence: evidence, label: "mysql-stop-before-restart")
            _ = try runVal(val, support: support, cwd: root, args: ["mailpit", "stop"], evidence: evidence, label: "mailpit-stop-before-restart")
            try waitForExit(pid: pgOldPID); try waitForExit(pid: vkOldPID)
            try waitForExit(pid: mysqlOldPID); try waitForExit(pid: mailpitOldPID)
            XCTAssertEqual(try repository.projectClaims(for: projectID), claimsBefore)
            try terminate(first, evidence: evidence, label: "core-one")
            coreOne = nil
            let second = try launchCore(core, support: support, evidence: evidence, label: "core-two")
            coreTwo = second
            try waitForSocket(paths.socketPath, process: second)
            XCTAssertEqual(try processExecutablePath(second.processIdentifier), coreExecutable)
            let secondSocketIdentity = try socketIdentity(paths.socketPath)
            let secondBarrier = try runVal(val, support: support, cwd: root, args: ["status", "--json"], evidence: evidence, label: "core-two-restoration-barrier")
            XCTAssertEqual(try IPCCodec.decode(CoreStatusAcceptanceEnvelope.self, from: Data(secondBarrier.output.utf8)).core.pid, second.processIdentifier)
            let pgAfter = try waitForHealthy(val, kind: "postgresql", name: "primary", support: support, cwd: root, evidence: evidence, label: "postgresql-after")
            let vkAfter = try waitForHealthy(val, kind: "valkey", name: "cache", support: support, cwd: root, evidence: evidence, label: "valkey-after")
            let mysqlAfter = try waitForDefaultService(val, kind: "mysql", support: support, cwd: root, evidence: evidence, label: "mysql-after")
            let mailpitAfter = try waitForDefaultService(val, kind: "mailpit", support: support, cwd: root, evidence: evidence, label: "mailpit-after")
            XCTAssertEqual(pgAfter.health, "healthy"); XCTAssertEqual(vkAfter.health, "healthy")
            let pgNewPID = try XCTUnwrap(pgAfter.pid); let vkNewPID = try XCTUnwrap(vkAfter.pid)
            let mysqlNewPID = try XCTUnwrap(mysqlAfter.pid); let mailpitNewPID = try XCTUnwrap(mailpitAfter.pid)
            XCTAssertNotEqual(first.processIdentifier, second.processIdentifier)
            XCTAssertNotEqual(pgNewPID, pgOldPID); XCTAssertNotEqual(vkNewPID, vkOldPID)
            XCTAssertNotEqual(mysqlNewPID, mysqlOldPID); XCTAssertNotEqual(mailpitNewPID, mailpitOldPID)
            XCTAssertEqual(try processExecutablePath(pgNewPID), pgExecutable)
            XCTAssertEqual(try processExecutablePath(vkNewPID), vkExecutable)
            XCTAssertEqual(try processExecutablePath(mysqlNewPID), mysqlExecutable)
            XCTAssertEqual(try processExecutablePath(mailpitNewPID), mailpitExecutable)
            XCTAssertEqual(pgAfter.instance?.packageIdentifier, PostgreSQLServiceModule.packageIdentifier)
            XCTAssertEqual(vkAfter.instance?.packageIdentifier, ValkeyServiceModule.packageIdentifier)
            XCTAssertEqual(mysqlAfter.packageIdentifier, "mysql-8.4.11")
            XCTAssertEqual(mailpitAfter.packageIdentifier, "mailpit-1.31.1")
            XCTAssertEqual(pgAfter.instance?.endpoint.displayEndpoints.first, records["postgresql"].map { "postgresql 127.0.0.1:\($0.endpoint.portNumbers.first)" })
            XCTAssertEqual(vkAfter.instance?.endpoint.displayEndpoints.first, records["valkey"].map { "valkey 127.0.0.1:\($0.endpoint.portNumbers.first)" })
            XCTAssertEqual(mysqlAfter.endpoints, ["port": "3306"])
            XCTAssertEqual(mailpitAfter.endpoints, ["smtpPort": String(MailpitModule.smtpPort), "httpPort": String(MailpitModule.httpPort)])
            XCTAssertEqual(mysqlAfter.dataDirectory, records["mysql"]?.dataDirectory)
            XCTAssertEqual(mailpitAfter.dataDirectory, records["mailpit"]?.dataDirectory)
            XCTAssertEqual(try repository.projectClaims(for: projectID), claimsBefore)
            let inventoryOutput = try runVal(val, support: support, cwd: root, args: ["service", "instances", "--json"], evidence: evidence, label: "core-two-service-inventory")
            let inventory = try IPCCodec.decode(ServiceInstanceInventoryResult.self, from: Data(inventoryOutput.output.utf8))
            XCTAssertEqual(inventory.entries.count, 4)
            for (kind, name, recordKey, binding) in [
                (ProjectServiceKind.postgresql, "primary", "postgresql", pgBinding),
                (.valkey, "cache", "valkey", vkBinding),
                (.mysql, "default", "mysql", mysqlBinding),
                (.mailpit, "default", "mailpit", mailpitBinding)
            ] {
                let record = try XCTUnwrap(records[recordKey])
                let identity = "\(kind.rawValue):\(name)"
                let entry = try XCTUnwrap(inventory.entries.first { $0.identity == identity }, "Missing recovered inventory entry \(identity)")
                XCTAssertEqual(entry.instance, ServiceInstanceRecordWire(record), "Recovered record changed for \(identity)")
                XCTAssertEqual(entry.owners, [.project(projectID: projectID, alias: binding.alias, version: binding.version)], "Recovered owners changed for \(identity)")
                XCTAssertEqual(try repository.claims(for: record.id), [.project(projectID: projectID, binding: binding)], "Recovered claim is not project-only for \(identity)")
            }
            XCTAssertEqual(try repository.instance(records["postgresql"]!.id), records["postgresql"])
            XCTAssertEqual(try repository.instance(records["valkey"]!.id), records["valkey"])
            XCTAssertEqual(try repository.instance(records["mysql"]!.id), records["mysql"])
            XCTAssertEqual(try repository.instance(records["mailpit"]!.id), records["mailpit"])
            XCTAssertTrue(try ServiceIntentStore(url: layout.stateDirectoryURL.appendingPathComponent("service-intents.json")).enabledServices().isEmpty, "project recovery must not change global service intents")
            let processes = "core1=\(first.processIdentifier) core2=\(second.processIdentifier) coreExecutable=\(coreExecutable) socket=\(paths.socketPath) socketIdentity=\(firstSocketIdentity)->\(secondSocketIdentity) postgresql=\(pgOldPID)->\(pgNewPID):127.0.0.1:\(records["postgresql"]!.endpoint.portNumbers.0) valkey=\(vkOldPID)->\(vkNewPID):127.0.0.1:\(records["valkey"]!.endpoint.portNumbers.0) mysql=\(mysqlOldPID)->\(mysqlNewPID):127.0.0.1:3306 mailpit=\(mailpitOldPID)->\(mailpitNewPID):127.0.0.1:\(MailpitModule.smtpPort),\(MailpitModule.httpPort) claims=4"
            for (kind, package, oldPID, newPID, port, binding) in [("postgresql", PostgreSQLServiceModule.packageIdentifier, pgOldPID, pgNewPID, records["postgresql"]!.endpoint.portNumbers.0, pgBinding), ("valkey", ValkeyServiceModule.packageIdentifier, vkOldPID, vkNewPID, records["valkey"]!.endpoint.portNumbers.0, vkBinding)] {
                let serviceExecutable = kind == "postgresql" ? pgExecutable : vkExecutable
                let record = "CORE_PROCESS_RESTART kind=\(kind) package=\(package) firstCorePID=\(first.processIdentifier) secondCorePID=\(second.processIdentifier) oldServicePID=\(oldPID) recoveredPID=\(newPID) serviceExecutable=\(serviceExecutable) port=\(port) alias=\(binding.alias.value) instance=\(binding.instance.value) claim=project-only health=healthy socket=\(paths.socketPath) coreExecutable=\(coreExecutable)"
                try Data((record + "\n" + processes + "\n").utf8).write(to: evidence.appendingPathComponent("process-\(kind).record"), options: .atomic)
            }
            for (kind, package, oldPID, newPID, port, binding, executable) in [("mysql", "mysql-8.4.11", mysqlOldPID, mysqlNewPID, 3306, mysqlBinding, mysqlExecutable), ("mailpit", "mailpit-1.31.1", mailpitOldPID, mailpitNewPID, MailpitModule.smtpPort, mailpitBinding, mailpitExecutable)] {
                let endpoints = kind == "mailpit" ? " endpoints=\(MailpitModule.smtpPort),\(MailpitModule.httpPort)" : ""
                let record = "CORE_PROCESS_RESTART kind=\(kind) package=\(package) firstCorePID=\(first.processIdentifier) secondCorePID=\(second.processIdentifier) oldServicePID=\(oldPID) recoveredPID=\(newPID) serviceExecutable=\(executable) port=\(port)\(endpoints) alias=\(binding.alias.value) instance=\(binding.instance.value) claim=project-only health=healthy socket=\(paths.socketPath) coreExecutable=\(coreExecutable)"
                try Data((record + "\n" + processes + "\n").utf8).write(to: evidence.appendingPathComponent("process-\(kind).record"), options: .atomic)
            }
            for (kind, name) in [("postgresql", "primary"), ("valkey", "cache")] {
                let result = try runVal(val, support: support, cwd: root, args: ["service", kind, "stop", name, "--json"], evidence: evidence, label: "\(kind)-final-stop")
                XCTAssertEqual(try IPCCodec.decode(ServiceInstanceLifecycleResult.self, from: Data(result.output.utf8)).health, "stopped")
            }
            _ = try runVal(val, support: support, cwd: root, args: ["mysql", "stop"], evidence: evidence, label: "mysql-final-stop")
            _ = try runVal(val, support: support, cwd: root, args: ["mailpit", "stop"], evidence: evidence, label: "mailpit-final-stop")
            try waitForExit(pid: pgNewPID); try waitForExit(pid: vkNewPID)
            try waitForExit(pid: mysqlNewPID); try waitForExit(pid: mailpitNewPID)
            XCTAssertEqual(try repository.projectClaims(for: projectID), claimsBefore)
            XCTAssertTrue(try RouteIntentRepository(store: store).all().isEmpty)
            XCTAssertNil(try ledger.dnsRecord()); XCTAssertNil(try ledger.standardPortsRecord())
            let globalAfter = try globalNetworkSnapshot()
            XCTAssertEqual(globalAfter, globalBefore, "Core process restart must not change global resolver or PF configuration")
            try ensureAssertionsPassed(after: "process restart and cleanup assertions")
            try Data("resolver_pf=unchanged sha256=\(globalAfter)\n".utf8).write(to: evidence.appendingPathComponent("global-network-state.record"), options: .atomic)
            try terminate(second, evidence: evidence, label: "core-two")
            coreTwo = nil
            try makeFixtureRemovable(root)
            try fm.removeItem(at: root)
            guard !fm.fileExists(atPath: root.path) else { throw FixtureError.rootDidNotDelete }
            preserve = false
            try Data("core_pids=\(first.processIdentifier),\(second.processIdentifier) exited=true services_stopped=true claims=4 fixture_removed=true\n".utf8).write(to: evidence.appendingPathComponent("cleanup.record"), options: .atomic)
        } catch {
            let cleanupCore = [coreTwo, coreOne].compactMap { $0 }.first(where: \.isRunning)
            if let cleanupCore, cleanupCore.isRunning {
                for (kind, name) in [("postgresql", "primary"), ("valkey", "cache")] {
                    _ = try? runVal(val, support: support, cwd: root, args: ["service", kind, "stop", name, "--json"], evidence: evidence, label: "failure-cleanup-\(kind)")
                }
                _ = try? runVal(val, support: support, cwd: root, args: ["mysql", "stop"], evidence: evidence, label: "failure-cleanup-mysql")
                _ = try? runVal(val, support: support, cwd: root, args: ["mailpit", "stop"], evidence: evidence, label: "failure-cleanup-mailpit")
            }
            if let process = coreOne, process.isRunning { try? terminate(process, evidence: evidence, label: "core-one-failure") }
            if let process = coreTwo, process.isRunning { try? terminate(process, evidence: evidence, label: "core-two-failure") }
            XCTFail("Process restart fixture preserved at \(root.path): \(error)")
        }
        if preserve { XCTFail("Fixture preserved for inspection at \(root.path)") }
    }

    private func globalNetworkSnapshot() throws -> String {
        let manager = FileManager.default
        var bytes = Data()
        let resolver = URL(fileURLWithPath: "/etc/resolver", isDirectory: true)
        if manager.fileExists(atPath: resolver.path) {
            for url in try manager.contentsOfDirectory(at: resolver, includingPropertiesForKeys: nil).sorted(by: { $0.path < $1.path }) {
                bytes.append(Data(url.lastPathComponent.utf8)); bytes.append(0); bytes.append(try Data(contentsOf: url)); bytes.append(0)
            }
        }
        let pf = URL(fileURLWithPath: "/etc/pf.conf")
        if manager.fileExists(atPath: pf.path) { bytes.append(Data("/etc/pf.conf\0".utf8)); bytes.append(try Data(contentsOf: pf)) }
        return SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    private func processExecutablePath(_ pid: Int32) throws -> String {
        var buffer = [CChar](repeating: 0, count: 4096)
        let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard count > 0 else { throw NSError(domain: "process-identity", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Cannot inspect executable for PID \(pid)"]) }
        return URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL.path
    }

    private func socketIdentity(_ path: String) throws -> String {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        guard attributes[.type] as? FileAttributeType == .typeSocket,
              let inode = attributes[.systemFileNumber] as? NSNumber,
              let owner = attributes[.ownerAccountID] as? NSNumber else {
            throw NSError(domain: "core-socket", code: 7, userInfo: [NSLocalizedDescriptionKey: "Private Core endpoint is not an owned Unix socket: \(path)"])
        }
        return "inode=\(inode) uid=\(owner)"
    }

    private func waitForHealthy(_ executable: String, kind: String, name: String, support: URL, cwd: URL, evidence: URL, label: String) throws -> ServiceInstanceLifecycleResult {
        let deadline = Date().addingTimeInterval(30)
        var last = "no response"
        var attempt = 0
        while Date() < deadline {
            attempt += 1
            let result = try runVal(executable, support: support, cwd: cwd, args: ["service", kind, "status", name, "--json"], evidence: evidence, label: "\(label)-attempt-\(attempt)")
            let status = try IPCCodec.decode(ServiceInstanceLifecycleResult.self, from: Data(result.output.utf8))
            last = status.health
            if status.health == "healthy" { return status }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw NSError(domain: "service-recovery", code: 6, userInfo: [NSLocalizedDescriptionKey: "\(kind) did not become healthy after Core startup recovery; last health=\(last); evidence=\(evidence.path)"])
    }

    private func waitForDefaultService(_ executable: String, kind: String, support: URL, cwd: URL, evidence: URL, label: String) throws -> DefaultServiceObservation {
        let args = kind == "mysql" ? ["mysql", "status", "--json"] : ["mailpit", "status", "--json"]
        let deadline = Date().addingTimeInterval(30)
        var attempt = 0
        while Date() < deadline {
            attempt += 1
            let result = try runVal(executable, support: support, cwd: cwd, args: args, evidence: evidence, label: "\(label)-attempt-\(attempt)")
            let data = Data(result.output.utf8)
            let observation: DefaultServiceObservation
            if kind == "mysql" {
                let status = try IPCCodec.decode(MySQLStatus.self, from: data)
                observation = DefaultServiceObservation(health: status.health, pid: status.pid, packageIdentifier: status.installedVersion.map { "mysql-\($0)" }, executablePath: status.executablePath, dataDirectory: status.datadir, endpoints: ["port": String(status.port)])
            } else {
                let status = try IPCCodec.decode(MailpitStatus.self, from: data)
                observation = DefaultServiceObservation(health: status.health, pid: status.pid, packageIdentifier: status.installedVersion.map { "mailpit-\($0)" }, executablePath: status.executablePath, dataDirectory: URL(fileURLWithPath: status.database).deletingLastPathComponent().path, endpoints: ["smtpPort": String(status.smtpPort), "httpPort": String(status.httpPort)])
            }
            if observation.health == "healthy" { return observation }
            Thread.sleep(forTimeInterval: 0.1)
        }
        throw NSError(domain: "service-recovery", code: 7, userInfo: [NSLocalizedDescriptionKey: "\(kind) did not become healthy after Core startup recovery; evidence=\(evidence.path)"])
    }

    private func requireAvailableLoopbackPort(_ port: Int) throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FixtureError.packageUnavailable }
        defer { close(fd) }
        var reuse: Int32 = 1
        guard setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size)) == 0 else { throw FixtureError.packageUnavailable }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        address.sin_port = UInt16(port).bigEndian
        let result = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard result == 0 else { throw NSError(domain: "fixture-port", code: Int(errno), userInfo: [NSLocalizedDescriptionKey: "Required loopback port \(port) is already occupied; no listener was signaled."]) }
    }

    private func makeFixtureRemovable(_ root: URL) throws {
        let manager = FileManager.default
        let contents = manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])
        while let url = contents?.nextObject() as? URL {
            if (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true { continue }
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: root.path)
    }

    private func launchCore(_ executable: String, support: URL, evidence: URL, label: String) throws -> Process {
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.currentDirectoryURL = support.deletingLastPathComponent()
        process.environment = ProcessInfo.processInfo.environment.filter { !["VAELEN_TEST_SUPPORT_ROOT_ENABLED", "VAELEN_TEST_SUPPORT_ROOT"].contains($0.key) }.merging(["VAELEN_TEST_SUPPORT_ROOT_ENABLED": "1", "VAELEN_TEST_SUPPORT_ROOT": support.path, "VAELEN_PARENT_PID": String(getpid())]) { _, fresh in fresh }
        let out = evidence.appendingPathComponent("\(label).stdout"), err = evidence.appendingPathComponent("\(label).stderr")
        FileManager.default.createFile(atPath: out.path, contents: nil); FileManager.default.createFile(atPath: err.path, contents: nil)
        process.standardOutput = try FileHandle(forWritingTo: out); process.standardError = try FileHandle(forWritingTo: err)
        try process.run(); return process
    }

    private func waitForSocket(_ path: String, process: Process) throws {
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline { if !process.isRunning { throw NSError(domain: "core", code: 1, userInfo: [NSLocalizedDescriptionKey: "Core exited before socket readiness"]) }; if FileManager.default.fileExists(atPath: path) { return }; Thread.sleep(forTimeInterval: 0.05) }
        throw NSError(domain: "core", code: 2, userInfo: [NSLocalizedDescriptionKey: "Core socket readiness timed out"])
    }

    private func terminate(_ process: Process, evidence: URL, label: String) throws {
        if process.isRunning { kill(process.processIdentifier, SIGTERM) }
        let deadline = Date().addingTimeInterval(5)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        guard !process.isRunning && kill(process.processIdentifier, 0) == -1 && errno == ESRCH else { throw NSError(domain: "core", code: 3, userInfo: [NSLocalizedDescriptionKey: "Core termination unconfirmed PID=\(process.processIdentifier); evidence=\(evidence.path)/\(label).stderr"]) }
    }

    private func waitForExit(pid: Int32) throws {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline { if kill(pid, 0) == -1 && errno == ESRCH { return }; Thread.sleep(forTimeInterval: 0.05) }
        throw NSError(domain: "service", code: 4, userInfo: [NSLocalizedDescriptionKey: "Service process termination unconfirmed PID=\(pid)"])
    }

    private func runVal(_ executable: String, support: URL, cwd: URL, args: [String], evidence: URL, label: String) throws -> (status: Int32, output: String) {
        let outURL = evidence.appendingPathComponent("\(label).stdout"), errURL = evidence.appendingPathComponent("\(label).stderr")
        FileManager.default.createFile(atPath: outURL.path, contents: nil); FileManager.default.createFile(atPath: errURL.path, contents: nil)
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = args; process.currentDirectoryURL = cwd
        process.environment = ProcessInfo.processInfo.environment.filter { !["VAELEN_TEST_SUPPORT_ROOT_ENABLED", "VAELEN_TEST_SUPPORT_ROOT"].contains($0.key) }.merging(["VAELEN_TEST_SUPPORT_ROOT_ENABLED": "1", "VAELEN_TEST_SUPPORT_ROOT": support.path, "NO_COLOR": "1"]) { _, fresh in fresh }
        process.standardOutput = try FileHandle(forWritingTo: outURL); process.standardError = try FileHandle(forWritingTo: errURL)
        try process.run(); let deadline = Date().addingTimeInterval(30)
        while process.isRunning && Date() < deadline { Thread.sleep(forTimeInterval: 0.05) }
        if process.isRunning { process.terminate(); let grace = Date().addingTimeInterval(3); while process.isRunning && Date() < grace { Thread.sleep(forTimeInterval: 0.05) }; if process.isRunning { throw NSError(domain: "val", code: 5, userInfo: [NSLocalizedDescriptionKey: "val termination unconfirmed; preserve \(support.path)"]) } }
        let output = String(decoding: try Data(contentsOf: outURL), as: UTF8.self)
        guard process.terminationStatus == 0 else { throw NSError(domain: "val", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "val \(args.joined(separator: " ")) failed: \(String(decoding: try Data(contentsOf: errURL), as: UTF8.self))\n\(output)"]) }
        return (process.terminationStatus, output)
    }
    private enum Runtime {
        case mysql(MySQLModule)
        case postgresql(PostgreSQLServiceModule, ServiceInstanceID)
        case valkey(ValkeyServiceModule, ServiceInstanceID)

        func record() throws -> ServiceInstanceRecord {
            switch self {
            case .mysql(let module):
                guard let record = module.projectBindingSnapshot().record else { throw FixtureError.missingRecord }
                return record
            case .postgresql(let module, let id):
                return try XCTUnwrap(try module.status(id: id).record)
            case .valkey(let module, let id):
                return try XCTUnwrap(try module.status(id: id).record)
            }
        }

        func health() throws -> (String, Int32?) {
            switch self {
            case .mysql(let module):
                let status = module.status()
                return (status.health, status.pid)
            case .postgresql(let module, let id):
                let status = try module.status(id: id)
                return (status.health, status.pid)
            case .valkey(let module, let id):
                let status = try module.status(id: id)
                return (status.health, status.pid)
            }
        }

        func start() throws {
            switch self {
            case .mysql(let module): _ = try module.start()
            case .postgresql(let module, let id): try module.start(id: id)
            case .valkey(let module, let id): try module.start(id: id)
            }
        }

        func stop() throws {
            switch self {
            case .mysql(let module): _ = try module.stop()
            case .postgresql(let module, let id): try module.stop(id: id)
            case .valkey(let module, let id): try module.stop(id: id)
            }
        }

        func dispatcher(layout: VaelenFilesystemLayout, store: SQLiteStateStore, repository: ServiceInstanceRepository, intents: ServiceIntentStore) throws -> CoreRequestDispatcher {
            let dns = DNSCapability(layout: layout, helper: RecoveryDNSHelper(), responder: RecoveryDNSResponder(), port: 49_173)
            let paths = StandardPortsPaths(anchorPath: layout.rootURL.appendingPathComponent("pf/anchor").path, pfConfPath: layout.rootURL.appendingPathComponent("pf/pf.conf").path)
            let ports = StandardPortsCapability(privileged: UnavailableStandardPortsPrivileged(paths: paths), paths: paths, portOccupied: { _ in false }, backendHealthy: { false })
            switch self {
            case .mysql(let module):
                return try CoreRequestDispatcher(runtime: .init(version: "test", pid: getpid()), registry: ProjectRegistry(store: store), mysql: module, dns: dns, ports: ports, serviceIntents: intents, serviceInstances: repository, logs: CoreLogCatalog(layout: layout))
            case .postgresql(let module, _):
                return try CoreRequestDispatcher(runtime: .init(version: "test", pid: getpid()), registry: ProjectRegistry(store: store), postgresql: module, dns: dns, ports: ports, serviceIntents: intents, serviceInstances: repository, logs: CoreLogCatalog(layout: layout))
            case .valkey(let module, _):
                return try CoreRequestDispatcher(runtime: .init(version: "test", pid: getpid()), registry: ProjectRegistry(store: store), valkey: module, dns: dns, ports: ports, serviceIntents: intents, serviceInstances: repository, logs: CoreLogCatalog(layout: layout))
            }
        }
    }

    private enum FixtureError: Error {
        case missingRecord
        case packageUnavailable
        case runtimeDidNotStop
        case rootDidNotDelete
        case processDidNotExit(Int32)
        case assertionsFailed(String)
    }

    func testFreshCoreRecoversProjectClaimedMySQLFromReopenedSQLite() async throws {
        guard let installed = MySQLModule(layout: .init()).installedVersions().first(where: { $0.version == MySQLManifest.official8_4_11.version && $0.artifactSHA256 == MySQLManifest.official8_4_11.artifactSHA256 }) else { throw XCTSkip("Installed MySQL 8.4.11 is required; no package download or install is attempted.") }
        let port = try availablePort()
        try await exercise(kind: .mysql, packageIdentifier: "mysql-\(installed.version)", port: port) { layout, _ in
            Runtime.mysql(MySQLModule(layout: layout, manifest: .official8_4_11, port: port, instanceName: "default", tcpEnabled: true, packageOverride: installed))
        }
    }

    func testFreshCoreRecoversProjectClaimedPostgreSQLFromReopenedSQLite() async throws {
        guard let package = ProcessInfo.processInfo.environment["VAELEN_TEST_POSTGRESQL_PACKAGE_ROOT"] else { throw XCTSkip("Run the Core recovery acceptance script with the verified local PostgreSQL package.") }
        let port = try PostgreSQLServiceModule.availableLoopbackPort()
        try await exercise(kind: .postgresql, packageIdentifier: PostgreSQLServiceModule.packageIdentifier, port: port) { layout, repository in
            let id = ServiceInstanceID(kind: .postgresql, name: try ProjectInstanceName("primary"))
            let module = PostgreSQLServiceModule(layout: layout, repository: repository, packageRoot: URL(fileURLWithPath: package, isDirectory: true))
            _ = try module.create(id: id, port: port)
            return Runtime.postgresql(module, id)
        }
    }

    func testFreshCoreRecoversProjectClaimedValkeyFromReopenedSQLite() async throws {
        guard let package = ProcessInfo.processInfo.environment["VAELEN_TEST_VALKEY_PACKAGE_ROOT"] else { throw XCTSkip("Run the Core recovery acceptance script with the verified local Valkey package.") }
        let port = try ValkeyServiceModule.availableLoopbackPort()
        try await exercise(kind: .valkey, packageIdentifier: ValkeyServiceModule.packageIdentifier, port: port) { layout, repository in
            let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("primary"))
            let module = ValkeyServiceModule(layout: layout, repository: repository, packageRoot: URL(fileURLWithPath: package, isDirectory: true))
            _ = try module.create(id: id, port: port)
            return Runtime.valkey(module, id)
        }
    }

    private func exercise(kind: ProjectServiceKind, packageIdentifier: String, port: Int, makeRuntime: (VaelenFilesystemLayout, ServiceInstanceRepository) throws -> Runtime) async throws {
        let root = URL(fileURLWithPath: "/private/tmp/vcore-restart-\(UUID().uuidString)", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.stateDirectoryURL, withIntermediateDirectories: true)
        let database = layout.databaseURL
        let instanceName = try ProjectInstanceName(kind == .mysql ? "default" : "primary")
        let id = ServiceInstanceID(kind: kind, name: instanceName)
        let project = LinkedProjectRecord(id: ProjectID(), name: "restart-fixture", canonicalPath: root.appendingPathComponent("project", isDirectory: true).path)
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("service"), kind: kind, instance: instanceName, version: packageIdentifier)
        var preserveRoot = false
        defer { if !preserveRoot { try? FileManager.default.removeItem(at: root) } }
        do {
            let first = try await firstCoreScope(layout: layout, database: database, project: project, binding: binding, id: id, packageIdentifier: packageIdentifier, port: port, makeRuntime: makeRuntime)
            try ensureAssertionsPassed(after: "first Core scope")
            let restarted = try await reopenedCoreScope(layout: layout, database: database, project: project, binding: binding, id: id, packageIdentifier: packageIdentifier, port: port, makeRuntime: makeRuntime)
            try ensureAssertionsPassed(after: "reopened Core scope")
            XCTAssertEqual(restarted.record, first.record)
            XCTAssertEqual(restarted.record.id, id)
            XCTAssertEqual(restarted.record.packageIdentifier, packageIdentifier)
            XCTAssertEqual(restarted.record.endpoint.portNumbers.first, port)
            XCTAssertEqual(restarted.health, "healthy")
            XCTAssertNotNil(restarted.pid)
            XCTAssertNotEqual(restarted.pid, first.pid)
            XCTAssertEqual(restarted.claims, [binding])
            XCTAssertFalse(restarted.intents.contains("mysql"), "project-claimed MySQL recovery must not enable global MySQL intent")
            try ensureAssertionsPassed(after: "recovery assertions")
            try confirmStopped(restarted.runtime, pid: restarted.pid)
            try ensureAssertionsPassed(after: "runtime shutdown")
            try FileManager.default.removeItem(at: root)
            guard !FileManager.default.fileExists(atPath: root.path) else { throw FixtureError.rootDidNotDelete }
            preserveRoot = true
            let line = "CORE_PROJECT_SERVICE_RESTART kind=\(kind.rawValue) package=\(packageIdentifier) previousPID=\(first.pid) recoveredPID=\(restarted.pid ?? -1) port=\(port) health=healthy claims=1 globalMySQLIntent=off cleanup=confirmed stoppedPID=\(restarted.pid ?? -1)"
            print(line)
            if let path = ProcessInfo.processInfo.environment["VAELEN_SERVICE_RECOVERY_EVIDENCE"] {
                try Data((line + "\n").utf8).write(to: URL(fileURLWithPath: path).appendingPathComponent("\(kind.rawValue).record"), options: .atomic)
            }
        } catch {
            preserveRoot = true
            throw NSError(domain: "CoreProjectServiceRestartRecovery", code: 1, userInfo: [NSLocalizedDescriptionKey: "Fixture root preserved at \(root.path): \(error)"])
        }
    }

    private func firstCoreScope(layout: VaelenFilesystemLayout, database: URL, project: LinkedProjectRecord, binding: ProjectServiceBinding, id: ServiceInstanceID, packageIdentifier: String, port: Int, makeRuntime: (VaelenFilesystemLayout, ServiceInstanceRepository) throws -> Runtime) async throws -> (record: ServiceInstanceRecord, pid: Int32) {
        let store = try SQLiteStateStore(databaseURL: database)
        let repository = ServiceInstanceRepository(store: store)
        let runtime = try makeRuntime(layout, repository)
        defer {
            if let status = try? runtime.health(), status.0 != "stopped" {
                try? confirmStopped(runtime, pid: status.1)
            }
        }
        if case .mysql(let module) = runtime { try module.initialize() }
        let record = try runtime.record()
        XCTAssertEqual(record.id, id)
        XCTAssertEqual(record.packageIdentifier, packageIdentifier)
        XCTAssertEqual(record.endpoint.portNumbers.first, port)
        try ProjectRepository(store: store).upsert(project)
        try repository.replaceProjectClaims([binding], materializing: [record], for: project.id)
        let intents = ServiceIntentStore(url: layout.stateDirectoryURL.appendingPathComponent("service-intents.json"))
        let dispatcher = try runtime.dispatcher(layout: layout, store: store, repository: repository, intents: intents)
        await dispatcher.restoreServicesOnStartup()
        let barrier = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status = barrier.response.result else { throw FixtureError.missingRecord }
        let healthy = try runtime.health()
        XCTAssertEqual(healthy.0, "healthy")
        let previousPID = try XCTUnwrap(healthy.1)
        try confirmStopped(runtime, pid: previousPID)
        let shutdown = await dispatcher.shutdownForParentExit()
        XCTAssertTrue(shutdown.completed)
        XCTAssertTrue(shutdown.components.allSatisfy(\.succeeded))
        return (record, previousPID)
    }

    private func ensureAssertionsPassed(after scope: String) throws {
        if (testRun?.failureCount ?? 0) > 0 { throw FixtureError.assertionsFailed(scope) }
    }

    private func reopenedCoreScope(layout: VaelenFilesystemLayout, database: URL, project: LinkedProjectRecord, binding: ProjectServiceBinding, id: ServiceInstanceID, packageIdentifier: String, port: Int, makeRuntime: (VaelenFilesystemLayout, ServiceInstanceRepository) throws -> Runtime) async throws -> (record: ServiceInstanceRecord, claims: [ProjectServiceBinding], health: String, pid: Int32?, intents: Set<String>, runtime: Runtime) {
        let store = try SQLiteStateStore(databaseURL: database)
        let repository = ServiceInstanceRepository(store: store)
        let runtime = try makeRuntime(layout, repository)
        defer {
            if let status = try? runtime.health(), status.0 != "stopped" {
                try? confirmStopped(runtime, pid: status.1)
            }
        }
        let before = try XCTUnwrap(repository.instance(id))
        XCTAssertEqual(before.packageIdentifier, packageIdentifier)
        XCTAssertEqual(before.endpoint.portNumbers.first, port)
        XCTAssertEqual(try repository.projectClaims(for: project.id), [binding])
        let intents = ServiceIntentStore(url: layout.stateDirectoryURL.appendingPathComponent("service-intents.json"))
        let dispatcher = try runtime.dispatcher(layout: layout, store: store, repository: repository, intents: intents)
        await dispatcher.restoreServicesOnStartup()
        let barrier = await dispatcher.dispatch(IPCRequest(method: .status), handshaken: true)
        guard case .status = barrier.response.result else { throw FixtureError.missingRecord }
        let observed = try runtime.health()
        XCTAssertEqual(try repository.instance(id), before)
        XCTAssertEqual(try repository.projectClaims(for: project.id), [binding])
        let shutdown = await dispatcher.shutdownForParentExit()
        XCTAssertTrue(shutdown.completed)
        XCTAssertTrue(shutdown.components.allSatisfy(\.succeeded))
        return (before, try repository.projectClaims(for: project.id), observed.0, observed.1, try intents.enabledServices(), runtime)
    }

    private func confirmStopped(_ runtime: Runtime, pid: Int32?) throws {
        try runtime.stop()
        guard try runtime.health().0 == "stopped" else { throw FixtureError.runtimeDidNotStop }
        if let pid {
            let deadline = Date().addingTimeInterval(5)
            while Date() < deadline {
                if kill(pid, 0) == -1 && errno == ESRCH { return }
                usleep(50_000)
            }
            throw FixtureError.processDidNotExit(pid)
        }
    }

    private func availablePort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw FixtureError.packageUnavailable }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        address.sin_port = 0
        guard withUnsafePointer(to: &address, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }) == 0 else { throw FixtureError.packageUnavailable }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        guard withUnsafeMutablePointer(to: &actual, { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }) == 0 else { throw FixtureError.packageUnavailable }
        return Int(UInt16(bigEndian: actual.sin_port))
    }
}
