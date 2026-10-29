import Foundation
import Darwin
import XCTest
@testable import VaelenCore

final class ValkeyServiceLifecycleTests: XCTestCase {
    func testMissingPinnedPackageRefusesCreationWithoutClaimOrData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-lifecycle-\\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let module = ValkeyServiceModule(layout: layout, repository: repository)
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("cache"))

        XCTAssertThrowsError(try module.create(id: id, port: 16379)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .unsupportedPackage)
        }
        XCTAssertNil(try repository.instance(id))
        XCTAssertFalse(try repository.isManuallyClaimed(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.valkeyInstancesDirectoryURL.appendingPathComponent("cache").path))
    }

    func testPrepareUpdateRefusesRecoveryRequiredSourceBeforeJournalOrBundle() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-update-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let sourceID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("source"))
        let data = layout.valkeyInstancesDirectoryURL.appendingPathComponent("source/data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let rdb = Data("preserve the recovery candidate".utf8)
        try rdb.write(to: data.appendingPathComponent("dump.rdb"))
        let source = try ServiceInstanceRecord(id: sourceID, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: try ValkeyServiceModule.availableLoopbackPort()), dataDirectory: data.path)
        try repository.saveManuallyClaimedInstance(source)
        let module = ValkeyServiceModule(layout: layout, repository: repository)
        let bundleParent = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleParent, withIntermediateDirectories: true)
        let bundle = bundleParent.appendingPathComponent("source.bundle", isDirectory: true)

        XCTAssertThrowsError(try module.prepareUpdate(sourceID: sourceID, targetID: .init(kind: .valkey, name: try ProjectInstanceName("target")), targetPackageIdentifier: "valkey-9.1.3", targetPort: try ValkeyServiceModule.availableLoopbackPort(), recoveryBundleURL: bundle))

        XCTAssertEqual(try Data(contentsOf: data.appendingPathComponent("dump.rdb")), rdb)
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.path))
        XCTAssertTrue(try repository.unfinishedValkeyUpdates().isEmpty)
        XCTAssertEqual(try repository.instance(sourceID), source)
        XCTAssertTrue(try repository.isManuallyClaimed(sourceID))
    }

    func testPrepareUpdateRejectsTargetPackageWithOnlyVersionSubstringMatch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-update-package-version-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let packageRoot = root.appendingPathComponent("packages/valkey-9.1.2", isDirectory: true)
        try createPackageStandIn(at: packageRoot, version: "9.1.2")
        try createPackageStandIn(at: layout.valkeyPackagesDirectoryURL.appendingPathComponent("valkey-9.1.3", isDirectory: true), version: "9.1.30")
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let sourceID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("source"))
        let data = layout.valkeyInstancesDirectoryURL.appendingPathComponent("source/data", isDirectory: true)
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        let source = try ServiceInstanceRecord(id: sourceID, packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: try ValkeyServiceModule.availableLoopbackPort()), dataDirectory: data.path)
        try repository.saveManuallyClaimedInstance(source)
        let bundleParent = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleParent, withIntermediateDirectories: true)
        let bundle = bundleParent.appendingPathComponent("source.bundle", isDirectory: true)
        let module = ValkeyServiceModule(layout: layout, repository: repository, packageRoot: packageRoot)

        XCTAssertThrowsError(try module.prepareUpdate(sourceID: sourceID, targetID: .init(kind: .valkey, name: try ProjectInstanceName("target")), targetPackageIdentifier: "valkey-9.1.3", targetPort: try ValkeyServiceModule.availableLoopbackPort(), recoveryBundleURL: bundle))
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.path))
        XCTAssertTrue(try repository.unfinishedValkeyUpdates().isEmpty)
    }

    func testPrepareUpdateCreatesVerifiedRecoveryBundleAndLeavesSourceAndClaimsUnchanged() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-update-preparation-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let packageRoot: URL
        if let packagePath = ProcessInfo.processInfo.environment["VAELEN_TEST_VALKEY_PACKAGE_ROOT"] {
            packageRoot = URL(fileURLWithPath: packagePath, isDirectory: true)
        } else {
            packageRoot = root.appendingPathComponent("packages/valkey-9.1.2", isDirectory: true)
            try createPackageStandIn(at: packageRoot, version: "9.1.2")
        }
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let sourceID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("source"))
        let data = layout.valkeyInstancesDirectoryURL.appendingPathComponent("source/data", isDirectory: true)
        let appendOnly = data.appendingPathComponent("appendonlydir", isDirectory: true)
        try FileManager.default.createDirectory(at: appendOnly, withIntermediateDirectories: true)
        let rdb = Data("rdb recovery copy".utf8)
        let aof = Data("aof recovery copy".utf8)
        try rdb.write(to: data.appendingPathComponent("dump.rdb"))
        try Data("appendonly.aof.1.incr.aof\n".utf8).write(to: appendOnly.appendingPathComponent("appendonly.aof.manifest"))
        try aof.write(to: appendOnly.appendingPathComponent("appendonly.aof.1.incr.aof"))
        let source = try ServiceInstanceRecord(id: sourceID, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: try ValkeyServiceModule.availableLoopbackPort()), dataDirectory: data.path)
        try repository.saveManuallyClaimedInstance(source)
        let projectDirectory = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        guard let projectID = try await ProjectRegistry(store: store).link(path: projectDirectory).id else { return XCTFail("linked project lacks an id") }
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("cache"), kind: .valkey, instance: sourceID.name, version: source.packageIdentifier)
        try repository.replaceProjectClaims([binding], for: projectID)
        let originalClaims = try repository.claims(for: sourceID)
        let originalDataDigest = try ServiceDataBackupStore.digestTree(data)
        let bundleParent = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: bundleParent, withIntermediateDirectories: true)
        let bundle = bundleParent.appendingPathComponent("source-v1.bundle", isDirectory: true)
        let targetPackage = layout.valkeyPackagesDirectoryURL.appendingPathComponent("valkey-9.1.3", isDirectory: true)
        try createPackageStandIn(at: targetPackage, version: "9.1.3")
        let module = ValkeyServiceModule(layout: layout, repository: repository, packageRoot: packageRoot)
        let targetID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("source-v2"))
        let targetPort = try ValkeyServiceModule.availableLoopbackPort()

        let prepared = try module.prepareUpdate(sourceID: sourceID, targetID: targetID, targetPackageIdentifier: "valkey-9.1.3", targetPort: targetPort, recoveryBundleURL: bundle)

        XCTAssertEqual(prepared.operation.phase, .backupReady)
        XCTAssertEqual(prepared.operation.source, source)
        XCTAssertEqual(prepared.operation.target.id, targetID)
        XCTAssertEqual(prepared.operation.target.packageIdentifier, "valkey-9.1.3")
        XCTAssertEqual(prepared.operation.recoveryBundleSHA256, prepared.recoveryBundle.bundleSHA256)
        XCTAssertEqual(prepared.recoveryBundle.manifest.engine, "valkey")
        XCTAssertEqual(prepared.recoveryBundle.manifest.instance, sourceID.name.value)
        XCTAssertEqual(prepared.recoveryBundle.manifest.packageIdentifier, source.packageIdentifier)
        XCTAssertEqual(Set(prepared.sourceClaims), Set(originalClaims))
        XCTAssertEqual(try repository.claims(for: sourceID), originalClaims)
        XCTAssertEqual(try repository.instance(sourceID), source)
        XCTAssertNil(try repository.instance(targetID), "preparing the source backup must not materialize or claim the target")
        XCTAssertEqual(try ServiceDataBackupStore.inspect(bundle), prepared.recoveryBundle)
        XCTAssertEqual(try ServiceDataBackupStore.digestTree(data), originalDataDigest)
        XCTAssertEqual(try Data(contentsOf: data.appendingPathComponent("dump.rdb")), rdb)
        XCTAssertEqual(try Data(contentsOf: appendOnly.appendingPathComponent("appendonly.aof.1.incr.aof")), aof)

        let conflictingID = ServiceInstanceID(kind: .postgresql, name: try ProjectInstanceName("port-owner"))
        let conflicting = try ServiceInstanceRecord(id: conflictingID, packageIdentifier: "postgresql-18.6",
            endpoint: .postgresql(port: targetPort), dataDirectory: root.appendingPathComponent("port-owner-data").path)
        try repository.saveInstance(conflicting)
        XCTAssertThrowsError(try module.materializeUpdateTarget(operationID: prepared.operation.id))
        XCTAssertEqual(try repository.valkeyUpdate(id: prepared.operation.id)?.phase, .backupReady)
        try repository.removeStoppedInstance(conflictingID)

        let copied = try module.materializeUpdateTarget(operationID: prepared.operation.id)
        let targetData = URL(fileURLWithPath: copied.target.dataDirectory, isDirectory: true)
        XCTAssertEqual(copied.phase, .dataCopied)
        XCTAssertEqual(copied.copiedDataSHA256, originalDataDigest)
        XCTAssertEqual(try repository.instance(targetID), copied.target)
        XCTAssertTrue(try repository.claims(for: targetID).isEmpty)
        XCTAssertEqual(try ServiceDataBackupStore.digestTree(targetData), originalDataDigest)
        XCTAssertEqual(try Data(contentsOf: targetData.appendingPathComponent("dump.rdb")), rdb)
        XCTAssertEqual(try repository.instance(sourceID), source)
        XCTAssertEqual(try ServiceDataBackupStore.digestTree(data), originalDataDigest)
        XCTAssertEqual(try repository.valkeyUpdate(id: copied.id), copied)
        XCTAssertEqual(try module.status(id: targetID).health, "update-in-progress")
        XCTAssertThrowsError(try module.start(id: targetID))
        XCTAssertThrowsError(try module.remove(id: targetID))
    }

    func testActualValkeyUpdateStartsTargetAndMatchesCallerProbes() throws {
        guard let sourcePath = ProcessInfo.processInfo.environment["VAELEN_TEST_VALKEY_PACKAGE_ROOT"],
              let targetPath = ProcessInfo.processInfo.environment["VAELEN_TEST_VALKEY_UPDATE_PACKAGE_ROOT"] else {
            throw XCTSkip("Run Scripts/tests/valkey-service-lifecycle-test.sh to supply both exact Valkey packages.")
        }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-update-real-\(UUID().uuidString)", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root)
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let targetPackage = layout.valkeyPackagesDirectoryURL.appendingPathComponent("valkey-9.1.3", isDirectory: true)
        try FileManager.default.createDirectory(at: layout.valkeyPackagesDirectoryURL, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: targetPath, isDirectory: true), to: targetPackage)
        let module = ValkeyServiceModule(layout: layout, repository: repository, packageRoot: URL(fileURLWithPath: sourcePath, isDirectory: true))
        let sourceID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("source"))
        let source = try module.create(id: sourceID, port: ValkeyServiceModule.availableLoopbackPort())
        let targetID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("source-v2"))
        var preserveRoot = false
        defer {
            if !preserveRoot {
                for id in [sourceID, targetID] {
                    do { try module.stop(id: id) }
                    catch { preserveRoot = true }
                }
                if !preserveRoot { try? FileManager.default.removeItem(at: root) }
            }
        }
        let key = "update-acceptance-key", value = "caller-selected-value"
        try module.start(id: sourceID)
        let sourceCLI = URL(fileURLWithPath: sourcePath).appendingPathComponent("bin/valkey-cli").path
        XCTAssertEqual(try runPackageExecutable(sourceCLI, ["-h", "127.0.0.1", "-p", "\(source.endpoint.portNumbers.first)", "SET", key, value]).status, 0)
        try module.stop(id: sourceID)
        let sourceClaims = try repository.claims(for: sourceID)
        let sourceDigest = try ServiceDataBackupStore.digestTree(URL(fileURLWithPath: source.dataDirectory, isDirectory: true))
        let backupParent = root.appendingPathComponent("recovery", isDirectory: true)
        try FileManager.default.createDirectory(at: backupParent, withIntermediateDirectories: true)
        let bundle = backupParent.appendingPathComponent("source.bundle", isDirectory: true)
        let targetPort = try ValkeyServiceModule.availableLoopbackPort()

        let prepared = try module.prepareUpdate(sourceID: sourceID, targetID: targetID, targetPackageIdentifier: "valkey-9.1.3", targetPort: targetPort, recoveryBundleURL: bundle)
        let copied = try module.materializeUpdateTarget(operationID: prepared.operation.id)
        let verified = try module.startAndVerifyUpdateTarget(operationID: copied.id, probes: [try ValkeyUpdateProbe(key: key, expectedValue: value)])

        XCTAssertEqual(verified.phase, .verified)
        XCTAssertEqual(verified.probeResults, [ValkeyUpdateProbeResult(key: key, matched: true)])
        XCTAssertEqual(try module.status(id: targetID).health, "healthy")
        XCTAssertEqual(try module.status(id: sourceID).health, "stopped")
        XCTAssertEqual(try repository.claims(for: sourceID), sourceClaims)
        XCTAssertTrue(try repository.claims(for: targetID).isEmpty)
        XCTAssertEqual(try ServiceDataBackupStore.digestTree(URL(fileURLWithPath: source.dataDirectory, isDirectory: true)), sourceDigest)
        XCTAssertEqual(try ServiceDataBackupStore.inspect(bundle), prepared.recoveryBundle)
        try module.stop(id: targetID)
    }

    func testCoreRestartMarksUnfinishedUpdateRecoveryRequiredWithoutStartingOrChangingData() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-update-restart-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let packageRoot = root.appendingPathComponent("packages/valkey-9.1.2", isDirectory: true)
        try createPackageStandIn(at: packageRoot, version: "9.1.2")
        try createPackageStandIn(at: layout.valkeyPackagesDirectoryURL.appendingPathComponent("valkey-9.1.3", isDirectory: true), version: "9.1.3")
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let sourceID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("source"))
        let firstModule = ValkeyServiceModule(layout: layout, repository: repository, packageRoot: packageRoot)
        let source = try firstModule.create(id: sourceID, port: ValkeyServiceModule.availableLoopbackPort())
        let targetID = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("source-v2"))
        let backupParent = root.appendingPathComponent("backups", isDirectory: true)
        try FileManager.default.createDirectory(at: backupParent, withIntermediateDirectories: true)
        let prepared = try firstModule.prepareUpdate(sourceID: sourceID, targetID: targetID,
            targetPackageIdentifier: "valkey-9.1.3", targetPort: ValkeyServiceModule.availableLoopbackPort(),
            recoveryBundleURL: backupParent.appendingPathComponent("source.bundle", isDirectory: true))
        let operation = try firstModule.materializeUpdateTarget(operationID: prepared.operation.id)
        let targetRoot = layout.valkeyInstancesDirectoryURL.appendingPathComponent("source-v2", isDirectory: true)
        let targetBytes = Data("preserve copied candidate".utf8)
        try targetBytes.write(to: targetRoot.appendingPathComponent("data/preserve.bin"))
        let targetDigest = try ServiceDataBackupStore.digestTree(URL(fileURLWithPath: operation.target.dataDirectory))
        let processEvidence = Data("retain observed target evidence".utf8)
        let evidenceURL = layout.rootURL.appendingPathComponent("runtime/valkey/source-v2/process.json")
        try FileManager.default.createDirectory(at: evidenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try processEvidence.write(to: evidenceURL)

        let restartedRepository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let restartedModule = ValkeyServiceModule(layout: layout, repository: restartedRepository, packageRoot: packageRoot)
        let recoveredOperations = try restartedModule.recoverInterruptedUpdates()
        XCTAssertEqual(recoveredOperations.map(\.id), [operation.id])
        XCTAssertEqual(recoveredOperations.first?.phase, .recoveryRequired)
        XCTAssertEqual(try restartedModule.recoverInterruptedUpdates(), [])
        let recovered = try XCTUnwrap(restartedRepository.valkeyUpdate(id: operation.id))
        XCTAssertEqual(recovered.phase, .recoveryRequired)
        XCTAssertEqual(recovered.targetProcessEvidence, processEvidence)
        XCTAssertEqual(try ServiceDataBackupStore.digestTree(URL(fileURLWithPath: operation.target.dataDirectory)), targetDigest)
        XCTAssertEqual(try Data(contentsOf: targetRoot.appendingPathComponent("data/preserve.bin")), targetBytes)
        XCTAssertEqual(try restartedRepository.claims(for: sourceID), [.manual(instance: sourceID)])
        XCTAssertTrue(try restartedRepository.claims(for: targetID).isEmpty)
        XCTAssertEqual(try restartedModule.status(id: sourceID).health, "update-in-progress")
        XCTAssertEqual(try restartedModule.status(id: targetID).health, "update-in-progress")
        XCTAssertThrowsError(try restartedModule.start(id: targetID)) { error in
            guard case ValkeyServiceError.updateSourceUnavailable(let reason) = error else { return XCTFail("unexpected start error: \(error)") }
            XCTAssertTrue(reason.contains("unfinished update operation"))
        }
        XCTAssertEqual(try restartedRepository.valkeyUpdate(id: operation.id), recovered)
    }

    func testMissingDataDirectoryIsBlockedAndStartDoesNotCreateRuntimeFiles() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-missing-data-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("missing"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: 16379), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)

        XCTAssertEqual(try module.status(id: id).health, "data-directory-invalid")
        XCTAssertThrowsError(try module.start(id: id)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .invalidDataDirectory)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dataDirectory.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("runtime/valkey/missing").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.logsDirectoryURL.appendingPathComponent("valkey/missing.log").path))
    }

    func testEmptyDataDirectoryPassesReadinessBeforePackageLookup() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-empty-data-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let store = try SQLiteStateStore(databaseURL: layout.databaseURL)
        let repository = ServiceInstanceRepository(store: store)
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("empty"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: 16379), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)

        XCTAssertEqual(try module.status(id: id).health, "stopped")
        XCTAssertThrowsError(try module.start(id: id)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .unsupportedPackage)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataDirectory.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dataDirectory.path).isEmpty)
    }

    func testRDBSnapshotWithoutAppendOnlyManifestRequiresExplicitRecovery() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-rdb-recovery-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("snapshot"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        try FileManager.default.createDirectory(at: dataDirectory, withIntermediateDirectories: true)
        let snapshot = Data("preserve this recovery candidate".utf8)
        try snapshot.write(to: dataDirectory.appendingPathComponent("dump.rdb"))
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: try ValkeyServiceModule.availableLoopbackPort()), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)

        XCTAssertEqual(try module.status(id: id).health, "recovery-required")
        XCTAssertEqual(try module.backupReadiness(id: id).health, "recovery-required")
        if geteuid() != 0 {
            let runtimeDirectory = layout.rootURL.appendingPathComponent("runtime/valkey/\(id.name.value)", isDirectory: true)
            try FileManager.default.createDirectory(at: runtimeDirectory, withIntermediateDirectories: true)
            defer {
                try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: runtimeDirectory.path)
                try? FileManager.default.removeItem(at: runtimeDirectory)
            }
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: runtimeDirectory.path)
            XCTAssertEqual(try module.backupReadiness(id: id).health, "identity-unverified", "an inaccessible evidence path must block maintenance")
        }
        let listener = try LoopbackListener(port: record.endpoint.portNumbers.first)
        XCTAssertEqual(try module.backupReadiness(id: id).health, "identity-unverified", "recovery-required data must not bypass a busy endpoint")
        listener.close()
        let evidenceURL = layout.rootURL.appendingPathComponent("runtime/valkey/\(id.name.value)/process.json")
        try FileManager.default.createDirectory(at: evidenceURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("{\"pid\":2147483646,\"startedAt\":\"unknown\",\"executable\":\"unknown\",\"command\":\"unknown\",\"dataDirectory\":\"unknown\",\"port\":1,\"cliPath\":\"unknown\"}".utf8).write(to: evidenceURL)
        XCTAssertEqual(try module.backupReadiness(id: id).health, "identity-unverified", "unreconciled process evidence must block maintenance")
        try FileManager.default.removeItem(at: evidenceURL)
        try FileManager.default.removeItem(at: evidenceURL.deletingLastPathComponent())
        XCTAssertThrowsError(try module.start(id: id)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .recoveryRequired)
        }
        XCTAssertThrowsError(try module.remove(id: id))
        XCTAssertTrue(try repository.isManuallyClaimed(id))
        XCTAssertEqual(try Data(contentsOf: dataDirectory.appendingPathComponent("dump.rdb")), snapshot)
        XCTAssertFalse(FileManager.default.fileExists(atPath: layout.rootURL.appendingPathComponent("runtime/valkey/snapshot").path))

        let appendOnlyDirectory = dataDirectory.appendingPathComponent("appendonlydir", isDirectory: true)
        try FileManager.default.createDirectory(at: appendOnlyDirectory, withIntermediateDirectories: true)
        XCTAssertEqual(try module.status(id: id).health, "recovery-required")
        XCTAssertEqual(try module.backupReadiness(id: id).health, "recovery-required")
        XCTAssertThrowsError(try module.start(id: id)) { error in
            XCTAssertEqual(error as? ValkeyServiceError, .recoveryRequired)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: appendOnlyDirectory.appendingPathComponent("appendonly.aof.manifest").path))
        XCTAssertEqual(try Data(contentsOf: dataDirectory.appendingPathComponent("dump.rdb")), snapshot)
    }

    func testRemoveMissingDataDirectoryReleasesManualClaim() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-remove-missing-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("remove-missing"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: try ValkeyServiceModule.availableLoopbackPort()), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)

        XCTAssertEqual(try module.status(id: id).health, "data-directory-invalid")
        try module.remove(id: id)

        XCTAssertNil(try repository.instance(id))
        XCTAssertFalse(try repository.isManuallyClaimed(id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dataDirectory.path))
    }

    func testRemoveInvalidDataDirectoryPreservesSymlinkTargetAndRefusesBusyPortAndProjectClaim() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-valkey-remove-invalid-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let repository = ServiceInstanceRepository(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName("remove-invalid"))
        let dataDirectory = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true).appendingPathComponent("data", isDirectory: true)
        let outsideDirectory = root.appendingPathComponent("preserved", isDirectory: true)
        try FileManager.default.createDirectory(at: outsideDirectory, withIntermediateDirectories: true)
        let marker = outsideDirectory.appendingPathComponent("keep")
        try Data("preserve".utf8).write(to: marker)
        try FileManager.default.createDirectory(at: dataDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: dataDirectory, withDestinationURL: outsideDirectory)
        let port = try ValkeyServiceModule.availableLoopbackPort()
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: ValkeyServiceModule.packageIdentifier, endpoint: .valkey(port: port), dataDirectory: dataDirectory.path)
        try repository.saveManuallyClaimedInstance(record)
        let module = ValkeyServiceModule(layout: layout, repository: repository)
        let listener = try LoopbackListener(port: port)
        defer { listener.close() }

        XCTAssertEqual(try module.status(id: id).health, "data-directory-invalid")
        XCTAssertThrowsError(try module.remove(id: id))
        XCTAssertEqual(try Data(contentsOf: marker), Data("preserve".utf8))
        XCTAssertEqual(try repository.instance(id), record)
        XCTAssertTrue(try repository.isManuallyClaimed(id))

        listener.close()
        let projectDirectory = root.appendingPathComponent("project", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDirectory, withIntermediateDirectories: true)
        let registry = ProjectRegistry(store: try SQLiteStateStore(databaseURL: layout.databaseURL))
        guard let projectID = try await registry.link(path: projectDirectory).id else { return XCTFail("linked project lacks an id") }
        let binding = try ProjectServiceBinding(alias: ProjectBindingAlias("cache"), kind: .valkey, instance: id.name)
        try repository.replaceProjectClaims([binding], for: projectID)
        XCTAssertThrowsError(try module.remove(id: id))
        XCTAssertEqual(try repository.instance(id), record)
        XCTAssertTrue(try repository.isManuallyClaimed(id))

        try repository.replaceProjectClaims([], for: projectID)
        try module.remove(id: id)
        XCTAssertNil(try repository.instance(id))
        XCTAssertFalse(try repository.isManuallyClaimed(id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dataDirectory.path))
        XCTAssertEqual(try Data(contentsOf: marker), Data("preserve".utf8))
    }

    private func createPackageStandIn(at root: URL, version: String) throws {
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        let server = bin.appendingPathComponent("valkey-server")
        let cli = bin.appendingPathComponent("valkey-cli")
        try Data("#!/bin/sh\necho 'Valkey server v=\(version)'\n".utf8).write(to: server)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: cli)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: server.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: cli.path)
    }

    private func runPackageExecutable(_ path: String, _ arguments: [String]) throws -> (status: Int32, output: String) {
        let process = Process(); process.executableURL = URL(fileURLWithPath: path); process.arguments = arguments
        let output = Pipe(); process.standardOutput = output; process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    private final class LoopbackListener {
        private var descriptor: Int32
        init(port: Int) throws {
            descriptor = socket(AF_INET, SOCK_STREAM, 0)
            guard descriptor >= 0 else { throw NSError(domain: "listener", code: 1) }
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
            address.sin_port = in_port_t(port).bigEndian
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, listen(descriptor, 4) == 0 else {
                Darwin.close(descriptor)
                throw NSError(domain: "listener", code: 2)
            }
        }
        func close() {
            guard descriptor >= 0 else { return }
            Darwin.close(descriptor)
            descriptor = -1
        }
    }
}
