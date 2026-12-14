import Foundation
import CryptoKit

public enum ProjectDatabaseDriver: String, Codable, Equatable, Sendable {
    case mysql
    case postgresql
    case sqlite

    public init?(environmentValue: String?) {
        switch environmentValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mysql": self = .mysql
        case "pgsql", "postgres", "postgresql": self = .postgresql
        case "sqlite": self = .sqlite
        default: return nil
        }
    }
}

public enum ProjectDatabaseClient: String, Codable, Equatable, Sendable {
    case tablePlus
    case sequelAce
}

public enum ProjectDatabaseClientPolicy {
    public static func preferredClient(for driver: ProjectDatabaseDriver, installed: Set<ProjectDatabaseClient>) -> ProjectDatabaseClient? {
        if installed.contains(.tablePlus) { return .tablePlus }
        if driver == .mysql, installed.contains(.sequelAce) { return .sequelAce }
        return nil
    }

    public static func unavailableReason(for driver: ProjectDatabaseDriver?, installed: Set<ProjectDatabaseClient>) -> String? {
        guard let driver else { return "Choose a supported database driver before opening a connection." }
        guard preferredClient(for: driver, installed: installed) == nil else { return nil }
        return switch driver {
        case .mysql: "Install TablePlus or Sequel Ace to open MySQL connections."
        case .postgresql: "Install TablePlus to open PostgreSQL connections."
        case .sqlite: "Install TablePlus to open SQLite files."
        }
    }
}

public struct ProjectDatabaseEnvironment: Codable, Equatable, Sendable {
    public let driver: ProjectDatabaseDriver?
    public let host: String?
    public let port: Int?
    public let database: String?
    public let username: String?
    public let passwordConfigured: Bool
    public let envFilePresent: Bool
    public let revision: String?
    public let unavailableReason: String?

    public init(driver: ProjectDatabaseDriver?, host: String?, port: Int?, database: String?, username: String?, passwordConfigured: Bool, envFilePresent: Bool, revision: String?, unavailableReason: String? = nil) {
        self.driver = driver
        self.host = host
        self.port = port
        self.database = database
        self.username = username
        self.passwordConfigured = passwordConfigured
        self.envFilePresent = envFilePresent
        self.revision = revision
        self.unavailableReason = unavailableReason
    }
}

public enum ProjectDatabaseAction: String, Codable, Equatable, Sendable {
    case inspect
    case list
    case copyConnection
    case create
    case switchDatabase
}

public struct ProjectDatabaseRequest: Codable, Equatable, Sendable {
    public let selector: String
    public let workingDirectory: String
    public let action: ProjectDatabaseAction
    public let databaseName: String?
    public let confirmed: Bool
    public let expectedRevision: String?

    public init(selector: String, workingDirectory: String, action: ProjectDatabaseAction, databaseName: String? = nil, confirmed: Bool = false, expectedRevision: String? = nil) {
        self.selector = selector
        self.workingDirectory = workingDirectory
        self.action = action
        self.databaseName = databaseName
        self.confirmed = confirmed
        self.expectedRevision = expectedRevision
    }
}

public struct ProjectDatabaseSnapshot: Codable, Equatable, Sendable {
    public let projectName: String
    public let projectPath: String
    public let environment: ProjectDatabaseEnvironment
    public let serviceInstanceName: String?
    public let serviceVersion: String?
    public let serviceHealth: String?
    public let serviceUnavailableReason: String?
    public let availableDatabases: [String]?

    public init(projectName: String, projectPath: String, environment: ProjectDatabaseEnvironment, serviceInstanceName: String? = nil, serviceVersion: String? = nil, serviceHealth: String? = nil, serviceUnavailableReason: String? = nil, availableDatabases: [String]? = nil) {
        self.projectName = projectName
        self.projectPath = projectPath
        self.environment = environment
        self.serviceInstanceName = serviceInstanceName
        self.serviceVersion = serviceVersion
        self.serviceHealth = serviceHealth
        self.serviceUnavailableReason = serviceUnavailableReason
        self.availableDatabases = availableDatabases
    }

