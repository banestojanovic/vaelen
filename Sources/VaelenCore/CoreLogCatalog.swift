import Foundation
import Darwin

public struct CoreLogEntry: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let service: String
    public let status: Status
    public let sizeBytes: Int64?
    public let filePath: String?
    public let projectPath: String?
    public let relativePath: String?

    public enum Status: String, Codable, Sendable { case available, empty, missing, unreadable }
    public init(id: String, title: String, service: String, status: Status, sizeBytes: Int64?, filePath: String? = nil, projectPath: String? = nil, relativePath: String? = nil) {
        self.id = id; self.title = title; self.service = service; self.status = status; self.sizeBytes = sizeBytes; self.filePath = filePath; self.projectPath = projectPath; self.relativePath = relativePath
    }
}

public struct CoreLogTail: Codable, Equatable, Sendable {
    public let id: String
    public let text: String
    public let truncated: Bool
    public let linesReturned: Int
    public let cursor: CoreLogCursor?
    public let reset: Bool
    public init(id: String, text: String, truncated: Bool, linesReturned: Int, cursor: CoreLogCursor? = nil, reset: Bool = true) {
        self.id = id; self.text = text; self.truncated = truncated; self.linesReturned = linesReturned; self.cursor = cursor; self.reset = reset
    }
}

public struct CoreLogCursor: Codable, Equatable, Sendable {
    public let device: UInt64
    public let inode: UInt64
    public let offset: Int64
    public let prefixHash: UInt64
    public init(device: UInt64, inode: UInt64, offset: Int64, prefixHash: UInt64 = 0) { self.device = device; self.inode = inode; self.offset = offset; self.prefixHash = prefixHash }
}

public enum CoreLogError: Error, Equatable, Sendable {
    case unknownLog(String)
    case invalidLineCount
    case missing(String)
    case unreadable(String)
    case unsafePath(String)
}

public struct CoreLogCatalog: Sendable {
    private enum LogID: Hashable {
        case caddy, mysql, mailpit, mariadb, minio, typesense, mongodb, postgresql(String), valkey(String), php(String), compiled(String)

        var rawValue: String {
            switch self {
            case .caddy: "caddy"
            case .mysql: "mysql"
            case .mailpit: "mailpit"
            case .mariadb: "mariadb"
            case .minio: "minio"
            case .typesense: "typesense"
            case .mongodb: "mongodb"
            case .postgresql(let name): "postgresql-\(name)"
            case .valkey(let name): "valkey-\(name)"
            case .php(let version): "php-\(version)"
            case .compiled(let stamp): "compiled-\(stamp)"
            }
        }

        init?(rawValue: String) {
            switch rawValue {
            case "caddy": self = .caddy
            case "mysql": self = .mysql
            case "mailpit": self = .mailpit
            case "mariadb": self = .mariadb
            case "minio": self = .minio
            case "typesense": self = .typesense
            case "mongodb": self = .mongodb
            default:
                if rawValue.hasPrefix("postgresql-") {
                    let name = String(rawValue.dropFirst("postgresql-".count))
                    guard (try? ProjectInstanceName(name)) != nil else { return nil }
                    self = .postgresql(name)
                    return
                }
                if rawValue.hasPrefix("valkey-") {
                    let name = String(rawValue.dropFirst("valkey-".count))
                    guard (try? ProjectInstanceName(name)) != nil else { return nil }
                    self = .valkey(name)
                    return
                }
                if rawValue.hasPrefix("compiled-") {
                    let stamp = String(rawValue.dropFirst("compiled-".count))
                    guard UUID(uuidString: stamp) != nil else { return nil }
                    self = .compiled(stamp.uppercased())
                    return
                }
                guard rawValue.hasPrefix("php-") else { return nil }
                let version = String(rawValue.dropFirst(4))
                guard !version.isEmpty, version.utf8.allSatisfy({ ($0 >= 48 && $0 <= 57) || $0 == 46 }) else { return nil }
                self = .php(version)
            }
        }
    }

