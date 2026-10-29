import Foundation
import SQLite3

public enum ValkeyUpdatePhase: String, Codable, Sendable {
    case prepared, backupReady, targetCreated, dataCopied, targetStarted, verified, failed, recoveryRequired
}

public struct ValkeyUpdatePreparation: Equatable, Sendable {
    public let operation: ValkeyUpdateOperation
    public let recoveryBundle: ServiceDataBackupInspection
    public let sourceClaims: [ServiceInstanceClaim]

    public init(operation: ValkeyUpdateOperation, recoveryBundle: ServiceDataBackupInspection, sourceClaims: [ServiceInstanceClaim]) {
        self.operation = operation; self.recoveryBundle = recoveryBundle; self.sourceClaims = sourceClaims
    }
}

public struct ValkeyUpdateProbe: Equatable, Sendable {
    public let key: String
    public let expectedValue: String
    public init(key: String, expectedValue: String) throws {
        guard !key.isEmpty, key.utf8.count <= 1024,
              !key.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              expectedValue.utf8.count <= 1_048_576,
              !key.utf8.contains(0), !expectedValue.utf8.contains(0) else { throw SQLiteStateError.invalidRecord }
        self.key = key; self.expectedValue = expectedValue
    }
}

public struct ValkeyUpdateProbeResult: Codable, Equatable, Sendable {
    public let key: String
    public let matched: Bool
    public init(key: String, matched: Bool) { self.key = key; self.matched = matched }
}

/// Durable journal for an explicit cross-version Valkey preparation. The source
/// record remains authoritative until a separate, reviewed project rebind.
public struct ValkeyUpdateOperation: Equatable, Sendable {
    public let id: UUID
    public let source: ServiceInstanceRecord
    public let target: ServiceInstanceRecord
    public let recoveryBundlePath: String
    public let recoveryBundleSHA256: String?
    public let copiedDataSHA256: String?
    public let targetProcessEvidence: Data?
    public let probeResults: [ValkeyUpdateProbeResult]
    public let phase: ValkeyUpdatePhase
    public let failure: String?
    public let createdAt: Date
    public let updatedAt: Date

    public init(id: UUID = UUID(), source: ServiceInstanceRecord, target: ServiceInstanceRecord, recoveryBundlePath: String, recoveryBundleSHA256: String? = nil, copiedDataSHA256: String? = nil, targetProcessEvidence: Data? = nil, probeResults: [ValkeyUpdateProbeResult] = [], phase: ValkeyUpdatePhase = .prepared, failure: String? = nil, createdAt: Date = Date(), updatedAt: Date = Date()) throws {
        let bundle = URL(fileURLWithPath: recoveryBundlePath).standardizedFileURL.path
        guard source.id.kind == .valkey, target.id.kind == .valkey,
              source.id != target.id, source.id.name != target.id.name,
              source.packageIdentifier.hasPrefix("valkey-"), target.packageIdentifier.hasPrefix("valkey-"),
              source.packageIdentifier != target.packageIdentifier,
              source.endpoint != target.endpoint,
              !Self.pathsOverlap(source.dataDirectory, target.dataDirectory),
              recoveryBundlePath.hasPrefix("/"), !Self.pathsOverlap(bundle, source.dataDirectory), !Self.pathsOverlap(bundle, target.dataDirectory),
              [recoveryBundleSHA256, copiedDataSHA256].compactMap({ $0 }).allSatisfy(Self.isSHA256),
              (!([.backupReady, .targetCreated, .dataCopied, .targetStarted, .verified].contains(phase)) || recoveryBundleSHA256 != nil),
              (!([.dataCopied, .targetStarted, .verified].contains(phase)) || copiedDataSHA256 != nil),
              (!([.targetStarted, .verified].contains(phase)) || targetProcessEvidence != nil),
              (![.failed, .recoveryRequired].contains(phase) || !(failure ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty),
              Set(probeResults.map(\.key)).count == probeResults.count,
              phase != .verified || (!probeResults.isEmpty && probeResults.allSatisfy(\.matched)) else { throw SQLiteStateError.invalidRecord }
        self.id = id; self.source = source; self.target = target; self.recoveryBundlePath = bundle
        self.recoveryBundleSHA256 = recoveryBundleSHA256; self.copiedDataSHA256 = copiedDataSHA256
        self.targetProcessEvidence = targetProcessEvidence; self.probeResults = probeResults; self.phase = phase; self.failure = failure
        self.createdAt = createdAt; self.updatedAt = updatedAt
    }

    fileprivate static func pathsOverlap(_ lhs: String, _ rhs: String) -> Bool {
        let left = URL(fileURLWithPath: lhs).standardizedFileURL.path
        let right = URL(fileURLWithPath: rhs).standardizedFileURL.path
        return left == right || left.hasPrefix(right.hasSuffix("/") ? right : right + "/") || right.hasPrefix(left.hasSuffix("/") ? left : left + "/")
    }

    private static func isSHA256(_ value: String) -> Bool {
        value.utf8.count == 64 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }
}

private struct ValkeyUpdatePayload: Codable {
    struct Instance: Codable {
        let name: String
        let package: String
        let port: Int
        let dataDirectory: String

