import Foundation
import Darwin
import CryptoKit

public enum ValkeyServiceError: Error, Equatable, Sendable, LocalizedError, CustomStringConvertible {
    case unsupportedPackage
    case invalidPackage(String)
    case missingInstance
    case existingInstanceMismatch
    case nonemptyDataDirectory
    case invalidDataDirectory
    case recoveryRequired
    case portConflict(Int)
    case processIdentityMismatch
    case processFailure(String)
    case runningOrClaimed

    public var errorDescription: String? {
        switch self {
        case .unsupportedPackage: "Valkey package valkey-9.1.2 is unavailable."
        case .invalidPackage(let reason): "Valkey package validation failed: \(reason)"
        case .missingInstance: "The named Valkey instance does not exist."
        case .existingInstanceMismatch: "The named Valkey instance already exists with different settings."
        case .nonemptyDataDirectory: "The Valkey data directory is not empty; existing files were preserved."
        case .invalidDataDirectory: "The Valkey data directory is missing or unsafe; existing files were preserved."
        case .recoveryRequired: "The Valkey data directory has an RDB snapshot but no append-only manifest. The snapshot was left untouched; restore the append-only files or handle recovery explicitly."
        case .portConflict(let port): "Loopback port \(port) is already in use."
        case .processIdentityMismatch: "The Valkey process identity could not be verified; it was left untouched."
        case .processFailure(let reason): reason
        case .runningOrClaimed: "The Valkey instance must be stopped and unclaimed before removal."
        }
    }

    public var description: String { errorDescription ?? "Valkey operation failed." }
}

public protocol ValkeyArtifactDownloader: Sendable { func download(_ source: URL, to destination: URL) throws }

public struct SystemValkeyArtifactDownloader: ValkeyArtifactDownloader {
    public init() {}
    public func download(_ source: URL, to destination: URL) throws {
        if source.isFileURL { try FileManager.default.copyItem(at: source, to: destination); return }
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/curl"); process.arguments = ["-fL", "-o", destination.path, source.absoluteString]
        let error = Pipe(); process.standardError = error; try process.run(); process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw ValkeyServiceError.processFailure(String(data: error.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "download failed") }
    }
}

public struct ValkeyServiceStatus: Equatable, Sendable {
    public let record: ServiceInstanceRecord?
    public let health: String
    public let pid: Int32?
    public let queryOutput: String?
}

public final class ValkeyServiceModule: @unchecked Sendable {
    public static let packageIdentifier = "valkey-9.1.2"
    static let sourceURL = URL(string: "https://github.com/valkey-io/valkey/archive/refs/tags/9.1.2.tar.gz")!
    public static let sourceSHA256 = "19c23908e7d57e8d91ef85b41f5646307582f10f4f0fb999bbf89ed24ec9c983"
    private let layout: VaelenFilesystemLayout
    private let repository: ServiceInstanceRepository
    private let packageSource: URL
    private let shutdownTimeout: TimeInterval
    private let downloader: any ValkeyArtifactDownloader
    private let sourceSHA256: String
    private let manager = FileManager.default
    private let lock = NSRecursiveLock()
    private var ownedProcesses: [String: Process] = [:]

    public init(layout: VaelenFilesystemLayout, repository: ServiceInstanceRepository, packageRoot: URL? = nil, shutdownTimeout: TimeInterval = 10, downloader: any ValkeyArtifactDownloader = SystemValkeyArtifactDownloader(), sourceSHA256: String = ValkeyServiceModule.sourceSHA256) {
        self.layout = layout
        self.repository = repository
        self.packageSource = (packageRoot ?? layout.valkeyPackagesDirectoryURL.appendingPathComponent(Self.packageIdentifier, isDirectory: true)).resolvingSymlinksInPath().standardizedFileURL
        self.shutdownTimeout = shutdownTimeout
        self.downloader = downloader
        self.sourceSHA256 = sourceSHA256
    }

    public func packageInstalled() -> Bool { (try? validatedPackage()) != nil }