    private struct Definition: Sendable {
        let id: LogID
        let title: String
        let service: String
        let url: URL
        let allowedRoot: URL
        let isProject: Bool

        init(id: LogID, title: String, service: String, url: URL, allowedRoot: URL, isProject: Bool = false) {
            self.id = id
            self.title = title
            self.service = service
            self.url = url
            self.allowedRoot = allowedRoot
            self.isProject = isProject
        }
    }

    public static let maxLines = 10_000
    public static let maxTailBytes = 128 * 1024
    private let layout: VaelenFilesystemLayout
    private let phpVersions: @Sendable () -> [String]
    public init(layout: VaelenFilesystemLayout, phpVersions: [String] = []) {
        self.layout = layout; self.phpVersions = { phpVersions }
    }

    public init(layout: VaelenFilesystemLayout, phpModule: PHPModule?) {
        self.layout = layout
        self.phpVersions = { phpModule?.installedVersions().map(\.version) ?? [] }
    }

    public func list() -> [CoreLogEntry] {
        definitions().values.map { definition in
            guard let data = try? read(definition, lines: 1, listing: true) else {
                var info = stat()
                let status: CoreLogEntry.Status = lstat(definition.url.path, &info) == 0 || (errno != ENOENT && errno != ENOTDIR) ? .unreadable : .missing
                return .init(id: definition.id.rawValue, title: definition.title, service: definition.service, status: status, sizeBytes: nil, filePath: definition.url.path)
            }
            return .init(id: definition.id.rawValue, title: definition.title, service: definition.service, status: data.size == 0 ? .empty : .available, sizeBytes: data.size, filePath: definition.url.path)
        }.sorted { $0.id < $1.id }
    }

    public func tail(id: String, lines: Int) throws -> CoreLogTail {
        guard (1...Self.maxLines).contains(lines) else { throw CoreLogError.invalidLineCount }
        guard let logID = LogID(rawValue: id), let definition = definitions()[logID] else { throw CoreLogError.unknownLog(id) }
        let result = try read(definition, lines: lines, listing: false)
        return CoreLogTail(id: id, text: result.text, truncated: result.truncated, linesReturned: result.lineCount, cursor: result.cursor)
    }

    public func follow(id: String, lines: Int, cursor: CoreLogCursor?) throws -> CoreLogTail {
        guard (1...Self.maxLines).contains(lines) else { throw CoreLogError.invalidLineCount }
        guard let logID = LogID(rawValue: id), let definition = definitions()[logID] else { throw CoreLogError.unknownLog(id) }
        let result = try read(definition, lines: lines, listing: false, cursor: cursor)
        return CoreLogTail(id: id, text: result.text, truncated: result.truncated, linesReturned: result.lineCount, cursor: result.cursor, reset: result.reset)
    }

    public func projectSources(projectPath: String, projectName: String, laravel: Bool) throws -> [CoreLogEntry] {
        let root = try validatedProjectRoot(projectPath)
        guard laravel else { return [] }
        let logsDirectory = root.appendingPathComponent("storage/logs", isDirectory: true)
        let discovered = ((try? FileManager.default.contentsOfDirectory(atPath: logsDirectory.path)) ?? [])
            .filter { $0.hasSuffix(".log") && isSafeRelativePath("storage/logs/\($0)") }
            .sorted()
        let names = discovered.isEmpty ? ["laravel.log"] : discovered
        return try names.map { name in
            try projectEntry(projectPath: projectPath, projectName: projectName, relativePath: "storage/logs/\(name)")
        }
    }

    public func projectSource(projectPath: String, projectName: String, relativePath: String) throws -> CoreLogEntry {
        _ = try validatedProjectRoot(projectPath)
        return try projectEntry(projectPath: projectPath, projectName: projectName, relativePath: relativePath)
    }