        init(_ record: ServiceInstanceRecord) {
            name = record.id.name.value; package = record.packageIdentifier
            port = record.endpoint.portNumbers.first; dataDirectory = record.dataDirectory
        }

        func record() throws -> ServiceInstanceRecord {
            let id = ServiceInstanceID(kind: .valkey, name: try ProjectInstanceName(name))
            return try ServiceInstanceRecord(id: id, packageIdentifier: package, endpoint: .valkey(port: port), dataDirectory: dataDirectory)
        }
    }

    let id: UUID
    let source: Instance
    let target: Instance
    let recoveryBundlePath: String
    let recoveryBundleSHA256: String?
    let copiedDataSHA256: String?
    let targetProcessEvidence: Data?
    let probeResults: [ValkeyUpdateProbeResult]?
    let phase: ValkeyUpdatePhase
    let failure: String?
    let createdAt: Date
    let updatedAt: Date

    init(_ operation: ValkeyUpdateOperation) {
        id = operation.id; source = Instance(operation.source); target = Instance(operation.target)
        recoveryBundlePath = operation.recoveryBundlePath; recoveryBundleSHA256 = operation.recoveryBundleSHA256
        copiedDataSHA256 = operation.copiedDataSHA256; targetProcessEvidence = operation.targetProcessEvidence
        probeResults = operation.probeResults.isEmpty ? nil : operation.probeResults
        phase = operation.phase; failure = operation.failure; createdAt = operation.createdAt; updatedAt = operation.updatedAt
    }

    func operation() throws -> ValkeyUpdateOperation {
        return try ValkeyUpdateOperation(id: id, source: source.record(), target: target.record(), recoveryBundlePath: recoveryBundlePath, recoveryBundleSHA256: recoveryBundleSHA256, copiedDataSHA256: copiedDataSHA256, targetProcessEvidence: targetProcessEvidence, probeResults: probeResults ?? [], phase: phase, failure: failure, createdAt: createdAt, updatedAt: updatedAt)
    }

    func data() throws -> Data {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(self)
    }
}

public extension ServiceInstanceRepository {
    /// Journals the intended identities before the caller creates a target or
    /// recovery bundle. Existing source identity and target endpoint are checked
    /// atomically with insertion.
    func beginValkeyUpdate(_ operation: ValkeyUpdateOperation) throws {
        guard operation.phase == .prepared, operation.recoveryBundleSHA256 == nil,
              operation.copiedDataSHA256 == nil, operation.targetProcessEvidence == nil,
              operation.probeResults.isEmpty else { throw SQLiteStateError.invalidRecord }
        try store.transaction {
            guard try instance(operation.source.id) == operation.source,
                  try instance(operation.target.id) == nil else { throw SQLiteStateError.invalidRecord }
            var endpointInUse = false
            try store.query("SELECT 1 FROM service_instances WHERE endpoint_port1=? OR endpoint_port2=?", bind: { statement in
                sqlite3_bind_int(statement, 1, Int32(operation.target.endpoint.portNumbers.first))
                sqlite3_bind_int(statement, 2, Int32(operation.target.endpoint.portNumbers.first))
            }) { _ in endpointInUse = true }
            guard !endpointInUse else { throw SQLiteStateError.invalidRecord }
            guard try unfinishedValkeyUpdates().allSatisfy({ !Self.operationsOverlap($0, operation) }) else { throw SQLiteStateError.invalidRecord }
            let payload = try ValkeyUpdatePayload(operation).data()
            try store.execute("INSERT INTO valkey_update_operations (operation_id,source_name,target_name,phase,payload) VALUES (?,?,?,?,?)", bind: { statement in
                store.bind(operation.id.uuidString.lowercased(), to: statement, index: 1)
                store.bind(operation.source.id.name.value, to: statement, index: 2)
                store.bind(operation.target.id.name.value, to: statement, index: 3)
                store.bind(operation.phase.rawValue, to: statement, index: 4)
                store.bind(payload, to: statement, index: 5)
            })
        }
    }