    public func install() throws -> String {
        lock.lock(); defer { lock.unlock() }
        if packageInstalled() { return Self.packageIdentifier }
        let finalPackage = layout.valkeyPackagesDirectoryURL.appendingPathComponent(Self.packageIdentifier, isDirectory: true)
        guard !manager.fileExists(atPath: finalPackage.path) else {
            throw ValkeyServiceError.invalidPackage("incomplete Valkey package directory \(finalPackage.path) already exists; remove it and retry")
        }
        let operation = UUID().uuidString
        let staging = layout.stagingDirectoryURL.appendingPathComponent("valkey-\(operation)", isDirectory: true)
        let downloads = layout.downloadsDirectoryURL.appendingPathComponent("valkey-\(operation)", isDirectory: true)
        try manager.createDirectory(at: layout.valkeyPackagesDirectoryURL, withIntermediateDirectories: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging); try? manager.removeItem(at: downloads) }
        let archive = downloads.appendingPathComponent("valkey-9.1.2.tar.gz")
        try downloader.download(Self.sourceURL, to: archive)
        guard sha256(archive) == sourceSHA256.lowercased() else {
            throw ValkeyServiceError.invalidPackage("SHA-256 mismatch for the Valkey source archive")
        }
        let extractDirectory = staging.appendingPathComponent("valkey-sources", isDirectory: true)
        try extract(archive, to: extractDirectory)
        let source = try singleRoot(extractDirectory)
        let buildLog = staging.appendingPathComponent("build.log")
        manager.createFile(atPath: buildLog.path, contents: nil)
        var environment = buildEnvironment()
        environment["CFLAGS"] = "-arch arm64 -mmacosx-version-min=14.0"
        let jobs = "-j\(min(8, ProcessInfo.processInfo.activeProcessorCount))"
        try buildRun(URL(fileURLWithPath: "/usr/bin/make"), arguments: [jobs, "MALLOC=libc", "BUILD_TLS=no", "DEBUG="], workingDirectory: source, environment: environment, logURL: buildLog)
        let bin = finalPackage.appendingPathComponent("bin", isDirectory: true)
        try manager.createDirectory(at: bin, withIntermediateDirectories: true)
        for name in ["valkey-server", "valkey-cli", "valkey-check-aof", "valkey-check-rdb"] {
            try manager.copyItem(at: source.appendingPathComponent("src/\(name)"), to: bin.appendingPathComponent(name))
        }
        do {
            _ = try validatedPackage()
        } catch {
            try? manager.removeItem(at: finalPackage)
            throw error
        }
        return Self.packageIdentifier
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
        guard process.terminationStatus == 0 else { throw ValkeyServiceError.processFailure("\(executablePath) failed (\(process.terminationStatus))") }
        return String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    private func buildRun(_ executable: URL, arguments: [String], workingDirectory: URL, environment: [String: String], logURL: URL) throws {
        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            throw ValkeyServiceError.processFailure("Could not open the Valkey build log.")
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
            throw ValkeyServiceError.processFailure("Could not launch \(executable.path): \(error.localizedDescription)")
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw ValkeyServiceError.processFailure("\(executable.lastPathComponent) failed (\(process.terminationStatus)). \(buildLogTail(logURL))")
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
            throw ValkeyServiceError.invalidPackage("source archive extraction failed: \(String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")")
        }
    }

    private func singleRoot(_ directory: URL) throws -> URL {
        let roots = try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
        guard roots.count == 1, let root = roots.first else {
            throw ValkeyServiceError.invalidPackage("source archive has an unexpected layout")
        }
        return root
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
        guard fd >= 0 else { throw ValkeyServiceError.processFailure("Could not allocate a loopback socket.") }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        address.sin_port = 0
        let bound = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard bound == 0 else { throw ValkeyServiceError.processFailure("Could not reserve a loopback port.") }
        var actual = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let read = withUnsafeMutablePointer(to: &actual) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
        guard read == 0 else { throw ValkeyServiceError.processFailure("Could not read the reserved loopback port.") }
        return Int(UInt16(bigEndian: actual.sin_port))
    }

    public func create(id: ServiceInstanceID, port: Int) throws -> ServiceInstanceRecord {
        lock.lock(); defer { lock.unlock() }
        guard id.kind == .valkey, (1...65535).contains(port) else { throw SQLiteStateError.invalidRecord }
        _ = try validatedPackage()
        let paths = instancePaths(id)
        let record = try ServiceInstanceRecord(id: id, packageIdentifier: Self.packageIdentifier, endpoint: .valkey(port: port), dataDirectory: paths.data.path)
        if let existing = try repository.instance(id) {
            guard existing == record else { throw ValkeyServiceError.existingInstanceMismatch }
            try repository.saveManuallyClaimedInstance(existing)
            return existing
        }
        try manager.createDirectory(at: paths.root, withIntermediateDirectories: true)
        if manager.fileExists(atPath: paths.data.path) {
            let contents = try manager.contentsOfDirectory(atPath: paths.data.path)
            guard contents.isEmpty else { throw ValkeyServiceError.nonemptyDataDirectory }
        } else {
            try manager.createDirectory(at: paths.data, withIntermediateDirectories: true)
        }
        try repository.saveManuallyClaimedInstance(record)
        return record
    }

    public func status(id: ServiceInstanceID) throws -> ValkeyServiceStatus {
        lock.lock(); defer { lock.unlock() }
        return try statusLocked(id: id)
    }

    private func statusLocked(id: ServiceInstanceID) throws -> ValkeyServiceStatus {
        guard let record = try repository.instance(id) else { return ValkeyServiceStatus(record: nil, health: "not-created", pid: nil, queryOutput: nil) }
        guard let evidence = readEvidence(id) else {
            guard dataDirectoryIsReady(record, id: id) else { return ValkeyServiceStatus(record: record, health: "data-directory-invalid", pid: nil, queryOutput: nil) }
            if hasSnapshotWithoutAppendOnlyManifest(id) { return ValkeyServiceStatus(record: record, health: "recovery-required", pid: nil, queryOutput: nil) }
            return ValkeyServiceStatus(record: record, health: portIsFree(record.endpoint.portNumbers.first) ? "stopped" : "identity-unverified", pid: nil, queryOutput: nil)
        }
        guard processExists(evidence.pid) else {
            try? manager.removeItem(at: instancePaths(id).evidence)
            guard dataDirectoryIsReady(record, id: id) else { return ValkeyServiceStatus(record: record, health: "data-directory-invalid", pid: nil, queryOutput: nil) }
            return ValkeyServiceStatus(record: record, health: hasSnapshotWithoutAppendOnlyManifest(id) ? "recovery-required" : "stopped", pid: nil, queryOutput: nil)
        }
        guard processMatches(evidence, record: record) else { return ValkeyServiceStatus(record: record, health: "identity-unverified", pid: evidence.pid, queryOutput: nil) }
        guard let package = try? validatedPackage(for: record.packageIdentifier), package.appendingPathComponent("bin/valkey-cli").path == evidence.cliPath else {
            return ValkeyServiceStatus(record: record, health: "identity-unverified", pid: evidence.pid, queryOutput: nil)
        }
        let cli = package.appendingPathComponent("bin/valkey-cli")
        let args = ["-h", "127.0.0.1", "-p", "\(record.endpoint.portNumbers.first)", "--raw"]
        let info = try? run(cli, args + ["INFO", "server"], timeout: 8)
        let directory = try? run(cli, args + ["CONFIG", "GET", "dir"], timeout: 8)
        let output = info?.output.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let values = directory?.output.split(whereSeparator: \.isNewline).map(String.init) ?? []
        let infoLines = output.split(whereSeparator: \.isNewline).map(String.init)
        let version = infoLines.first(where: { $0.hasPrefix("valkey_version:") }).map { $0.dropFirst("valkey_version:".count) }
        let expectedPort = record.endpoint.portNumbers.first
        guard info?.status == 0, directory?.status == 0, version.map(String.init) == Self.version(from: record.packageIdentifier), infoLines.contains("tcp_port:\(expectedPort)"), infoLines.contains(where: { $0.contains("bind=127.0.0.1,port=\(expectedPort)") }), infoLines.contains("process_id:\(evidence.pid)"), values.count >= 2, values[0] == "dir",
              URL(fileURLWithPath: values[1]).standardizedFileURL.path == URL(fileURLWithPath: record.dataDirectory).standardizedFileURL.path else {
            return ValkeyServiceStatus(record: record, health: "unhealthy", pid: evidence.pid, queryOutput: output)
        }
        return ValkeyServiceStatus(record: record, health: "healthy", pid: evidence.pid, queryOutput: output)
    }

    public func backupReadiness(id: ServiceInstanceID) throws -> ValkeyServiceStatus {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { return ValkeyServiceStatus(record: nil, health: "not-created", pid: nil, queryOutput: nil) }
        guard dataDirectoryIsReady(record, id: id) else { return ValkeyServiceStatus(record: record, health: "data-directory-invalid", pid: nil, queryOutput: nil) }
        var evidenceInfo = stat()
        let evidenceLookup = lstat(instancePaths(id).evidence.path, &evidenceInfo)
        let evidenceLookupError = errno
        guard evidenceLookup != 0, evidenceLookupError == ENOENT, portIsFree(record.endpoint.portNumbers.first) else {
            return ValkeyServiceStatus(record: record, health: "identity-unverified", pid: nil, queryOutput: nil)
        }
        let health = hasSnapshotWithoutAppendOnlyManifest(id) ? "recovery-required" : "stopped"
        return ValkeyServiceStatus(record: record, health: health, pid: nil, queryOutput: nil)
    }

    public func start(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        try startLocked(id: id)
    }

    private func startLocked(id: ServiceInstanceID) throws {
        guard let record = try repository.instance(id) else { throw ValkeyServiceError.missingInstance }
        if try statusLocked(id: id).health == "healthy" { return }
        if let evidence = readEvidence(id), processExists(evidence.pid) { throw ValkeyServiceError.processIdentityMismatch }
        guard dataDirectoryIsReady(record, id: id) else { throw ValkeyServiceError.invalidDataDirectory }
        guard !hasSnapshotWithoutAppendOnlyManifest(id) else { throw ValkeyServiceError.recoveryRequired }
        let package = try validatedPackage(for: record.packageIdentifier)
        let port = record.endpoint.portNumbers.first
        guard portIsFree(port) else { throw ValkeyServiceError.portConflict(port) }
        let paths = instancePaths(id)
        try manager.createDirectory(at: paths.runtime, withIntermediateDirectories: true)
        try manager.createDirectory(at: paths.log.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: paths.log.path) { manager.createFile(atPath: paths.log.path, contents: nil) }
        let log = try FileHandle(forWritingTo: paths.log)
        try log.seekToEnd()
        let server = Process(); server.executableURL = package.appendingPathComponent("bin/valkey-server")
        server.arguments = ["--dir", paths.data.path, "--bind", "127.0.0.1", "--port", "\(port)", "--save", "900", "1", "--appendonly", "yes", "--appendfilename", "appendonly.aof", "--dbfilename", "dump.rdb", "--daemonize", "no"]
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
        guard let identity, canonicalPath(identity.executable) == canonicalPath(package.appendingPathComponent("bin/valkey-server").path) else {
            if server.isRunning { server.terminate(); server.waitUntilExit() }
            let logText = (try? String(contentsOf: paths.log, encoding: .utf8)) ?? ""
            throw ValkeyServiceError.processFailure("Valkey process identity did not match after start. pid=\(pid) observed=\(String(describing: identity)) expected=\(package.appendingPathComponent("bin/valkey-server").path) log=\(logText)")
        }
        let evidence = ProcessEvidence(pid: pid, startedAt: identity.startedAt, executable: identity.executable, command: identity.command, dataDirectory: paths.data.path, port: port, cliPath: package.appendingPathComponent("bin/valkey-cli").path)
        do {
            try JSONEncoder().encode(evidence).write(to: paths.evidence, options: .atomic)
        } catch {
            if server.isRunning { server.terminate(); server.waitUntilExit() }
            throw ValkeyServiceError.processFailure("Could not publish Valkey process evidence; the directly launched child was stopped.")
        }
        ownedProcesses[id.name.value] = server
        let deadline = Date().addingTimeInterval(15)
        var lastStatus: ValkeyServiceStatus?
        while Date() < deadline {
            do { lastStatus = try statusLocked(id: id) }
            catch { throw ValkeyServiceError.processFailure("Valkey health observation failed: \(error); process evidence was retained.") }
            if lastStatus?.health == "healthy" { return }
            usleep(100_000)
        }
        throw ValkeyServiceError.processFailure("Valkey started but did not pass its exact data-directory and version health check (\(lastStatus?.health ?? "no status")): \(lastStatus?.queryOutput ?? "no query output"); process evidence was retained.")
    }

    public func stop(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { throw ValkeyServiceError.missingInstance }
        guard let evidence = readEvidence(id) else {
            guard portIsFree(record.endpoint.portNumbers.first) else { throw ValkeyServiceError.processIdentityMismatch }
            return
        }
        guard processExists(evidence.pid) else {
            try? manager.removeItem(at: instancePaths(id).evidence)
            ownedProcesses.removeValue(forKey: id.name.value)
            return
        }
        guard processMatches(evidence, record: record), try status(id: id).health == "healthy" else { throw ValkeyServiceError.processIdentityMismatch }
        guard kill(evidence.pid, SIGTERM) == 0 || errno == ESRCH else { throw ValkeyServiceError.processFailure("Valkey graceful shutdown signal failed; process evidence and data were retained.") }
        let deadline = Date().addingTimeInterval(shutdownTimeout)
        while Date() < deadline && processExists(evidence.pid) { usleep(50_000) }
        guard !processExists(evidence.pid) else { throw ValkeyServiceError.processFailure("Valkey did not stop before the deadline; process evidence and data were retained.") }
        ownedProcesses.removeValue(forKey: id.name.value)
        try? manager.removeItem(at: instancePaths(id).evidence)
    }

    public func remove(id: ServiceInstanceID) throws {
        lock.lock(); defer { lock.unlock() }
        guard let record = try repository.instance(id) else { throw ValkeyServiceError.missingInstance }
        let health = try status(id: id).health
        guard (health == "stopped" || health == "data-directory-invalid"),
              portIsFree(record.endpoint.portNumbers.first) else { throw ValkeyServiceError.runningOrClaimed }
        do { try repository.removeStoppedInstance(id) }
        catch { throw ValkeyServiceError.runningOrClaimed }
        _ = record
    }

    private struct ProcessEvidence: Codable {
        let pid: Int32
        let startedAt: String
        let executable: String
        let command: String
        let dataDirectory: String
        let port: Int
        let cliPath: String
    }
    private struct Paths {
        let root: URL; let data: URL; let runtime: URL; let log: URL; let evidence: URL
    }
    private func instancePaths(_ id: ServiceInstanceID) -> Paths {
        let root = layout.valkeyInstancesDirectoryURL.appendingPathComponent(id.name.value, isDirectory: true)
        let runtime = layout.rootURL.appendingPathComponent("runtime/valkey/\(id.name.value)", isDirectory: true)
        return Paths(root: root, data: root.appendingPathComponent("data", isDirectory: true), runtime: runtime, log: layout.logsDirectoryURL.appendingPathComponent("valkey/\(id.name.value).log"), evidence: runtime.appendingPathComponent("process.json"))
    }
    private func dataDirectoryIsReady(_ record: ServiceInstanceRecord, id: ServiceInstanceID) -> Bool {
        let data = instancePaths(id).data
        guard URL(fileURLWithPath: record.dataDirectory).standardizedFileURL.path == data.standardizedFileURL.path,
              let values = try? data.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return false }
        return true
    }
    private func hasSnapshotWithoutAppendOnlyManifest(_ id: ServiceInstanceID) -> Bool {
        let data = instancePaths(id).data
        guard manager.fileExists(atPath: data.appendingPathComponent("dump.rdb").path) else { return false }
        let appendOnlyDirectory = data.appendingPathComponent("appendonlydir", isDirectory: true)
        guard let values = try? appendOnlyDirectory.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]),
              values.isDirectory == true, values.isSymbolicLink != true else { return true }
        return !manager.fileExists(atPath: appendOnlyDirectory.appendingPathComponent("appendonly.aof.manifest").path)
    }
    private func validatedPackage() throws -> URL { try validatedPackage(for: Self.packageIdentifier) }

    private func validatedPackage(for identifier: String) throws -> URL {
        guard let version = Self.version(from: identifier) else { throw ValkeyServiceError.invalidPackage("unsupported Valkey package identity") }
        let root = packageSource.lastPathComponent == identifier ? packageSource : layout.valkeyPackagesDirectoryURL.appendingPathComponent(identifier, isDirectory: true)
        if isExecutable(root.appendingPathComponent("bin/valkey-server")), isExecutable(root.appendingPathComponent("bin/valkey-cli")) {
            guard root.lastPathComponent == identifier,
                  (try? root.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { throw ValkeyServiceError.invalidPackage("package root must be the exact \(identifier) directory") }
            let observed = try? run(root.appendingPathComponent("bin/valkey-server"), ["--version"], timeout: 3)
            let reportedTokens = (observed?.output ?? "").split(whereSeparator: \.isWhitespace)
            guard observed?.status == 0, reportedTokens.contains("v=\(version)") else { throw ValkeyServiceError.invalidPackage("unexpected Valkey executable version for \(identifier)") }
            return root
        }
        throw ValkeyServiceError.unsupportedPackage
    }

    private static func version(from identifier: String) -> String? {
        guard identifier.hasPrefix("valkey-"), identifier.count > "valkey-".count else { return nil }
        let version = String(identifier.dropFirst("valkey-".count))
        guard version.split(separator: ".").count == 3, version.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return version
    }

    private func isExecutable(_ url: URL) -> Bool { manager.isExecutableFile(atPath: url.path) }
    private func run(_ executable: URL, _ arguments: [String], timeout: TimeInterval) throws -> (status: Int32, output: String) {
        try manager.createDirectory(at: layout.cacheDirectoryURL.appendingPathComponent("valkey-command-logs", isDirectory: true), withIntermediateDirectories: true)
        let logURL = layout.cacheDirectoryURL.appendingPathComponent("valkey-command-logs", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let fd = open(logURL.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard fd >= 0 else { throw ValkeyServiceError.processFailure("Could not create a private command log.") }
        close(fd)
        defer { try? manager.removeItem(at: logURL) }
        var actions: posix_spawn_file_actions_t? = nil
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw ValkeyServiceError.processFailure("Could not initialize command output redirection.") }
        defer { posix_spawn_file_actions_destroy(&actions) }
        _ = posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, logURL.path, O_WRONLY | O_APPEND, 0o600)
        _ = posix_spawn_file_actions_adddup2(&actions, STDOUT_FILENO, STDERR_FILENO)
        var argv: [UnsafeMutablePointer<CChar>?] = ([executable.path] + arguments).map { strdup($0) }
        argv.append(nil)
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        let spawnResult = posix_spawn(&pid, executable.path, &actions, nil, &argv, environ)
        guard spawnResult == 0 else { throw ValkeyServiceError.processFailure("Could not launch command \(executable.path): \(spawnResult)") }
        let deadline = Date().addingTimeInterval(timeout)
        var waitStatus: Int32 = 0
        while true {
            let waited = waitpid(pid, &waitStatus, WNOHANG)
            if waited == pid { break }
            if waited < 0 {
                if errno == EINTR { continue }
                throw ValkeyServiceError.processFailure("Could not observe command exit: \(executable.path)")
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
                throw ValkeyServiceError.processFailure("Command timed out: \(executable.path)")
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
    private func processExists(_ pid: Int32) -> Bool {
        guard kill(pid, 0) == 0 || errno == EPERM else { return false }
        var status: Int32 = 0
        let waited = waitpid(pid, &status, WNOHANG)
        return waited != pid
    }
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
        guard let package = try? validatedPackage(for: record.packageIdentifier) else { return false }
        let executable = package.appendingPathComponent("bin/valkey-server").path
        return identity.startedAt == evidence.startedAt && identity.executable == evidence.executable
            && identity.executable == canonicalPath(executable)
    }
    private func canonicalPath(_ path: String) -> String {
        guard let resolved = realpath(path, nil) else { return URL(fileURLWithPath: path).standardizedFileURL.path }
        defer { free(resolved) }
        return String(cString: resolved)
    }
}