    public var unavailableReason: String? {
        if let reason = environment.unavailableReason { return reason }
        if environment.driver == .sqlite { return nil }
        guard serviceHealth == "healthy" else {
            return serviceHealth.map { "The matching managed database service is \($0)." } ?? "No exact managed database instance matches this project's .env host and port."
        }
        guard let availableDatabases else { return "The matching service is healthy, but its database list could not be read." }
        if let database = environment.database, !availableDatabases.contains(database) {
            return "Database \(database) is not present in the matching managed instance."
        }
        return nil
    }
}

public struct ProjectDatabaseResult: Codable, Equatable, Sendable {
    public let snapshot: ProjectDatabaseSnapshot
    public let connectionURL: String?
    public let message: String?

    public init(snapshot: ProjectDatabaseSnapshot, connectionURL: String? = nil, message: String? = nil) {
        self.snapshot = snapshot
        self.connectionURL = connectionURL
        self.message = message
    }
}

public enum ProjectDatabaseEnvironmentError: Error, Equatable, Sendable, LocalizedError {
    case unavailable(String)
    case changedSinceInspection
    case invalidDatabaseName
    case duplicateDatabaseKey
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .unavailable(let reason): reason
        case .changedSinceInspection: "The project .env file changed. Refresh the database details before switching databases."
        case .invalidDatabaseName: "The database name is not valid for this project."
        case .duplicateDatabaseKey: "The project .env contains multiple DB_DATABASE entries. Resolve the duplicate entries before switching databases."
        case .writeFailed: "The project .env file could not be updated."
        }
    }
}

public struct ProjectDatabaseEnvironmentFile: Sendable {
    private let beforeReplacement: (@Sendable (URL) throws -> Void)?

    public init() { beforeReplacement = nil }

    init(beforeReplacement: @escaping @Sendable (URL) throws -> Void) {
        self.beforeReplacement = beforeReplacement
    }

    public func inspect(projectRoot: URL) throws -> ProjectDatabaseEnvironment {
        let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath()
        let file = root.appendingPathComponent(".env")
        guard FileManager.default.fileExists(atPath: file.path) else {
            return .init(driver: nil, host: nil, port: nil, database: nil, username: nil, passwordConfigured: false, envFilePresent: false, revision: nil, unavailableReason: "This project has no .env file.")
        }
        let parsed = try readValues(file: file, root: root)
        let values = parsed.values
        return environment(values: values, contents: parsed.contents)
    }

    public func connectionURL(projectRoot: URL) throws -> String? {
        let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath()
        let parsed = try readValues(file: root.appendingPathComponent(".env"), root: root)
        let values = parsed.values
        let environment = environment(values: values, contents: parsed.contents)
        guard environment.unavailableReason == nil,
              let driver = environment.driver,
              let host = environment.host,
              let port = environment.port,
              let database = environment.database else { return nil }
        var components = URLComponents()
        components.scheme = driver == .postgresql ? "postgresql" : "mysql"
        components.host = host == "localhost" ? "127.0.0.1" : host
        components.port = port
        components.user = values["DB_USERNAME"]
        components.password = values["DB_PASSWORD"]
        components.path = "/\(database)"
        return components.string
    }