    public func projectTail(projectPath: String, relativePath: String, lines: Int) throws -> CoreLogTail {
        guard (1...Self.maxLines).contains(lines) else { throw CoreLogError.invalidLineCount }
        let root = try validatedProjectRoot(projectPath)
        guard isSafeRelativePath(relativePath) else { throw CoreLogError.unsafePath(relativePath) }
        let url = root.appendingPathComponent(relativePath).standardizedFileURL
        let definition = Definition(id: .caddy, title: relativePath, service: "Project", url: url, allowedRoot: root, isProject: true)
        let result = try read(definition, lines: lines, listing: false)
        return CoreLogTail(id: relativePath, text: result.text, truncated: result.truncated, linesReturned: result.lineCount, cursor: result.cursor)
    }

    public func projectFollow(projectPath: String, relativePath: String, lines: Int, cursor: CoreLogCursor?) throws -> CoreLogTail {
        guard (1...Self.maxLines).contains(lines) else { throw CoreLogError.invalidLineCount }
        let root = try validatedProjectRoot(projectPath)
        guard isSafeRelativePath(relativePath) else { throw CoreLogError.unsafePath(relativePath) }
        let url = root.appendingPathComponent(relativePath).standardizedFileURL
        let definition = Definition(id: .caddy, title: relativePath, service: "Project", url: url, allowedRoot: root, isProject: true)
        let result = try read(definition, lines: lines, listing: false, cursor: cursor)
        return CoreLogTail(id: relativePath, text: result.text, truncated: result.truncated, linesReturned: result.lineCount, cursor: result.cursor, reset: result.reset)
    }

    private func definitions() -> [LogID: Definition] {
        var registry: [LogID: Definition] = [
            .caddy: Definition(id: .caddy, title: "Caddy", service: "Routing", url: layout.caddyLogsDirectoryURL.appendingPathComponent("caddy.log"), allowedRoot: layout.caddyLogsDirectoryURL),
            .mysql: Definition(id: .mysql, title: "MySQL", service: "MySQL", url: layout.mysqlLogsDirectoryURL.appendingPathComponent("default.log"), allowedRoot: layout.mysqlLogsDirectoryURL),
            .mailpit: Definition(id: .mailpit, title: "Mailpit", service: "Mailpit", url: layout.mailpitLogsDirectoryURL.appendingPathComponent("default.log"), allowedRoot: layout.mailpitLogsDirectoryURL),
            .mariadb: Definition(id: .mariadb, title: "MariaDB", service: "MariaDB", url: layout.mariaDBLogsDirectoryURL.appendingPathComponent("default.log"), allowedRoot: layout.mariaDBLogsDirectoryURL),
            .minio: Definition(id: .minio, title: "MinIO", service: "MinIO", url: layout.minioLogsDirectoryURL.appendingPathComponent("default.log"), allowedRoot: layout.minioLogsDirectoryURL),
            .typesense: Definition(id: .typesense, title: "Typesense", service: "Typesense", url: layout.typesenseLogsDirectoryURL.appendingPathComponent("typesense.log"), allowedRoot: layout.typesenseLogsDirectoryURL),
            .mongodb: Definition(id: .mongodb, title: "MongoDB", service: "MongoDB", url: layout.mongoDBLogsDirectoryURL.appendingPathComponent("mongodb.log"), allowedRoot: layout.mongoDBLogsDirectoryURL)
        ]
        let postgresqlNames = instanceNames(in: layout.postgresqlInstancesDirectoryURL)
        for name in postgresqlNames {
            let id = LogID.postgresql(name)
            registry[id] = Definition(id: id, title: "PostgreSQL · \(name)", service: "PostgreSQL", url: layout.postgresqlLogsDirectoryURL.appendingPathComponent("\(name).log"), allowedRoot: layout.postgresqlLogsDirectoryURL)
        }
        let valkeyNames = instanceNames(in: layout.valkeyInstancesDirectoryURL)
        for name in valkeyNames {
            let id = LogID.valkey(name)
            registry[id] = Definition(id: id, title: "Valkey · \(name)", service: "Valkey", url: layout.valkeyLogsDirectoryURL.appendingPathComponent("\(name).log"), allowedRoot: layout.valkeyLogsDirectoryURL)
        }
        for version in phpVersions().filter(isSafeVersion) {
            let id = LogID.php(version)
            registry[id] = Definition(id: id, title: "PHP-FPM \(version)", service: "PHP", url: layout.phpLogsDirectoryURL.appendingPathComponent("\(version).log"), allowedRoot: layout.phpLogsDirectoryURL)
        }
        let compiledNames = ((try? FileManager.default.contentsOfDirectory(atPath: layout.compiledLogsDirectoryURL.path)) ?? [])
            .filter { $0.hasSuffix(".log") && UUID(uuidString: String($0.dropLast(4))) != nil }
            .sorted()
        for name in compiledNames {
            let stamp = String(name.dropLast(4))
            let id = LogID.compiled(stamp.uppercased())
            registry[id] = Definition(id: id, title: "App output · \(stamp.prefix(8))", service: "Compiled", url: layout.compiledLogsDirectoryURL.appendingPathComponent(name), allowedRoot: layout.compiledLogsDirectoryURL)
        }
        return registry
    }

