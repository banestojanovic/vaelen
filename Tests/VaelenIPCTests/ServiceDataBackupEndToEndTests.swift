import Foundation
import Darwin
import Dispatch
import XCTest
@testable import VaelenCore
@testable import VaelenIPC
@testable import VaelenDaemonSupport

final class ServiceDataBackupEndToEndTests: XCTestCase {
    func testActualValChildBacksUpAndRestoresAllSupportedEnginesThroughPrivateCore() async throws {
        guard let valPath = ProcessInfo.processInfo.environment["VAELEN_VAL_EXECUTABLE"],
              let postgresqlPackage = ProcessInfo.processInfo.environment["VAELEN_TEST_POSTGRESQL_PACKAGE_ROOT"],
              let valkeyPackage = ProcessInfo.processInfo.environment["VAELEN_TEST_VALKEY_PACKAGE_ROOT"] else {
            throw XCTSkip("Set VAELEN_VAL_EXECUTABLE, VAELEN_TEST_MYSQL_PACKAGE_ROOT, VAELEN_TEST_POSTGRESQL_PACKAGE_ROOT and VAELEN_TEST_VALKEY_PACKAGE_ROOT to run this test.")
        }
        let mysqlPackagePath = URL(fileURLWithPath: ProcessInfo.processInfo.environment["VAELEN_TEST_MYSQL_PACKAGE_ROOT"] ?? "/private/tmp/vaelen-missing-mysql-package", isDirectory: true)
        guard FileManager.default.isExecutableFile(atPath: mysqlPackagePath.appendingPathComponent("bin/mysqld").path) else { throw XCTSkip("The installed read-only MySQL 8.4.11 package is unavailable.") }
        let root = URL(fileURLWithPath: "/private/tmp/vdb-\(UUID().uuidString)", isDirectory: true)
        let hostNetworkBefore = try hostNetworkSnapshot()
        let unrelatedListener = try LoopbackListener()
        defer { unrelatedListener.close() }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.stateDirectoryURL, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let mysqlPackage = MySQLPackage(version: "8.4.11", architecture: "arm64", packagePath: mysqlPackagePath.path,
                                        serverPath: mysqlPackagePath.appendingPathComponent("bin/mysqld").path,
                                        clientPath: mysqlPackagePath.appendingPathComponent("bin/mysql").path,
                                        adminPath: mysqlPackagePath.appendingPathComponent("bin/mysqladmin").path,
                                        source: "read-only-installed-fixture", artifactSHA256: MySQLManifest.official8_4_11.artifactSHA256,
                                        signatureURL: MySQLManifest.official8_4_11.signatureURL.absoluteString, license: MySQLManifest.official8_4_11.license, installedAt: Date())
        let mysql = MySQLModule(layout: layout, port: try PostgreSQLServiceModule.availableLoopbackPort(), instanceName: "default", tcpEnabled: true, packageOverride: mysqlPackage)
        let postgresql = PostgreSQLServiceModule(layout: layout, repository: repository, packageRoot: URL(fileURLWithPath: postgresqlPackage, isDirectory: true))
        let valkey = ValkeyServiceModule(layout: layout, repository: repository, packageRoot: URL(fileURLWithPath: valkeyPackage, isDirectory: true))
        let dispatcher = try CoreRequestDispatcher(runtime: CoreRuntime(version: "test", pid: getpid()), registry: ProjectRegistry(store: store), mysql: mysql, postgresql: postgresql, valkey: valkey, serviceInstances: repository, logs: CoreLogCatalog(layout: layout))
        let paths = CoreEndpointPaths(layout: layout)
        let server = DaemonServer(paths: paths, dispatcher: dispatcher)
        let exited = DispatchSemaphore(value: 0)
        let serverTask = Task.detached { defer { exited.signal() }; try server.run() }
        var preserveRoot = false
        defer { if !preserveRoot { try? FileManager.default.removeItem(at: root) } }
        for _ in 0..<300 where !FileManager.default.fileExists(atPath: paths.socketPath) { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.socketPath))
        recordEvidence("private Core pid=\(getpid()) socket=\(paths.socketPath) fixture=\(root.path)")
        do {
            let mysqlInit = try runVal(valPath, root: root, args: ["mysql", "initialize"])
            XCTAssertEqual(mysqlInit.status, 0, "\(mysqlInit.error)\n\(mysqlInit.output)")
            let pgCreate = try runVal(valPath, root: root, args: ["service", "postgresql", "create", "backup-pg", "--json"])
            XCTAssertEqual(pgCreate.status, 0, "\(pgCreate.error)\n\(pgCreate.output)")
            let valkeyCreate = try runVal(valPath, root: root, args: ["service", "valkey", "create", "backup-cache", "--json"])
            XCTAssertEqual(valkeyCreate.status, 0, "\(valkeyCreate.error)\n\(valkeyCreate.output)")

            let mysqlData = mysql.status().datadir
            let mysqlPort = mysql.status().port
            let pgId = ServiceInstanceID(kind: .postgresql, name: try ProjectInstanceName("backup-pg"))
            let valkeyId = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("backup-cache"))
            let pgRecord = try XCTUnwrap(repository.instance(pgId))
            let valkeyRecord = try XCTUnwrap(repository.instance(valkeyId))
            let fixtures: [(String, String, String, String, Int)] = [
                ("mysql", "default", mysqlData, mysqlPackage.clientPath, mysqlPort),
                ("postgresql", "backup-pg", pgRecord.dataDirectory, postgresqlPackage + "/bin/psql", pgRecord.endpoint.portNumbers.first),
                ("valkey", "backup-cache", valkeyRecord.dataDirectory, valkeyPackage + "/bin/valkey-cli", valkeyRecord.endpoint.portNumbers.first)
            ]
            let claimsBefore = try repository.inventorySnapshot()
            for (engine, name, dataPath, clientPath, port) in fixtures {
                let startOriginal = try runVal(valPath, root: root, args: startArgs(engine, name))
                XCTAssertEqual(startOriginal.status, 0, "\(startOriginal.error)\n\(startOriginal.output)")
                let runningBundle = root.appendingPathComponent("backups/running-\(engine).bundle", isDirectory: true)
                let runningBackup = try runVal(valPath, root: root, args: ["service", "backup", "create", engine, name, runningBundle.path, "--json"])
                XCTAssertNotEqual(runningBackup.status, 0, "backup must reject a running \(engine) service")
                XCTAssertFalse(FileManager.default.fileExists(atPath: runningBundle.path))
                try setValue(engine: engine, clientPath: clientPath, dataPath: dataPath, port: port, value: "original")
                let stop = try runVal(valPath, root: root, args: stopArgs(engine, name))
                XCTAssertEqual(stop.status, 0, "\(stop.error)\n\(stop.output)")
                let bundle = root.appendingPathComponent("backups/\(engine).bundle", isDirectory: true)
                try FileManager.default.createDirectory(at: bundle.deletingLastPathComponent(), withIntermediateDirectories: true)
                let create = try runVal(valPath, root: root, args: ["service", "backup", "create", engine, name, bundle.path, "--json"])
                XCTAssertEqual(create.status, 0, "\(create.error)\n\(create.output)")
                let created = try JSONDecoder().decode(ServiceDataBackupResult.self, from: Data(create.output.utf8))
                XCTAssertEqual(created.backup?.manifest.engine, engine)
                XCTAssertEqual(created.backup?.manifest.instance, name)
                let inspect = try runVal(valPath, root: root, args: ["service", "backup", "inspect", bundle.path, "--json"])
                XCTAssertEqual(inspect.status, 0, "\(inspect.error)\n\(inspect.output)")
                let verify = try runVal(valPath, root: root, args: ["service", "backup", "verify", bundle.path, "--json"])
                XCTAssertEqual(verify.status, 0, "\(verify.error)\n\(verify.output)")
                let startChanged = try runVal(valPath, root: root, args: startArgs(engine, name))
                XCTAssertEqual(startChanged.status, 0, "\(startChanged.error)\n\(startChanged.output)")
                try setValue(engine: engine, clientPath: clientPath, dataPath: dataPath, port: port, value: "changed")
                let stopChanged = try runVal(valPath, root: root, args: stopArgs(engine, name))
                XCTAssertEqual(stopChanged.status, 0, "\(stopChanged.error)\n\(stopChanged.output)")
                let preview = try runVal(valPath, root: root, args: ["service", "backup", "preview", engine, name, bundle.path, "--json"])
                XCTAssertEqual(preview.status, 0, "\(preview.error)\n\(preview.output)")
                let previewResult = try JSONDecoder().decode(ServiceDataBackupResult.self, from: Data(preview.output.utf8))
                let token = try XCTUnwrap(previewResult.token)
                let recovery = try XCTUnwrap(previewResult.recoveryPath)
                let apply = try runVal(valPath, root: root, args: ["service", "backup", "apply", engine, name, bundle.path, "--token", token, "--json"])
                XCTAssertEqual(apply.status, 0, "\(apply.error)\n\(apply.output)")
                XCTAssertTrue(FileManager.default.fileExists(atPath: recovery), "recovery bundle missing for \(engine)")
                XCTAssertEqual(try ServiceDataBackupStore.verify(URL(fileURLWithPath: recovery)).manifest.engine, engine)
                let replay = try runVal(valPath, root: root, args: ["service", "backup", "apply", engine, name, bundle.path, "--token", token, "--json"])
                XCTAssertNotEqual(replay.status, 0, "restore preview token must be one-use for \(engine)")
                XCTAssertTrue(FileManager.default.fileExists(atPath: recovery), "one-use rejection must preserve recovery bundle for \(engine)")
                let start = try runVal(valPath, root: root, args: startArgs(engine, name))
                XCTAssertEqual(start.status, 0, "\(start.error)\n\(start.output)")
                XCTAssertEqual(try readValue(engine: engine, clientPath: clientPath, dataPath: dataPath, port: port), "original", "restored \(engine) data was not readable")
                let finalStop = try runVal(valPath, root: root, args: stopArgs(engine, name))
                XCTAssertEqual(finalStop.status, 0, "\(finalStop.error)\n\(finalStop.output)")
                let finalStatus = try runVal(valPath, root: root, args: statusArgs(engine, name))
                XCTAssertEqual(finalStatus.status, 0, "\(finalStatus.error)\n\(finalStatus.output)")
                if engine == "mysql" {
                    XCTAssertEqual(try JSONDecoder().decode(MySQLStatus.self, from: Data(finalStatus.output.utf8)).state, .stopped)
                } else {
                    let status = try JSONDecoder().decode(ServiceInstanceLifecycleResult.self, from: Data(finalStatus.output.utf8))
                    XCTAssertEqual(status.health, "stopped")
                    XCTAssertNil(status.pid)
                }
                let stalePreview = try runVal(valPath, root: root, args: ["service", "backup", "preview", engine, name, bundle.path, "--json"])
                XCTAssertEqual(stalePreview.status, 0, "\(stalePreview.error)\n\(stalePreview.output)")
                let staleToken = try XCTUnwrap(JSONDecoder().decode(ServiceDataBackupResult.self, from: Data(stalePreview.output.utf8)).token)
                let marker = URL(fileURLWithPath: dataPath, isDirectory: true).appendingPathComponent("backup-stale-preview-marker")
                try Data("target changed after preview".utf8).write(to: marker)
                let staleApply = try runVal(valPath, root: root, args: ["service", "backup", "apply", engine, name, bundle.path, "--token", staleToken, "--json"])
                XCTAssertNotEqual(staleApply.status, 0, "restore must reject changed \(engine) data after preview")
                XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path), "stale preview rejection must preserve current \(engine) target")
                try FileManager.default.removeItem(at: marker)
                if engine == "valkey" {
                    let dataDirectory = URL(fileURLWithPath: dataPath, isDirectory: true)
                    let appendOnlyDirectory = dataDirectory.appendingPathComponent("appendonlydir", isDirectory: true)
                    for (caseName, removeManifest) in [("absent-aof-directory", false), ("missing-aof-manifest", true)] {
                        if removeManifest {
                            try FileManager.default.removeItem(at: appendOnlyDirectory.appendingPathComponent("appendonly.aof.manifest"))
                        } else {
                            try FileManager.default.removeItem(at: appendOnlyDirectory)
                        }
                        let snapshotURL = dataDirectory.appendingPathComponent("dump.rdb")
                        let snapshotBefore = try Data(contentsOf: snapshotURL)
                        let recoveryStatus = try runVal(valPath, root: root, args: statusArgs(engine, name))
                        XCTAssertEqual(recoveryStatus.status, 0, "\(recoveryStatus.error)\n\(recoveryStatus.output)")
                        XCTAssertEqual(try JSONDecoder().decode(ServiceInstanceLifecycleResult.self, from: Data(recoveryStatus.output.utf8)).health, "recovery-required")
                        let damagedBundle = root.appendingPathComponent("backups/\(caseName).bundle", isDirectory: true)
                        let preserveDamaged = try runVal(valPath, root: root, args: ["service", "backup", "create", engine, name, damagedBundle.path, "--json"])
                        XCTAssertEqual(preserveDamaged.status, 0, "\(preserveDamaged.error)\n\(preserveDamaged.output)")
                        XCTAssertEqual(try ServiceDataBackupStore.verify(damagedBundle).manifest.engine, "valkey")
                        XCTAssertEqual(try Data(contentsOf: snapshotURL), snapshotBefore, "backup must preserve the recovery candidate")
                        let recoveryPreview = try runVal(valPath, root: root, args: ["service", "backup", "preview", engine, name, bundle.path, "--json"])
                        XCTAssertEqual(recoveryPreview.status, 0, "\(recoveryPreview.error)\n\(recoveryPreview.output)")
                        let recoveryResult = try JSONDecoder().decode(ServiceDataBackupResult.self, from: Data(recoveryPreview.output.utf8))
                        let recoveryPath = try XCTUnwrap(recoveryResult.recoveryPath)
                        let recoveryApply = try runVal(valPath, root: root, args: ["service", "backup", "apply", engine, name, bundle.path, "--token", try XCTUnwrap(recoveryResult.token), "--json"])
                        XCTAssertEqual(recoveryApply.status, 0, "\(recoveryApply.error)\n\(recoveryApply.output)")
                        let savedDamaged = try ServiceDataBackupStore.verify(URL(fileURLWithPath: recoveryPath))
                        XCTAssertTrue(savedDamaged.manifest.files.contains(where: { $0.path == "dump.rdb" }), "restore must retain the broken target as a recovery bundle")
                        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: recoveryPath).appendingPathComponent("data/dump.rdb")), snapshotBefore)
                        let recoverStart = try runVal(valPath, root: root, args: startArgs(engine, name))
                        XCTAssertEqual(recoverStart.status, 0, "\(recoverStart.error)\n\(recoverStart.output)")
                        XCTAssertEqual(try readValue(engine: engine, clientPath: clientPath, dataPath: dataPath, port: port), "original")
                        let recoverStop = try runVal(valPath, root: root, args: stopArgs(engine, name))
                        XCTAssertEqual(recoverStop.status, 0, "\(recoverStop.error)\n\(recoverStop.output)")
                    }
                }
            }
            XCTAssertEqual(try repository.inventorySnapshot(), claimsBefore)
            XCTAssertEqual(try repository.claims(for: pgId), [.manual(instance: pgId)])
            XCTAssertEqual(try repository.claims(for: valkeyId), [.manual(instance: valkeyId)])
            let projectURL = root.appendingPathComponent("fixture-project", isDirectory: true)
            try FileManager.default.createDirectory(at: projectURL, withIntermediateDirectories: true)
            try Data("version: 2\n".utf8).write(to: projectURL.appendingPathComponent("vaelen.yml"))
            let projectManifest = projectURL.appendingPathComponent("vaelen.yml")
            let projectBytesBefore = try Data(contentsOf: projectManifest)
            let project = try await ProjectRegistry(store: store).link(path: projectURL, name: "backup-fixture")
            let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("database"), kind: .postgresql, instance: pgId.name, version: PostgreSQLServiceModule.packageIdentifier)
            try repository.addProjectClaim(binding, materializing: pgRecord, for: try XCTUnwrap(project.id))
            let beforeRejectedPreview = try runVal(valPath, root: root, args: ["service", "backup", "preview", "postgresql", "backup-pg", root.appendingPathComponent("backups/postgresql.bundle").path])
            XCTAssertNotEqual(beforeRejectedPreview.status, 0)
            XCTAssertTrue(beforeRejectedPreview.error.localizedCaseInsensitiveContains("project"), beforeRejectedPreview.error)
            XCTAssertEqual(try Data(contentsOf: projectManifest), projectBytesBefore)
            XCTAssertEqual(try repository.claims(for: pgId), [.manual(instance: pgId), .project(projectID: try XCTUnwrap(project.id), binding: binding)])
            XCTAssertEqual(try hostNetworkSnapshot(), hostNetworkBefore, "backup and recovery must not alter host DNS, resolver files, or default route")
            XCTAssertTrue(unrelatedListener.isStillListening, "backup and recovery must leave unrelated loopback listeners untouched")
            recordEvidence("host network checks unchanged: scutil DNS, resolver files, default route; unrelated loopback listener remains bound on 127.0.0.1:\(unrelatedListener.port)")
            _ = try await shutdown(paths: paths)
            _ = try await serverTask.value
            XCTAssertEqual(exited.wait(timeout: .now() + 3), .success)
            recordEvidence("cleanup confirmed: all engine status checks stopped; private Core server exited")
        } catch {
            preserveRoot = true
            try? await shutdown(paths: paths)
            _ = try? await serverTask.value
            throw NSError(domain: "ServiceDataBackupEndToEndTests", code: 1, userInfo: [NSLocalizedDescriptionKey: "Fixture preserved at \(root.path): \(error)"])
        }
    }

    private func startArgs(_ engine: String, _ name: String) -> [String] { engine == "mysql" ? ["mysql", "start"] : ["service", engine, "start", name] }
    private func stopArgs(_ engine: String, _ name: String) -> [String] { engine == "mysql" ? ["mysql", "stop"] : ["service", engine, "stop", name] }
    private func statusArgs(_ engine: String, _ name: String) -> [String] { engine == "mysql" ? ["mysql", "status", "--json"] : ["service", engine, "status", name, "--json"] }

    private func recordEvidence(_ line: String) {
        guard let path = ProcessInfo.processInfo.environment["VAELEN_SERVICE_BACKUP_EVIDENCE"] else { return }
        let url = URL(fileURLWithPath: path)
        do {
            if !FileManager.default.fileExists(atPath: path) { FileManager.default.createFile(atPath: path, contents: nil) }
            let handle = try FileHandle(forWritingTo: url)
            try handle.seekToEnd(); try handle.write(contentsOf: Data((line + "\n").utf8)); try handle.close()
        } catch { XCTFail("Could not retain backup acceptance evidence: \(error)") }
    }

    private func hostNetworkSnapshot() throws -> String {
        let dns = try run("/usr/sbin/scutil", ["--dns"])
        guard dns.0 == 0 else { throw NSError(domain: "ServiceDataBackupEndToEndTests", code: Int(dns.0), userInfo: [NSLocalizedDescriptionKey: "Could not inspect host DNS configuration: \(dns.2)"]) }
        let route = try run("/sbin/route", ["-n", "get", "default"])
        guard route.0 == 0 else { throw NSError(domain: "ServiceDataBackupEndToEndTests", code: Int(route.0), userInfo: [NSLocalizedDescriptionKey: "Could not inspect the host default route: \(route.2)"]) }
        let resolverRoot = URL(fileURLWithPath: "/etc/resolver", isDirectory: true)
        let resolverFiles: [(String, String)]
        if FileManager.default.fileExists(atPath: resolverRoot.path) {
            resolverFiles = try FileManager.default.contentsOfDirectory(atPath: resolverRoot.path).sorted().map { name in
                let path = resolverRoot.appendingPathComponent(name)
                return (name, try Data(contentsOf: path).base64EncodedString())
            }
        } else { resolverFiles = [] }
        let resolverData = try JSONSerialization.data(withJSONObject: resolverFiles.map { ["name": $0.0, "bytes": $0.1] }, options: [.sortedKeys])
        let resolvConf = try Data(contentsOf: URL(fileURLWithPath: "/etc/resolv.conf")).base64EncodedString()
        return "\(dns.1)\n--- default route ---\n\(route.1)\n--- resolver files ---\n\(String(decoding: resolverData, as: UTF8.self))\n--- resolv.conf ---\n\(resolvConf)"
    }

    private func setValue(engine: String, clientPath: String, dataPath: String, port: Int, value: String) throws {
        switch engine {
        case "mysql":
            let credentials = URL(fileURLWithPath: dataPath).deletingLastPathComponent().appendingPathComponent("client.cnf")
            let result = try run(clientPath, ["--defaults-extra-file=\(credentials.path)", "--protocol=TCP", "--host=127.0.0.1", "--port=\(port)", "-e", "CREATE DATABASE IF NOT EXISTS backup_test; CREATE TABLE IF NOT EXISTS backup_test.value (v VARCHAR(32)); DELETE FROM backup_test.value; INSERT INTO backup_test.value VALUES ('\(value)');"])
            guard result.0 == 0 else { throw NSError(domain: "ServiceDataBackupEndToEndTests", code: Int(result.0), userInfo: [NSLocalizedDescriptionKey: result.2]) }
        case "postgresql":
            let sql = "CREATE TABLE IF NOT EXISTS public.vaelen_backup_value (v text); TRUNCATE public.vaelen_backup_value; INSERT INTO public.vaelen_backup_value VALUES ('\(value)');"
            let result = try run(clientPath, ["-h", "127.0.0.1", "-p", "\(port)", "-d", "postgres", "-c", sql])
            guard result.0 == 0 else { throw NSError(domain: "ServiceDataBackupEndToEndTests", code: Int(result.0), userInfo: [NSLocalizedDescriptionKey: result.2]) }
        default:
            let result = try run(clientPath, ["-h", "127.0.0.1", "-p", "\(port)", "SET", "vaelen:backup", value])
            guard result.0 == 0 else { throw NSError(domain: "ServiceDataBackupEndToEndTests", code: Int(result.0), userInfo: [NSLocalizedDescriptionKey: result.2]) }
        }
    }

    private func readValue(engine: String, clientPath: String, dataPath: String, port: Int) throws -> String {
        let result: (Int32, String, String)
        switch engine {
        case "mysql":
            let credentials = URL(fileURLWithPath: dataPath).deletingLastPathComponent().appendingPathComponent("client.cnf")
            result = try run(clientPath, ["--defaults-extra-file=\(credentials.path)", "--protocol=TCP", "--host=127.0.0.1", "--port=\(port)", "-N", "-s", "-e", "SELECT v FROM backup_test.value"])
        case "postgresql": result = try run(clientPath, ["-h", "127.0.0.1", "-p", "\(port)", "-d", "postgres", "-At", "-c", "SELECT v FROM public.vaelen_backup_value"])
        default: result = try run(clientPath, ["-h", "127.0.0.1", "-p", "\(port)", "--raw", "GET", "vaelen:backup"])
        }
        guard result.0 == 0 else { throw NSError(domain: "ServiceDataBackupEndToEndTests", code: Int(result.0), userInfo: [NSLocalizedDescriptionKey: result.2]) }
        return result.1.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func runVal(_ path: String, root: URL, args: [String]) throws -> (status: Int32, output: String, error: String) {
        let process = Process(); process.executableURL = URL(fileURLWithPath: path); process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(["VAELEN_TEST_SUPPORT_ROOT_ENABLED": "1", "VAELEN_TEST_SUPPORT_ROOT": root.path, "NO_COLOR": "1"]) { _, new in new }
        let result = try run(process)
        recordEvidence("val \(args.joined(separator: " "))\nexit=\(result.0)\nstdout=\(result.1)\nstderr=\(result.2)")
        return result
    }

    private func run(_ path: String, _ args: [String]) throws -> (Int32, String, String) {
        let process = Process(); process.executableURL = URL(fileURLWithPath: path); process.arguments = args
        process.environment = ProcessInfo.processInfo.environment.merging(["HOME": "/private/tmp", "LC_ALL": "C", "TZ": "UTC"]) { _, new in new }
        return try run(process)
    }

    private func run(_ process: Process) throws -> (Int32, String, String) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-backup-child-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stdoutURL = directory.appendingPathComponent("stdout")
        let stderrURL = directory.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: stdoutURL.path, contents: nil)
        FileManager.default.createFile(atPath: stderrURL.path, contents: nil)
        let stdoutHandle = try FileHandle(forWritingTo: stdoutURL)
        let stderrHandle = try FileHandle(forWritingTo: stderrURL)
        process.standardOutput = stdoutHandle
        process.standardError = stderrHandle
        let terminated = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in terminated.signal() }
        try process.run()
        if terminated.wait(timeout: .now() + 180) == .timedOut {
            process.terminate()
            if terminated.wait(timeout: .now() + 5) == .timedOut {
                _ = kill(process.processIdentifier, SIGKILL)
                _ = terminated.wait(timeout: .now() + 5)
            }
        }
        try stdoutHandle.close()
        try stderrHandle.close()
        guard !process.isRunning else { throw NSError(domain: "ServiceDataBackupEndToEndTests", code: 2, userInfo: [NSLocalizedDescriptionKey: "Child process timed out and could not be reaped: \(process.executableURL?.path ?? "unknown")"]) }
        let stdout = String(decoding: try Data(contentsOf: stdoutURL), as: UTF8.self)
        let stderr = String(decoding: try Data(contentsOf: stderrURL), as: UTF8.self)
        return (process.terminationStatus, stdout, stderr)
    }

    private func shutdown(paths: CoreEndpointPaths) async throws {
        let identity = ClientIdentity(name: "service-backup-test", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        let client = VaelenCoreClient(transport: UnixSocketTransport(path: paths.socketPath), identity: identity)
        try await client.connect()
        _ = try await client.shutdown()
        await client.disconnect()
    }

    private struct LoopbackListener {
        let descriptor: Int32
        let port: UInt16

        init() throws {
            let socketFD = socket(AF_INET, SOCK_STREAM, 0)
            guard socketFD >= 0 else { throw NSError(domain: "ServiceDataBackupEndToEndTests", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create unrelated loopback listener"]) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
            address.sin_port = 0
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(socketFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
            }
            guard bound == 0, listen(socketFD, 1) == 0 else {
                Darwin.close(socketFD)
                throw NSError(domain: "ServiceDataBackupEndToEndTests", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not bind unrelated loopback listener"])
            }
            var boundAddress = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let inspected = withUnsafeMutablePointer(to: &boundAddress) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socketFD, $0, &length) }
            }
            guard inspected == 0 else {
                Darwin.close(socketFD)
                throw NSError(domain: "ServiceDataBackupEndToEndTests", code: 5, userInfo: [NSLocalizedDescriptionKey: "Could not inspect unrelated loopback listener"])
            }
            descriptor = socketFD
            port = UInt16(bigEndian: boundAddress.sin_port)
        }

        var isStillListening: Bool {
            var address = sockaddr_in()
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            return withUnsafeMutablePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &length) }
            } == 0
        }

        func close() { Darwin.close(descriptor) }
    }
}
