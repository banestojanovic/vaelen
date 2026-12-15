import Foundation
import Darwin
import CryptoKit

public enum PostgreSQLServiceError: Error, Equatable, Sendable, LocalizedError {
    case unsupportedPackage
    case invalidPackage(String)
    case missingInstance
    case existingInstanceMismatch
    case nonemptyDataDirectory
    case invalidDataDirectory
    case portConflict(Int)
    case processIdentityMismatch
    case processFailure(String)
    case runningOrClaimed

    public var errorDescription: String? {
        switch self {
        case .unsupportedPackage: "PostgreSQL package postgresql-18.6 is unavailable."
        case .invalidPackage(let reason): "PostgreSQL package validation failed: \(reason)"
        case .missingInstance: "The named PostgreSQL instance does not exist."
        case .existingInstanceMismatch: "The named PostgreSQL instance already exists with different settings."
        case .nonemptyDataDirectory: "The PostgreSQL data directory is not empty; existing files were preserved."
        case .invalidDataDirectory: "The PostgreSQL data directory is missing, unsafe, or not initialized for PostgreSQL 18; existing files were preserved."
        case .portConflict(let port): "Loopback port \(port) is already in use."
        case .processIdentityMismatch: "The PostgreSQL process identity could not be verified; it was left untouched."
        case .processFailure(let reason): reason
        case .runningOrClaimed: "The PostgreSQL instance must be stopped and unclaimed before removal."
        }
    }
}

public protocol PostgreSQLArtifactDownloader: Sendable { func download(_ source: URL, to destination: URL) throws }

public struct SystemPostgreSQLArtifactDownloader: PostgreSQLArtifactDownloader {
    public init() {}
    public func download(_ source: URL, to destination: URL) throws {
        if source.isFileURL { try FileManager.default.copyItem(at: source, to: destination); return }
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/curl"); process.arguments = ["-fL", "-o", destination.path, source.absoluteString]
        let error = Pipe(); process.standardError = error; try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PostgreSQLServiceError.processFailure(String(data: error.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "download failed") }
    }
}

public struct PostgreSQLServiceStatus: Equatable, Sendable {
    public let record: ServiceInstanceRecord?
    public let health: String
    public let pid: Int32?
    public let queryOutput: String?
}

public final class PostgreSQLServiceModule: @unchecked Sendable {
    public static let packageIdentifier = "postgresql-18.6"
    public static let installedVersion = "18.6"
    static let postgresqlSourceURL = URL(string: "https://ftp.postgresql.org/pub/source/v18.6/postgresql-18.6.tar.gz")!
    static let postgresqlSourceSHA256 = "983ee554ec53dbeb9b70797bef9fcf4e67e117e7e48ca1463cc80b3ff8e8ff3f"
    static let icuSourceURL = URL(string: "https://github.com/unicode-org/icu/releases/download/release-78.3/icu4c-78.3-sources.tgz")!
    static let icuSourceSHA256 = "3a2e7a47604ba702f345878308e6fefeca612ee895cf4a5f222e7955fabfe0c0"
    static let packageBinaries: Set<String> = ["postgres", "initdb", "psql", "pg_dump", "pg_dumpall", "pg_restore", "createdb", "createuser", "dropdb", "dropuser", "vacuumdb", "clusterdb", "reindexdb", "pg_isready", "pg_basebackup", "pg_receivewal", "pg_recvlogical", "pg_resetwal", "pg_verifybackup", "pg_waldump"]
    private let layout: VaelenFilesystemLayout
    private let repository: ServiceInstanceRepository
    private let packageSource: URL
    private let shutdownTimeout: TimeInterval
    private let downloader: any PostgreSQLArtifactDownloader
    private let manager = FileManager.default
    private let lock = NSRecursiveLock()
    private var ownedProcesses: [String: Process] = [:]