    private func isSafeVersion(_ value: String) -> Bool {
        !value.isEmpty && value.utf8.allSatisfy { ($0 >= 48 && $0 <= 57) || $0 == 46 }
    }

    private func instanceNames(in directory: URL) -> [String] {
        let discovered = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let names = discovered.filter { (try? ProjectInstanceName($0)) != nil }
        return names.isEmpty ? ["default"] : names
    }

    private func projectEntry(projectPath: String, projectName: String, relativePath: String) throws -> CoreLogEntry {
        let root = try validatedProjectRoot(projectPath)
        guard isSafeRelativePath(relativePath), relativePath.hasSuffix(".log") else { throw CoreLogError.unsafePath(relativePath) }
        let url = root.appendingPathComponent(relativePath).standardizedFileURL
        let definition = Definition(id: .caddy, title: relativePath, service: "Project", url: url, allowedRoot: root, isProject: true)
        let size: Int64?
        let status: CoreLogEntry.Status
        do {
            let metadata = try read(definition, lines: 1, listing: true)
            size = metadata.size
            status = metadata.size == 0 ? .empty : .available
        } catch CoreLogError.missing(_) {
            size = nil
            status = .missing
        } catch {
            size = nil
            status = .unreadable
        }
        return CoreLogEntry(id: "project:\(projectPath):\(relativePath)", title: "\(projectName) · \(relativePath)", service: "Project", status: status, sizeBytes: size, filePath: url.path, projectPath: projectPath, relativePath: relativePath)
    }