    private func environment(values: [String: String], contents: String) -> ProjectDatabaseEnvironment {
        let driver = ProjectDatabaseDriver(environmentValue: values["DB_CONNECTION"])
        if driver == .sqlite {
            let database = values["DB_DATABASE"]?.isEmpty == false ? values["DB_DATABASE"] : "database/database.sqlite"
            let reason = database?.contains("$") == true ? "DB_DATABASE uses environment interpolation that Vaelen cannot resolve." : nil
            return ProjectDatabaseEnvironment(
                driver: .sqlite,
                host: nil,
                port: nil,
                database: database,
                username: nil,
                passwordConfigured: false,
                envFilePresent: true,
                revision: revision(contents: contents),
                unavailableReason: reason
            )
        }
        let port = values["DB_PORT"].flatMap(Int.init)
        let reason: String?
        if driver == nil { reason = "DB_CONNECTION must be mysql, pgsql, or sqlite." }
        else if values["DB_HOST"] == nil || values["DB_HOST"]?.isEmpty == true { reason = "DB_HOST is not configured." }
        else if port == nil || !(1...65535).contains(port ?? 0) { reason = "DB_PORT is missing or invalid." }
        else if values["DB_DATABASE"]?.isEmpty != false { reason = "DB_DATABASE is not configured." }
        else if !["127.0.0.1", "localhost"].contains(values["DB_HOST"]?.lowercased() ?? "") { reason = "Vaelen-managed databases are available through 127.0.0.1." }
        else if ["DB_HOST", "DB_PORT", "DB_DATABASE", "DB_USERNAME", "DB_PASSWORD"].contains(where: { values[$0]?.contains("$") == true }) { reason = "Database settings use environment interpolation that Vaelen cannot resolve." }
        else { reason = nil }
        return ProjectDatabaseEnvironment(
            driver: driver,
            host: values["DB_HOST"],
            port: port,
            database: values["DB_DATABASE"],
            username: values["DB_USERNAME"],
            passwordConfigured: values["DB_PASSWORD"]?.isEmpty == false,
            envFilePresent: true,
            revision: revision(contents: contents),
            unavailableReason: reason
        )
    }

    public func updateDatabase(projectRoot: URL, database: String, expectedRevision: String) throws -> String {
        let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath()
        let file = root.appendingPathComponent(".env")
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<String, Error>?
        coordinator.coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { coordinatedFile in
            result = Result {
                let values = try readValues(file: coordinatedFile, root: root)
                guard revision(contents: values.contents) == expectedRevision else {
                    throw ProjectDatabaseEnvironmentError.changedSinceInspection
                }
                let limit = ProjectDatabaseDriver(environmentValue: values.values["DB_CONNECTION"]) == .mysql ? 64 : 63
                guard database.range(of: "^[A-Za-z0-9_-]{1,\(limit)}\\z", options: .regularExpression) != nil else {
                    throw ProjectDatabaseEnvironmentError.invalidDatabaseName
                }
                let updated = try replacingDatabase(in: values.contents, with: database)
                let temporary = coordinatedFile.deletingLastPathComponent().appendingPathComponent(".env.vaelen-\(UUID().uuidString).tmp")
                defer { try? FileManager.default.removeItem(at: temporary) }
                try FileManager.default.copyItem(at: coordinatedFile, to: temporary)
                let handle = try FileHandle(forWritingTo: temporary)
                try handle.truncate(atOffset: 0)
                try handle.write(contentsOf: Data(updated.utf8))
                try handle.synchronize()
                try handle.close()
                try beforeReplacement?(coordinatedFile)
                let latest = try readValues(file: coordinatedFile, root: root)
                guard revision(contents: latest.contents) == expectedRevision else {
                    throw ProjectDatabaseEnvironmentError.changedSinceInspection
                }
                _ = try FileManager.default.replaceItemAt(coordinatedFile, withItemAt: temporary)
                return revision(contents: updated)
            }
        }
        if coordinationError != nil { throw ProjectDatabaseEnvironmentError.writeFailed }
        guard let result else { throw ProjectDatabaseEnvironmentError.writeFailed }
        return try result.get()
    }

    private func readValues(file: URL, root: URL) throws -> DatabaseEnvironmentValues {
        let metadata = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard metadata?.isSymbolicLink != true,
              metadata?.isRegularFile == true,
              (metadata?.fileSize ?? Int.max) <= 2_097_152,
              file.resolvingSymlinksInPath().deletingLastPathComponent().path == root.path,
              let data = try? Data(contentsOf: file), data.count <= 2_097_152,
              let contents = String(data: data, encoding: .utf8) else {
            throw ProjectDatabaseEnvironmentError.unavailable("The project .env file is unreadable, unsafe, or larger than 2 MB.")
        }
        return .init(contents: contents, values: parse(contents))
    }