    public init(layout: VaelenFilesystemLayout, repository: ServiceInstanceRepository, packageRoot: URL? = nil, shutdownTimeout: TimeInterval = 10, downloader: any PostgreSQLArtifactDownloader = SystemPostgreSQLArtifactDownloader()) {
        self.layout = layout
        self.repository = repository
        self.packageSource = (packageRoot ?? layout.postgresqlPackagesDirectoryURL.appendingPathComponent(Self.packageIdentifier, isDirectory: true)).resolvingSymlinksInPath().standardizedFileURL
        self.shutdownTimeout = shutdownTimeout
        self.downloader = downloader
    }

    public func packageInstalled() -> Bool {
        packageSource.lastPathComponent == Self.packageIdentifier
            && (try? packageSource.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
            && isExecutable(packageSource.appendingPathComponent("bin/postgres"))
            && isExecutable(packageSource.appendingPathComponent("bin/initdb"))
            && isExecutable(packageSource.appendingPathComponent("bin/psql"))
    }

    public func install() throws -> String {
        lock.lock(); defer { lock.unlock() }
        if packageInstalled() {
            _ = try validatedPackage()
            return Self.packageIdentifier
        }
        let finalPackage = layout.postgresqlPackagesDirectoryURL.appendingPathComponent(Self.packageIdentifier, isDirectory: true)
        guard !manager.fileExists(atPath: finalPackage.path) else {
            throw PostgreSQLServiceError.invalidPackage("incomplete PostgreSQL package directory \(finalPackage.path) already exists; remove it and retry")
        }
        let operation = UUID().uuidString
        let staging = layout.stagingDirectoryURL.appendingPathComponent("postgresql-\(operation)", isDirectory: true)
        let downloads = layout.downloadsDirectoryURL.appendingPathComponent("postgresql-\(operation)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging); try? manager.removeItem(at: downloads) }
        var installStarted = false
        do {
            let postgresqlArchive = downloads.appendingPathComponent("postgresql-18.6.tar.gz")
            try downloader.download(Self.postgresqlSourceURL, to: postgresqlArchive)
            guard sha256(postgresqlArchive) == Self.postgresqlSourceSHA256 else {
                throw PostgreSQLServiceError.invalidPackage("SHA-256 mismatch for the PostgreSQL source archive")
            }
            let icuArchive = downloads.appendingPathComponent("icu4c-78.3-sources.tgz")
            try downloader.download(Self.icuSourceURL, to: icuArchive)
            guard sha256(icuArchive) == Self.icuSourceSHA256 else {
                throw PostgreSQLServiceError.invalidPackage("SHA-256 mismatch for the ICU source archive")
            }
            let postgresqlExtract = staging.appendingPathComponent("postgresql-sources", isDirectory: true)
            let icuExtract = staging.appendingPathComponent("icu-sources", isDirectory: true)
            try extract(postgresqlArchive, to: postgresqlExtract)
            try extract(icuArchive, to: icuExtract)
            let postgresqlSource = try singleRoot(postgresqlExtract)
            let icuSource = try singleRoot(icuExtract)
            let buildLog = staging.appendingPathComponent("build.log")
            manager.createFile(atPath: buildLog.path, contents: nil)
            let jobs = "-j\(min(8, ProcessInfo.processInfo.activeProcessorCount))"
            var environment = buildEnvironment()
            let compilerFlags = "-arch arm64 -mmacosx-version-min=14.0"
            environment["CFLAGS"] = compilerFlags
            environment["CXXFLAGS"] = compilerFlags
            environment["LDFLAGS"] = "\(compilerFlags) -Wl,-headerpad_max_install_names"
            let icuInstall = staging.appendingPathComponent("icu-install", isDirectory: true)
            try buildRun(icuSource.appendingPathComponent("source/runConfigureICU"), arguments: ["MacOSX", "--prefix=\(icuInstall.path)", "--disable-samples", "--disable-tests", "--enable-static", "--disable-shared", "--with-data-packaging=static"], workingDirectory: icuSource, environment: environment, logURL: buildLog)
            try buildRun(URL(fileURLWithPath: "/usr/bin/make"), arguments: [jobs], workingDirectory: icuSource, environment: environment, logURL: buildLog)
            try buildRun(URL(fileURLWithPath: "/usr/bin/make"), arguments: ["install"], workingDirectory: icuSource, environment: environment, logURL: buildLog)
            let postgresqlBuild = staging.appendingPathComponent("postgresql-build", isDirectory: true)
            try manager.createDirectory(at: postgresqlBuild, withIntermediateDirectories: true)
            environment["CPPFLAGS"] = "\(compilerFlags) -I\(icuInstall.path)/include"
            environment["LDFLAGS"] = "\(compilerFlags) -Wl,-headerpad_max_install_names -L\(icuInstall.path)/lib -lc++"
            environment["ICU_CFLAGS"] = "-I\(icuInstall.path)/include"
            environment["ICU_LIBS"] = "-L\(icuInstall.path)/lib -licui18n -licuuc -licudata -lc++"
            try buildRun(postgresqlSource.appendingPathComponent("configure"), arguments: ["--prefix=\(finalPackage.path)", "--with-icu", "--without-readline", "--without-ldap", "--without-pam", "--without-gssapi", "--without-krb5", "--without-libxml", "--without-libxslt", "--disable-rpath", "--disable-debug"], workingDirectory: postgresqlBuild, environment: environment, logURL: buildLog)
            installStarted = true
            try buildRun(URL(fileURLWithPath: "/usr/bin/make"), arguments: [jobs], workingDirectory: postgresqlBuild, environment: environment, logURL: buildLog)
            try buildRun(URL(fileURLWithPath: "/usr/bin/make"), arguments: ["install"], workingDirectory: postgresqlBuild, environment: environment, logURL: buildLog)
            try pruneInstalledPackage(finalPackage)
            _ = try validatedPackage()
            return Self.packageIdentifier
        } catch {
            if installStarted { try? manager.removeItem(at: finalPackage) }
            throw error
        }
    }

    private func buildEnvironment() -> [String: String] {
        let sdkPath = (try? commandOutput("/usr/bin/xcrun", arguments: ["--sdk", "macosx", "--show-sdk-path"]))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
        if !sdkPath.isEmpty { environment["SDKROOT"] = sdkPath }
        environment["MACOSX_DEPLOYMENT_TARGET"] = "14.0"
        environment["CC"] = "/usr/bin/clang"
        environment["CXX"] = "/usr/bin/clang++"
        environment["LC_ALL"] = "C"
        environment["ZERO_AR_DATE"] = "1"
        return environment
    }

    private func commandOutput(_ executablePath: String, arguments: [String]) throws -> String {
        let process = Process(); process.executableURL = URL(fileURLWithPath: executablePath); process.arguments = arguments
        let output = Pipe(); process.standardOutput = output; process.standardError = Pipe()
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PostgreSQLServiceError.processFailure("\(executablePath) failed (\(process.terminationStatus))") }
        return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    private func buildRun(_ executable: URL, arguments: [String], workingDirectory: URL, environment: [String: String], logURL: URL) throws {
        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            throw PostgreSQLServiceError.processFailure("Could not open the PostgreSQL build log.")
        }
        defer { try? logHandle.close() }
        _ = try? logHandle.seekToEnd()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = workingDirectory
        process.environment = environment
        process.standardOutput = logHandle
        process.standardError = logHandle
        do {
            try process.run()
        } catch {
            throw PostgreSQLServiceError.processFailure("Could not launch \(executable.path): \(error.localizedDescription)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            let tail = buildLogTail(logURL)
            throw PostgreSQLServiceError.processFailure("\(executable.lastPathComponent) failed (\(process.terminationStatus)). \(tail)")
        }
    }

    private func buildLogTail(_ logURL: URL) -> String {
        guard let data = try? Data(contentsOf: logURL), data.count > 600 else {
            return String(data: (try? Data(contentsOf: logURL)) ?? Data(), encoding: .utf8) ?? ""
        }
        return String(data: data.suffix(600), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private func extract(_ archive: URL, to directory: URL) throws {
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/tar"); process.arguments = ["-xzf", archive.path, "-C", directory.path]
        let errorPipe = Pipe(); process.standardError = errorPipe
        try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw PostgreSQLServiceError.invalidPackage("source archive extraction failed: \(String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")")
        }
    }

    private func singleRoot(_ directory: URL) throws -> URL {
        let roots = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        guard roots.count == 1, let root = roots.first else {
            throw PostgreSQLServiceError.invalidPackage("source archive has an unexpected layout")
        }
        return root
    }

    private func pruneInstalledPackage(_ package: URL) throws {
        let bin = package.appendingPathComponent("bin", isDirectory: true)
        if let entries = try? manager.contentsOfDirectory(at: bin, includingPropertiesForKeys: [.isRegularFileKey]) {
            for entry in entries where (try? entry.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true && !Self.packageBinaries.contains(entry.lastPathComponent) {
                try? manager.removeItem(at: entry)
            }
        }
        for relative in ["lib/pkgconfig", "lib/pgxs", "include", "share/doc"] {
            try? manager.removeItem(at: package.appendingPathComponent(relative))
        }
    }

    private func sha256(_ url: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try? handle.read(upToCount: 1 << 20)
            guard let chunk, !chunk.isEmpty else { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func availableLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw PostgreSQLServiceError.processFailure("Could not allocate a loopback socket.") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw PostgreSQLServiceError.processFailure("Could not reserve a loopback port.") }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let read = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard read == 0 else { throw PostgreSQLServiceError.processFailure("Could not read the reserved loopback port.") }
        return Int(UInt16(bigEndian: actual.sin_port))
    }

    public func create(id: ServiceInstanceID, port: Int) throws -> ServiceInstanceRecord {
        lock.lock(); defer { lock.unlock() }
        guard id.kind == .postgresql, (1...65535).contains(port) else { throw SQLiteStateError.invalidRecord }
        let package = try validatedPackage()
        let paths = instancePaths(id)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: Self.packageIdentifier, endpoint: .postgresql(port: port), dataDirectory: paths.data.path)
        if let existing = try repository.instance(id) {
            guard existing == record else { throw PostgreSQLServiceError.existingInstanceMismatch }
            try repository.saveManuallyClaimedInstance(existing)
            return existing
        }
        try manager.createDirectory(at: paths.root, withIntermediateDirectories: true)
        if manager.fileExists(atPath: paths.data.path) {
            let contents = try manager.contentsOfDirectory(atPath: paths.data.path)
            guard contents.isEmpty else { throw PostgreSQLServiceError.nonemptyDataDirectory }
        } else {
            try manager.createDirectory(at: paths.data, withIntermediateDirectories: true)
        }
        let initdb = try run(package.appendingPathComponent("bin/initdb"), ["-D", paths.data.path, "--encoding=UTF8", "--locale=C"], timeout: 60)
        guard initdb.status == 0 else { throw PostgreSQLServiceError.processFailure(initdb.output) }
        try repository.saveManuallyClaimedInstance(record)
        return record
    }

    public func status(id: ServiceInstanceID) throws -> PostgreSQLServiceStatus {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { return PostgreSQLServiceStatus(record: nil, health: "not-created", pid: nil, queryOutput: nil) }
        guard let evidence = readEvidence(id) else {
            return PostgreSQLServiceStatus(record: record, health: dataDirectoryIsReady(record, id: id) ? "stopped" : "data-directory-invalid", pid: nil, queryOutput: nil)
        }
        guard processExists(evidence.pid) else {
            try? manager.removeItem(at: instancePaths(id).evidence)
            return PostgreSQLServiceStatus(record: record, health: dataDirectoryIsReady(record, id: id) ? "stopped" : "data-directory-invalid", pid: nil, queryOutput: nil)
        }
        guard processMatches(evidence, record: record) else { return PostgreSQLServiceStatus(record: record, health: "identity-unverified", pid: evidence.pid, queryOutput: nil) }
        guard let package = try? validatedPackage(), package.appendingPathComponent("bin/psql").path == evidence.psqlPath else {
            return PostgreSQLServiceStatus(record: record, health: "identity-unverified", pid: evidence.pid, queryOutput: nil)
        }
        let check = try? run(package.appendingPathComponent("bin/psql"), ["-h", "127.0.0.1", "-p", "\(record.endpoint.portNumbers.first)", "-d", "postgres", "-At", "-c", "SELECT 1, current_setting('server_version'), current_setting('data_directory')"], timeout: 8)
        guard let check, check.status == 0 else { return PostgreSQLServiceStatus(record: record, health: "unhealthy", pid: evidence.pid, queryOutput: check?.output) }
        let output = check.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let expectedVersion = output.split(separator: "|").dropFirst().first.map(String.init)
        let expectedDirectory = output.split(separator: "|").dropFirst(2).first.map(String.init)
        guard output.hasPrefix("1|18.6"), expectedVersion?.hasPrefix("18.") == true,
              URL(fileURLWithPath: expectedDirectory ?? "").standardizedFileURL.path == URL(fileURLWithPath: record.dataDirectory).standardizedFileURL.path else {
            return PostgreSQLServiceStatus(record: record, health: "unhealthy", pid: evidence.pid, queryOutput: output)
        }
        return PostgreSQLServiceStatus(record: record, health: "healthy", pid: evidence.pid, queryOutput: output)
    }

    public func databaseNames(id: ServiceInstanceID) throws -> [String] {
        guard try status(id: id).health == "healthy" else {
            throw PostgreSQLServiceError.processFailure("The PostgreSQL instance must be healthy before listing project databases.")
        }
        let package = try validatedPackage()
        guard let port = try repository.instance(id)?.endpoint.portNumbers.first else { throw PostgreSQLServiceError.missingInstance }
        let query = "SELECT datname FROM pg_database WHERE datistemplate = false ORDER BY datname"
        let result = try run(package.appendingPathComponent("bin/psql"), ["-X", "-h", "127.0.0.1", "-p", "\(port)", "-d", "postgres", "-At", "-v", "ON_ERROR_STOP=1", "-c", query], timeout: 8)
        guard result.status == 0 else { throw PostgreSQLServiceError.processFailure(result.output) }
        return result.output.split(whereSeparator: \.isNewline).map(String.init)
    }

    public func createDatabase(id: ServiceInstanceID, named name: String) throws {
        guard name.range(of: "^[A-Za-z0-9_-]{1,63}\\z", options: .regularExpression) != nil else {
            throw PostgreSQLServiceError.processFailure("The database name must contain only letters, numbers, underscores, or hyphens.")
        }
        guard try status(id: id).health == "healthy" else {
            throw PostgreSQLServiceError.processFailure("The PostgreSQL instance must be healthy before creating a project database.")
        }
        let package = try validatedPackage()
        guard let port = try repository.instance(id)?.endpoint.portNumbers.first else { throw PostgreSQLServiceError.missingInstance }
        let result = try run(package.appendingPathComponent("bin/psql"), ["-X", "-h", "127.0.0.1", "-p", "\(port)", "-d", "postgres", "-v", "ON_ERROR_STOP=1", "-c", "CREATE DATABASE \"\(name)\""], timeout: 8)
        guard result.status == 0 else { throw PostgreSQLServiceError.processFailure(result.output) }
    }

    public func start(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { throw PostgreSQLServiceError.missingInstance }
        if let status = try? self.status(id: id), status.health == "healthy" {
            try ensurePostgresRole(package: validatedPackage(), port: record.endpoint.portNumbers.first)
            return
        }
        if let evidence = readEvidence(id), processExists(evidence.pid) { throw PostgreSQLServiceError.processIdentityMismatch }
        guard dataDirectoryIsReady(record, id: id) else { throw PostgreSQLServiceError.invalidDataDirectory }
        let package = try validatedPackage()
        let port = record.endpoint.portNumbers.first
        guard portIsFree(port) else { throw PostgreSQLServiceError.portConflict(port) }
        let paths = instancePaths(id)
        try manager.createDirectory(at: paths.socket, withIntermediateDirectories: true)
        try manager.createDirectory(at: paths.runtime, withIntermediateDirectories: true)
        let options = "-h 127.0.0.1 -p \(port) -k \(paths.socket.path)"
        try manager.createDirectory(at: paths.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: paths.log.path) { manager.createFile(atPath: paths.log.path, contents: nil) }
        let log = try FileHandle(forWritingTo: paths.log)
        try log.seekToEnd()
        let server = Process(); server.executableURL = package.appendingPathComponent("bin/postgres")
        server.arguments = ["-D", paths.data.path, "-h", "127.0.0.1", "-p", "\(port)", "-k", paths.socket.path]
        server.environment = ["PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "HOME": layout.rootURL.path, "LC_ALL": "C", "TZ": "UTC"]
        server.standardOutput = log; server.standardError = log
        try server.run()
        let pid = server.processIdentifier
        let identityDeadline = Date().addingTimeInterval(5)
        var identity: (startedAt: String, executable: String, command: String)?
        while Date() < identityDeadline {
            identity = processIdentity(pid)
            if identity != nil { break }
            usleep(20_000)
        }
        guard let identity, identity.command.contains(paths.data.path), canonicalPath(identity.executable) == canonicalPath(package.appendingPathComponent("bin/postgres").path) else {
            if server.isRunning { server.terminate(); server.waitUntilExit() }
            let logText = (try? String(contentsOf: paths.log, encoding: .utf8)) ?? ""
            throw PostgreSQLServiceError.processFailure("PostgreSQL process identity did not match after start. pid=\(pid) observed=\(String(describing: identity)) expected=\(package.appendingPathComponent("bin/postgres").path) log=\(logText)")
        }
        let evidence = ProcessEvidence(pid: pid, startedAt: identity.startedAt, executable: identity.executable, command: identity.command, dataDirectory: paths.data.path, port: port, psqlPath: package.appendingPathComponent("bin/psql").path)
        try JSONEncoder().encode(evidence).write(to: paths.evidence, options: .atomic)
        ownedProcesses[id.name.value] = server
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if try status(id: id).health == "healthy" {
                try ensurePostgresRole(package: package, port: port)
                return
            }
            usleep(100_000)
        }
        throw PostgreSQLServiceError.processFailure("PostgreSQL started but did not pass its exact data-directory and version health check; process evidence was retained.")
    }

    private func ensurePostgresRole(package: URL, port: Int?) throws {
        guard let port else { return }
        let sql = "DO $$ BEGIN IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'postgres') THEN CREATE ROLE postgres WITH LOGIN SUPERUSER; END IF; END $$;"
        let result = try run(package.appendingPathComponent("bin/psql"), ["-h", "127.0.0.1", "-p", String(port), "-d", "postgres", "-v", "ON_ERROR_STOP=1", "-c", sql], timeout: 15)
        guard result.status == 0 else { throw PostgreSQLServiceError.processFailure(result.output) }
    }

    public func stop(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { throw PostgreSQLServiceError.missingInstance }
        guard let evidence = readEvidence(id) else { return }
        guard processMatches(evidence, record: record) else { throw PostgreSQLServiceError.processIdentityMismatch }
        let package = try validatedPackage()
        guard kill(evidence.pid, SIGTERM) == 0 || errno == ESRCH else { throw PostgreSQLServiceError.processFailure("PostgreSQL graceful shutdown signal failed; process evidence and data were retained.") }
        let deadline = Date().addingTimeInterval(shutdownTimeout)
        while Date() < deadline && processExists(evidence.pid) { usleep(50_000) }
        guard !processExists(evidence.pid) else { throw PostgreSQLServiceError.processFailure("PostgreSQL did not stop before the deadline; process evidence and data were retained.") }
        ownedProcesses.removeValue(forKey: id.name.value)
        try? manager.removeItem(at: instancePaths(id).evidence)
    }

    public func remove(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { throw PostgreSQLServiceError.missingInstance }
        let health = try status(id: id).health
        guard (health == "stopped" || health == "data-directory-invalid"),
              portIsFree(record.endpoint.portNumbers.first) else { throw PostgreSQLServiceError.runningOrClaimed }
        do { try repository.removeStoppedInstance(id) }
        catch { throw PostgreSQLServiceError.runningOrClaimed }
        _ = record
    }

    private struct ProcessEvidence: Codable {
        let pid: Int32
        let startedAt: String
        let executable: String
        let command: String
        let dataDirectory: String
        let port: Int
        let psqlPath: String
    }
    private struct Paths {
        let root: URL; let data: URL; let socket: URL; let runtime: URL; let log: URL; let evidence: URL
    }
    private func instancePaths(_ id: ServiceInstanceID) -> Paths {
        let root = layout.postgresqlInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true)
        let runtime = layout.rootURL.appendingPathComponent("runtime/postgresql/\(id.name.value)", isDirectory: true)
        let socketToken = String(SHA256.hash(data: Data((layout.rootURL.path + "\u{0}" + id.name.value).utf8)).map { String(format: "%02x", $0) }.joined().prefix(24))
        let socket = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("vpg-\(socketToken)", isDirectory: true)
        return Paths(root: root, data: root.appendingPathComponent("data", isDirectory: true), socket: socket, runtime: runtime, log: layout.logsDirectoryURL.appendingPathComponent("postgresql/\(id.name.value).log"), evidence: runtime.appendingPathComponent("process.json"))
    }
    private func dataDirectoryIsReady(_ record: ServiceInstanceRecord, id: ServiceInstanceID) -> Bool {
        let data = instancePaths(id).data
        guard URL(fileURLWithPath: record.dataDirectory).standardizedFileURL.path == data.standardizedFileURL.path,
              let directoryValues = try? data.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              directoryValues.isDirectory == true, directoryValues.isSymbolicLink != true else { return false }
        let versionURL = data.appendingPathComponent("PG_VERSION")
        guard let versionValues = try? versionURL.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              versionValues.isRegularFile == true, versionValues.isSymbolicLink != true,
              let version = try? String(contentsOf: versionURL, encoding: .utf8) else { return false }
        return version.trimmingCharacters(in: .whitespacesAndNewlines) == "18"
    }
    private func validatedPackage() throws -> URL {
        if isExecutable(packageSource.appendingPathComponent("bin/postgres")), isExecutable(packageSource.appendingPathComponent("bin/initdb")), isExecutable(packageSource.appendingPathComponent("bin/psql")) {
            guard packageSource.lastPathComponent == Self.packageIdentifier,
                  (try? packageSource.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw PostgreSQLServiceError.invalidPackage("package root must be the exact postgresql-18.6 directory") }
            let version = try? run(packageSource.appendingPathComponent("bin/postgres"), ["--version"], timeout: 3)
            guard version?.status == 0, version?.output.contains("18.6") == true else { throw PostgreSQLServiceError.invalidPackage("unexpected PostgreSQL executable version") }
            return packageSource
        }
        throw PostgreSQLServiceError.unsupportedPackage
    }

    private func isExecutable(_ url: URL) -> Bool { manager.isExecutableFile(atPath: url.path) }
    private func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) throws -> (status: Int32, output: String) {
        try manager.createDirectory(at: layout.cacheDirectoryURL.appendingPathComponent("postgresql-command-logs", isDirectory: true), withIntermediateDirectories: true)
        let logURL = layout.cacheDirectoryURL.appendingPathComponent("postgresql-command-logs", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let fd = open(logURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { throw PostgreSQLServiceError.processFailure("Could not create a private command log.") }
        close(fd)
        defer { try? manager.removeItem(at: logURL) }
        var actions: posix_spawn_file_actions_t? = nil
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw PostgreSQLServiceError.processFailure("Could not initialize command output redirection.") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        _ = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, logURL.path, O_WRONLY | O_APPEND, 0o600)
        _ = posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)
        var argv: [UnsafeMutablePointer<CChar>?] = ([executable.path] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable.path, &actions, nil, &argv, environ)
        guard spawnResult == 0 else { throw PostgreSQLServiceError.processFailure("Could not launch command \(executable.path): \(spawnResult)") }
        let deadline = Date().addingTimeInterval(timeout)
        var waitStatus: Int32 = 0
        while true {
            let waited = waitpid(pid, &waitStatus, WNOHANG)
            if waited == pid { break }
            if waited < 0 {
                if errno == EINTR { continue }
                throw PostgreSQLServiceError.processFailure("Could not observe command exit: \(executable.path)")
            }
            if Date() >= deadline {
                _ = kill(pid, SIGTERM)
                let terminationDeadline = Date().addingTimeInterval(1)
                repeat {
                    let reaped = waitpid(pid, &waitStatus, WNOHANG)
                    if reaped == pid { break }
                    if reaped < 0 && errno != EINTR { break }
                    usleep(20_000)
                } while Date() < terminationDeadline
                if waitpid(pid, &waitStatus, WNOHANG) == 0 { _ = kill(pid, SIGKILL); _ = waitpid(pid, &waitStatus, 0) }
                throw PostgreSQLServiceError.processFailure("Command timed out: \(executable.path)")
            }
            usleep(20_000)
        }
        let output = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
        let code = (waitStatus & 0x7f) == 0 ? (waitStatus >> 8) & 0xff : 128 + (waitStatus & 0x7f)
        return (code, output)
    }
    private func portIsFree(_ port: Int) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0); guard fd >= 0 else { return false }; defer { close(fd) }
        var address = sockaddr_in(); address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET); address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian); address.sin_port = in_port_t(port).bigEndian
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }
    private func readEvidence(_ id: ServiceInstanceID) -> ProcessEvidence? { try? JSONDecoder().decode(ProcessEvidence.self, from: Data(contentsOf: instancePaths(id).evidence)) }
    private func processExists(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }
    private func processIdentity(_ pid: Int32) -> (startedAt: String, executable: String, command: String)? {
        guard let ps = try? run(URL(fileURLWithPath: "/bin/ps"), ["-p", "\(pid)", "-o", "lstart=,command="], timeout: 3), ps.status == 0,
              let executable = procPath(pid) else { return nil }
        let parts = ps.output.trimmingCharacters(in: .whitespacesAndNewlines).split(maxSplits: 5, whereSeparator: \.isWhitespace)
        guard parts.count >= 6 else { return nil }
        return (parts.prefix(5).joined(separator: " "), canonicalPath(executable), parts.dropFirst(5).joined(separator: " "))
    }
    private func procPath(_ pid: Int32) -> String? {
        var buffer = [CChar](repeating: 0, count: 4096)
        let count = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return count > 0 ? String(cString: buffer) : nil
    }
    private func processMatches(_ evidence: ProcessEvidence, record: ServiceInstanceRecord) -> Bool {
        guard evidence.dataDirectory == record.dataDirectory, evidence.port == record.endpoint.portNumbers.first,
              let identity = processIdentity(evidence.pid) else { return false }
        return identity.startedAt == evidence.startedAt && identity.executable == evidence.executable && identity.command == evidence.command && identity.command.contains(record.dataDirectory)
    }
    private func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