    private func validatedProjectRoot(_ path: String) throws -> URL {
        let candidate = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        var info = stat()
        guard candidate.path == path, stat(candidate.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else { throw CoreLogError.unsafePath(path) }
        return candidate
    }

    private func isSafeRelativePath(_ path: String) -> Bool {
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\") else { return false }
        return !path.split(separator: "/", omittingEmptySubsequences: false).contains { $0.isEmpty || $0 == "." || $0 == ".." }
    }

    private func read(_ definition: Definition, lines: Int, listing: Bool, cursor: CoreLogCursor? = nil) throws -> (text: String, truncated: Bool, lineCount: Int, size: Int64, cursor: CoreLogCursor?, reset: Bool) {
        let rootPath = definition.allowedRoot.resolvingSymlinksInPath().standardizedFileURL.path
        let ownedLogsPath = layout.logsDirectoryURL.resolvingSymlinksInPath().standardizedFileURL.path
        let filePath = definition.url.resolvingSymlinksInPath().standardizedFileURL.path
        guard (definition.isProject || isDescendant(rootPath, of: ownedLogsPath)), isDescendant(filePath, of: rootPath) else { throw CoreLogError.unsafePath(definition.id.rawValue) }
        let fd = open(filePath, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if errno == ENOENT || errno == ENOTDIR { throw CoreLogError.missing(definition.id.rawValue) }
            throw CoreLogError.unreadable(definition.id.rawValue)
        }
        defer { _ = close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw CoreLogError.unreadable(definition.id.rawValue) }
        let size = Int64(info.st_size)
        var prefix = [UInt8](repeating: 0, count: 256)
        let prefixCount = prefix.withUnsafeMutableBytes { Darwin.pread(fd, $0.baseAddress, $0.count, 0) }
        guard prefixCount >= 0 else { throw CoreLogError.unreadable(definition.id.rawValue) }
        prefix = Array(prefix.prefix(prefixCount))
        let prefixHash = prefix.reduce(UInt64(14695981039346656037)) { ($0 ^ UInt64($1)) &* 1099511628211 }
        let fileCursor = CoreLogCursor(device: UInt64(info.st_dev), inode: UInt64(info.st_ino), offset: size, prefixHash: prefixHash)
        guard !listing else { return ("", false, 0, size, fileCursor, true) }
        if let cursor, cursor.device == fileCursor.device, cursor.inode == fileCursor.inode, cursor.prefixHash == fileCursor.prefixHash, cursor.offset >= 0, cursor.offset <= size {
            let available = size - cursor.offset
            guard available > 0 else { return ("", false, 0, size, cursor, false) }
            let byteCount = min(available, Int64(Self.maxTailBytes))
            guard lseek(fd, off_t(cursor.offset), SEEK_SET) >= 0 else { throw CoreLogError.unreadable(definition.id.rawValue) }
            var buffer = [UInt8](repeating: 0, count: Int(byteCount))
            let readCount = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
            guard readCount >= 0 else { throw CoreLogError.unreadable(definition.id.rawValue) }
            buffer = Array(buffer.prefix(readCount))
            let validByteCount = utf8PrefixCount(buffer)
            let offset = cursor.offset + Int64(validByteCount)
            let nextCursor = CoreLogCursor(device: fileCursor.device, inode: fileCursor.inode, offset: offset, prefixHash: fileCursor.prefixHash)
            let text = String(decoding: buffer.prefix(validByteCount), as: UTF8.self)
            let count = text.split(separator: "\n", omittingEmptySubsequences: true).count
            return (text, size > offset, count, size, nextCursor, false)
        }
        guard size > 0 else { return ("", false, 0, size, fileCursor, true) }
        let byteCount = min(size, Int64(Self.maxTailBytes))
        guard lseek(fd, off_t(size - byteCount), SEEK_SET) >= 0 else { throw CoreLogError.unreadable(definition.id.rawValue) }
        var buffer = [UInt8](repeating: 0, count: Int(byteCount))
        let readCount = buffer.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard readCount >= 0 else { throw CoreLogError.unreadable(definition.id.rawValue) }
        buffer = Array(buffer.prefix(readCount))
        let byteTruncated = size > byteCount || readCount < Int(byteCount)
        if byteTruncated, let firstNewline = buffer.firstIndex(of: 10) { buffer = Array(buffer.dropFirst(firstNewline + 1)) }
        var pieces = buffer.split(separator: 10, omittingEmptySubsequences: false).map { Array($0) }
        if pieces.last?.isEmpty == true { pieces.removeLast() }
        let lineTruncated = pieces.count > lines
        if lineTruncated { pieces = Array(pieces.suffix(lines)) }
        let text = pieces.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
        return (text, byteTruncated || lineTruncated, pieces.count, size, fileCursor, true)
    }

    private func isDescendant(_ path: String, of root: String) -> Bool {
        path.hasPrefix(root.hasSuffix("/") ? root : root + "/")
    }

    private func utf8PrefixCount(_ bytes: [UInt8]) -> Int {
        for trailingByteCount in 0...min(3, bytes.count) {
            let count = bytes.count - trailingByteCount
            if String(bytes: bytes.prefix(count), encoding: .utf8) != nil { return count }
        }
        return bytes.count
    }
}