    private func parse(_ contents: String) -> [String: String] {
        var values = [String: String]()
        for line in contents.components(separatedBy: "\n") {
            let body = line.hasSuffix("\r") ? String(line.dropLast()) : line
            let trimmed = body.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, !trimmed.hasPrefix("#") else { continue }
            var assignment = trimmed
            if assignment.hasPrefix("export ") { assignment = String(assignment.dropFirst(7)) }
            guard let separator = assignment.firstIndex(of: "=") else { continue }
            let key = assignment[..<separator].trimmingCharacters(in: .whitespaces)
            guard key.range(of: "^[A-Za-z_][A-Za-z0-9_]*\\z", options: .regularExpression) != nil else { continue }
            values[key] = parseValue(String(assignment[assignment.index(after: separator)...]))
        }
        return values
    }

    private func parseValue(_ raw: String) -> String {
        let value = raw.trimmingCharacters(in: .whitespaces)
        if let quote = value.first, quote == "'" || quote == "\"" {
            var result = ""
            var escaped = false
            for character in value.dropFirst() {
                if escaped {
                    switch character {
                    case quote, "\\": result.append(character)
                    case "n" where quote == "\"": result.append("\n")
                    case "r" where quote == "\"": result.append("\r")
                    case "t" where quote == "\"": result.append("\t")
                    default:
                        result.append("\\")
                        result.append(character)
                    }
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == quote {
                    return result
                } else {
                    result.append(character)
                }
            }
            if escaped { result.append("\\") }
            return result
        }
        if let comment = value.range(of: #"\s+#"#, options: .regularExpression) {
            return String(value[..<comment.lowerBound]).trimmingCharacters(in: .whitespaces)
        }
        return value
    }

    private func replacingDatabase(in contents: String, with database: String) throws -> String {
        var lines = contents.components(separatedBy: "\n")
        var found = 0
        for index in lines.indices {
            let line = lines[index]
            let carriageReturn = line.hasSuffix("\r")
            let body = carriageReturn ? String(line.dropLast()) : line
            guard let range = assignmentValueRange(in: body, key: "DB_DATABASE") else { continue }
            found += 1
            let replaced = body.replacingCharacters(in: range, with: database)
            lines[index] = carriageReturn ? replaced + "\r" : replaced
        }
        guard found <= 1 else { throw ProjectDatabaseEnvironmentError.duplicateDatabaseKey }
        if found == 0 {
            let separator = contents.isEmpty || contents.hasSuffix("\n") ? "" : "\n"
            return contents + separator + "DB_DATABASE=\(database)"
        }
        return lines.joined(separator: "\n")
    }

    private func assignmentValueRange(in line: String, key expectedKey: String) -> Range<String.Index>? {
        let leading = line.prefix(while: { $0 == " " || $0 == "\t" })
        var start = line.index(line.startIndex, offsetBy: leading.count)
        if line[start...].hasPrefix("export ") { start = line.index(start, offsetBy: 7) }
        guard let separator = line[start...].firstIndex(of: "=") else { return nil }
        let key = line[start..<separator].trimmingCharacters(in: .whitespaces)
        guard key == expectedKey else { return nil }
        let afterEquals = line.index(after: separator)
        let valueStart = line[afterEquals...].firstIndex(where: { $0 != " " && $0 != "\t" }) ?? afterEquals
        let commentStart = line[valueStart...].range(of: #"\s+#"#, options: .regularExpression)?.lowerBound ?? line.endIndex
        var valueEnd = commentStart
        while valueEnd > valueStart {
            let previous = line.index(before: valueEnd)
            guard line[previous] == " " || line[previous] == "\t" else { break }
            valueEnd = previous
        }
        return valueStart..<valueEnd
    }

    private func revision(contents: String) -> String {
        SHA256.hash(data: Data(contents.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private struct DatabaseEnvironmentValues {
        let contents: String
        let values: [String: String]
    }
}
