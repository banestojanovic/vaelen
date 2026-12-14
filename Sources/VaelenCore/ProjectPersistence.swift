import Foundation
import SQLite3

public final class ProjectRepository: @unchecked Sendable {
    internal let store: SQLiteStateStore
    public init(store: SQLiteStateStore) { self.store = store }

    public func upsert(_ record: LinkedProjectRecord) throws {
        try store.query("INSERT INTO projects (id,name,custom_name,canonical_path,registration_kind) VALUES (?,?,?,?, 'linked') ON CONFLICT(canonical_path) DO UPDATE SET name=excluded.name, custom_name=excluded.custom_name", bind: { statement in
            store.bind(record.id.description, to: statement, index: 1); store.bind(record.name, to: statement, index: 2); record.customName.map { store.bind($0, to: statement, index: 3) }; store.bind(record.canonicalPath, to: statement, index: 4)
        }) { _ in }
    }
    public func phpOverride(for projectID: ProjectID) throws -> String? {
        var value: String?
        try store.query("SELECT php_override_version FROM projects WHERE id = ?", bind: { store.bind(projectID.description, to: $0, index: 1) }) { value = store.columnString($0, 0) }
        return value
    }
    public func phpOverrides() throws -> [ProjectID: String] {
        var values = [ProjectID: String]()
        try store.query("SELECT id,php_override_version FROM projects WHERE php_override_version IS NOT NULL") { statement in
            guard let id = UUID(uuidString: store.columnString(statement, 0) ?? ""), let version = store.columnString(statement, 1) else { throw SQLiteStateError.invalidRecord }
            values[ProjectID(rawValue: id)] = version
        }
        return values
    }
    public func setPHPOverride(_ version: String?, for projectID: ProjectID) throws {
        try store.query("UPDATE projects SET php_override_version = ? WHERE id = ?", bind: { statement in
            if let version { store.bind(version, to: statement, index: 1) }
            store.bind(projectID.description, to: statement, index: 2)
        }) { _ in }
    }
    public func compiledSite(for projectID: ProjectID) throws -> (kind: CompiledSiteKind, port: Int)? {
        var result: (kind: CompiledSiteKind, port: Int)?
        try store.query("SELECT site_kind,app_port FROM projects WHERE id = ?", bind: { store.bind(projectID.description, to: $0, index: 1) }) { statement in
            guard let kindText = store.columnString(statement, 0) else { return }
            guard let kind = CompiledSiteKind(rawValue: kindText), let portText = store.columnString(statement, 1), let port = Int(portText) else { throw SQLiteStateError.invalidRecord }
            result = (kind, port)
        }
        return result
    }
    public func setCompiledSite(kind: CompiledSiteKind, port: Int, for projectID: ProjectID) throws {
        guard try all().contains(where: { $0.id == projectID }) else { throw ProjectRegistryError.projectNotFound }
        try store.query("UPDATE projects SET site_kind = ?, app_port = ? WHERE id = ?", bind: { statement in
            store.bind(kind.rawValue, to: statement, index: 1); store.bind(String(port), to: statement, index: 2); store.bind(projectID.description, to: statement, index: 3)
        }) { _ in }
    }
    public func remove(canonicalPath: String) throws {
        try store.transaction {
            var projectID: String?
            try store.query("SELECT id FROM projects WHERE canonical_path = ?", bind: { store.bind(canonicalPath, to: $0, index: 1) }) { projectID = store.columnString($0, 0) }
            guard let projectID else { return }
            try store.execute("DELETE FROM valkey_project_rebinds WHERE project_id=?", bind: { store.bind(projectID, to: $0, index: 1) })
            try store.execute("DELETE FROM projects WHERE id=?", bind: { store.bind(projectID, to: $0, index: 1) })
        }
    }
    public func all() throws -> [LinkedProjectRecord] {
        var records = [LinkedProjectRecord]()
        try store.query("SELECT id,name,custom_name,canonical_path FROM projects ORDER BY canonical_path") { statement in
            guard let id = UUID(uuidString: store.columnString(statement, 0) ?? ""), let name = store.columnString(statement, 1), let path = store.columnString(statement, 3) else { throw SQLiteStateError.invalidRecord }
            records.append(LinkedProjectRecord(id: ProjectID(rawValue: id), name: name, canonicalPath: path, customName: store.columnString(statement, 2)))
        }
        return records
    }
}

public final class ParkedPathRepository: @unchecked Sendable {
    private let store: SQLiteStateStore
    public init(store: SQLiteStateStore) { self.store = store }
    public func upsert(_ record: ParkedPathRecord) throws {
        try store.query("INSERT INTO parked_paths (id,canonical_path) VALUES (?,?) ON CONFLICT(canonical_path) DO NOTHING", bind: { statement in
            store.bind(record.id.description, to: statement, index: 1); store.bind(record.canonicalPath, to: statement, index: 2)
        }) { _ in }
    }
    public func remove(canonicalPath: String) throws { try store.query("DELETE FROM parked_paths WHERE canonical_path = ?", bind: { store.bind(canonicalPath, to: $0, index: 1) }) { _ in } }
    public func all() throws -> [ParkedPathRecord] {
        var records = [ParkedPathRecord]()
        try store.query("SELECT id,canonical_path FROM parked_paths ORDER BY canonical_path") { statement in
            guard let id = UUID(uuidString: store.columnString(statement, 0) ?? ""), let path = store.columnString(statement, 1) else { throw SQLiteStateError.invalidRecord }
            records.append(ParkedPathRecord(id: ParkedPathID(rawValue: id), canonicalPath: path))
        }
        return records
    }
}