    /// Compare-and-set phase advancement prevents a stale operation worker from
    /// overwriting newer crash-recovery state.
    func advanceValkeyUpdate(_ operation: ValkeyUpdateOperation, expectedPhase: ValkeyUpdatePhase) throws {
        try store.transaction {
            guard let current = try valkeyUpdate(id: operation.id), current.phase == expectedPhase,
                  current.source == operation.source, current.target == operation.target,
                  current.recoveryBundlePath == operation.recoveryBundlePath,
                  Self.allowedValkeyUpdateTransition(from: expectedPhase, to: operation.phase),
                  current.recoveryBundleSHA256 == nil || current.recoveryBundleSHA256 == operation.recoveryBundleSHA256,
                  current.copiedDataSHA256 == nil || current.copiedDataSHA256 == operation.copiedDataSHA256,
                  current.targetProcessEvidence == nil || current.targetProcessEvidence == operation.targetProcessEvidence,
                  current.probeResults.isEmpty || current.probeResults == operation.probeResults,
                  operation.updatedAt >= current.updatedAt else { throw SQLiteStateError.invalidRecord }
            let payload = try ValkeyUpdatePayload(operation).data()
            try store.execute("UPDATE valkey_update_operations SET phase=?,payload=? WHERE operation_id=? AND phase=?", bind: { statement in
                store.bind(operation.phase.rawValue, to: statement, index: 1); store.bind(payload, to: statement, index: 2)
                store.bind(operation.id.uuidString.lowercased(), to: statement, index: 3); store.bind(expectedPhase.rawValue, to: statement, index: 4)
            })
            var updatedCount = 0
            try store.query("SELECT changes()") { updatedCount = Int(sqlite3_column_int($0, 0)) }
            guard updatedCount == 1 else { throw SQLiteStateError.invalidRecord }
        }
    }

    func valkeyUpdate(id: UUID) throws -> ValkeyUpdateOperation? {
        var result: ValkeyUpdateOperation?
        try store.query("SELECT operation_id,source_name,target_name,phase,payload FROM valkey_update_operations WHERE operation_id=?", bind: { store.bind(id.uuidString.lowercased(), to: $0, index: 1) }) { statement in
            result = try Self.decodeValkeyUpdateRow(statement)
        }
        return result
    }

    func unfinishedValkeyUpdates() throws -> [ValkeyUpdateOperation] {
        var result = [ValkeyUpdateOperation]()
        try store.query("SELECT operation_id,source_name,target_name,phase,payload FROM valkey_update_operations ORDER BY operation_id") { statement in
            let operation = try Self.decodeValkeyUpdateRow(statement)
            if operation.phase != .verified && operation.phase != .failed { result.append(operation) }
        }
        return result
    }

    private static func decodeValkeyUpdateRow(_ statement: OpaquePointer) throws -> ValkeyUpdateOperation {
        guard let idText = sqlite3_column_text(statement, 0), let sourceName = sqlite3_column_text(statement, 1),
              let targetName = sqlite3_column_text(statement, 2), let phaseText = sqlite3_column_text(statement, 3),
              let bytes = sqlite3_column_blob(statement, 4), sqlite3_column_bytes(statement, 4) > 0 else { throw SQLiteStateError.invalidRecord }
        let rowID = String(cString: idText), rowSource = String(cString: sourceName), rowTarget = String(cString: targetName), rowPhase = String(cString: phaseText)
        let length = Int(sqlite3_column_bytes(statement, 4))
        let operation = try JSONDecoder().decode(ValkeyUpdatePayload.self, from: Data(bytes: bytes, count: length)).operation()
        guard rowID.lowercased() == operation.id.uuidString.lowercased(), rowSource == operation.source.id.name.value,
              rowTarget == operation.target.id.name.value, rowPhase == operation.phase.rawValue else { throw SQLiteStateError.invalidRecord }
        return operation
    }

    private static func operationsOverlap(_ lhs: ValkeyUpdateOperation, _ rhs: ValkeyUpdateOperation) -> Bool {
        let left = [lhs.source, lhs.target], right = [rhs.source, rhs.target]
        if left.contains(where: { a in right.contains(where: { $0.id == a.id || $0.endpoint.portNumbers.first == a.endpoint.portNumbers.first }) }) { return true }
        let leftPaths = [lhs.source.dataDirectory, lhs.target.dataDirectory, lhs.recoveryBundlePath]
        let rightPaths = [rhs.source.dataDirectory, rhs.target.dataDirectory, rhs.recoveryBundlePath]
        return leftPaths.contains { a in rightPaths.contains { ValkeyUpdateOperation.pathsOverlap(a, $0) } }
    }

    private static func allowedValkeyUpdateTransition(from: ValkeyUpdatePhase, to: ValkeyUpdatePhase) -> Bool {
        if to == .failed || to == .recoveryRequired { return from != .verified && from != .failed && from != .recoveryRequired }
        return switch (from, to) {
        case (.prepared, .backupReady), (.backupReady, .targetCreated), (.targetCreated, .dataCopied), (.dataCopied, .targetStarted), (.targetStarted, .verified): true
        default: false
        }
    }
}
