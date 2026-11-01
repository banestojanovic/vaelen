import Foundation
import Darwin

private final class MeilisearchHealthProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var value: (Data, Int)?

    func set(data: Data?, statusCode: Int?) {
        lock.lock()
        value = data.flatMap { bytes in statusCode.map { (bytes, $0) } }
        lock.unlock()
    }

    func get() -> (Data, Int)? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

public struct MeilisearchManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let version: String
    public let platform: String
    public let architecture: String
    public let artifactFile: String
    public let artifactURL: URL
    public let artifactSHA256: String
    public let license: String

    public static let official1_56_0 = MeilisearchManifest(
        version: "1.56.0",
        platform: "macos",
        architecture: "arm64",
        artifactFile: "meilisearch-macos-apple-silicon",
        artifactURL: URL(string: "https://github.com/meilisearch/meilisearch/releases/download/v1.56.0/meilisearch-macos-apple-silicon")!,
        artifactSHA256: "8cf19d5d864fbd22c511c5ca420dd0403d70beb049a65a122861790f2d34f356",
        license: "MIT"
    )

    public init(schemaVersion: Int = 1, version: String, platform: String, architecture: String, artifactFile: String, artifactURL: URL, artifactSHA256: String, license: String) {
        self.schemaVersion = schemaVersion
        self.version = version
        self.platform = platform
        self.architecture = architecture
        self.artifactFile = artifactFile
        self.artifactURL = artifactURL
        self.artifactSHA256 = artifactSHA256
        self.license = license
    }
}

public struct MeilisearchPackage: Codable, Equatable, Sendable {
    public let version: String
    public let architecture: String
    public let packagePath: String
    public let executablePath: String
    public let source: String
    public let artifactSHA256: String
    public let license: String
    public let installedAt: Date
}

public enum MeilisearchState: String, Codable, Sendable { case notInstalled, installed, stopped, running, unhealthy, conflict }

public struct MeilisearchStatus: Codable, Equatable, Sendable {
    public let state: MeilisearchState
    public let health: String
    public let installedVersion: String?
    public let pid: Int32?
    public let port: Int
    public let endpoint: String
    public let dataDirectory: String
    public let executablePath: String

    public init(state: MeilisearchState, health: String, installedVersion: String?, pid: Int32?, port: Int, endpoint: String, dataDirectory: String, executablePath: String) {
        self.state = state
        self.health = health
        self.installedVersion = installedVersion
        self.pid = pid
        self.port = port
        self.endpoint = endpoint
        self.dataDirectory = dataDirectory
        self.executablePath = executablePath
    }
}

public enum MeilisearchModuleError: Error, Equatable, Sendable {
    case unsupportedVersion(String)
    case verificationFailed(String)
    case validationFailed(String)
    case packageMissing(String)
    case portConflict(Int)
    case processIdentityMismatch
    case processFailed(String)
    case unhealthy(String)
}

public protocol MeilisearchArtifactDownloader: Sendable { func download(_ source: URL, to destination: URL) throws }

public struct SystemMeilisearchArtifactDownloader: MeilisearchArtifactDownloader {
    public init() {}

    public func download(_ source: URL, to destination: URL) throws {
        if source.isFileURL {
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-fL", "--retry", "2", "-o", destination.path, source.absoluteString]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw MeilisearchModuleError.validationFailed("Meilisearch download failed.") }
    }
}

public final class MeilisearchModule: @unchecked Sendable {
    public static let defaultVersion = MeilisearchManifest.official1_56_0.version
    public static let port = VaelenNetworkPorts.meilisearchHTTP

    private let layout: VaelenFilesystemLayout
    private let manifest: MeilisearchManifest
    private let downloader: any MeilisearchArtifactDownloader
    private let port: Int
    private let manager = FileManager.default
    private let lock = NSLock()
    private var ownedChild: OwnedChildProcess?
    private var ownedPackage: MeilisearchPackage?

    public init(layout: VaelenFilesystemLayout = .init(), manifest: MeilisearchManifest = .official1_56_0, downloader: any MeilisearchArtifactDownloader = SystemMeilisearchArtifactDownloader(), port: Int = VaelenNetworkPorts.meilisearchHTTP) {
        self.layout = layout
        self.manifest = manifest
        self.downloader = downloader
        self.port = port
    }

    public func availableVersions() -> [String] { [manifest.version] }

    public func installedVersions() -> [MeilisearchPackage] {
        guard let entries = try? manager.contentsOfDirectory(at: layout.meilisearchPackagesDirectoryURL, includingPropertiesForKeys: nil) else { return [] }
        return entries.compactMap { url in
            guard let package = try? JSONDecoder().decode(MeilisearchPackage.self, from: Data(contentsOf: url.appendingPathComponent(".vaelen-package.json"))), isValid(package) else { return nil }
            return package
        }.sorted { $0.version < $1.version }
    }

    @discardableResult
    public func install(requestedVersion: String) throws -> MeilisearchPackage {
        lock.lock()
        defer { lock.unlock() }
        guard requestedVersion == manifest.version else { throw MeilisearchModuleError.unsupportedVersion(requestedVersion) }
        guard manifest.platform == "macos", manifest.architecture == "arm64", manifest.artifactSHA256.count == 64 else { throw MeilisearchModuleError.validationFailed("Invalid Meilisearch package manifest.") }
        if let existing = installedVersions().first(where: { $0.version == manifest.version }) { return existing }

        let operation = UUID().uuidString
        let staging = layout.stagingDirectoryURL.appendingPathComponent("meilisearch-\(manifest.version)-\(operation)", isDirectory: true)
        let download = layout.downloadsDirectoryURL.appendingPathComponent("meilisearch-\(manifest.version)-\(operation)", isDirectory: true)
        try makeDirectories([layout.downloadsDirectoryURL, layout.stagingDirectoryURL, layout.meilisearchPackagesDirectoryURL, staging, download])
        defer { try? manager.removeItem(at: staging); try? manager.removeItem(at: download) }

        let artifact = download.appendingPathComponent(manifest.artifactFile)
        try downloader.download(manifest.artifactURL, to: artifact)
        guard try sha256(artifact) == manifest.artifactSHA256.lowercased() else { throw MeilisearchModuleError.verificationFailed("Meilisearch SHA-256 did not match the official release checksum.") }
        try manager.copyItem(at: artifact, to: staging.appendingPathComponent("meilisearch"))
        let executable = staging.appendingPathComponent("meilisearch")
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: executable.path)
        try validateExecutable(executable)

        let final = layout.meilisearchPackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else { throw MeilisearchModuleError.validationFailed("Meilisearch package directory already exists.") }
        try manager.moveItem(at: staging, to: final)
        let package = MeilisearchPackage(version: manifest.version, architecture: manifest.architecture, packagePath: final.path, executablePath: final.appendingPathComponent("meilisearch").path, source: manifest.artifactURL.absoluteString, artifactSHA256: manifest.artifactSHA256.lowercased(), license: manifest.license, installedAt: Date())
        try atomicWrite(package, to: final.appendingPathComponent(".vaelen-package.json"))
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: final.appendingPathComponent(".vaelen-package.json").path)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: final.path)
        return package
    }

    @discardableResult
    public func remove(requestedVersion: String) throws -> [MeilisearchPackage] {
        lock.lock()
        defer { lock.unlock() }
        guard let package = installedVersions().first(where: { $0.version == requestedVersion }), package.packagePath == layout.meilisearchPackagesDirectoryURL.appendingPathComponent(requestedVersion, isDirectory: true).standardizedFileURL.path else {
            throw MeilisearchModuleError.packageMissing(requestedVersion)
        }
        let current = status()
        guard current.state == .installed || current.state == .stopped, current.pid == nil, ownedChild == nil else { throw MeilisearchModuleError.processIdentityMismatch }
        let root = URL(fileURLWithPath: package.packagePath, isDirectory: true)
        guard root.standardizedFileURL.deletingLastPathComponent() == layout.meilisearchPackagesDirectoryURL.standardizedFileURL,
              (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw MeilisearchModuleError.validationFailed("Meilisearch package ownership could not be verified; no files were removed.") }
        let urls = [root] + ((manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])?.allObjects as? [URL]) ?? [])
        for url in urls where (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true {
            throw MeilisearchModuleError.validationFailed("Meilisearch package contains an unexpected symbolic link; no files were removed.")
        }
        for url in urls.reversed() { try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        try manager.removeItem(at: root)
        return installedVersions()
    }

    public func status() -> MeilisearchStatus {
        let package = installedVersions().first(where: { $0.version == manifest.version })
        let paths = instancePaths()
        guard let child = ownedChild else {
            guard let package else { return makeStatus(state: .notInstalled, health: "not-installed", package: nil, pid: nil, paths: paths) }
            guard isPortAvailable(port) else { return makeStatus(state: .conflict, health: "port-conflict-\(port)", package: package, pid: nil, paths: paths) }
            let state: MeilisearchState = manager.fileExists(atPath: paths.data.path) ? .stopped : .installed
            return makeStatus(state: state, health: state == .installed ? "installed" : "stopped", package: package, pid: nil, paths: paths)
        }
        guard child.isRunningAndReapedIfExited() else {
            ownedChild = nil
            ownedPackage = nil
            let listenerReleased = isPortAvailable(port)
            let stoppedState: MeilisearchState = package == nil ? .notInstalled : manager.fileExists(atPath: paths.data.path) ? .stopped : .installed
            return makeStatus(state: listenerReleased ? stoppedState : .unhealthy, health: listenerReleased ? (stoppedState == .installed ? "installed" : "stopped") : "listener-release-incomplete", package: package, pid: nil, paths: paths)
        }
        guard let executable = child.executablePath, let ownedPackage,
              canonicalPath(executable) == canonicalPath(ownedPackage.executablePath), child.arguments == arguments(paths) else {
            return makeStatus(state: .unhealthy, health: "identity-unverified", package: package, pid: child.processIdentifier, paths: paths)
        }
        return healthReady() ? makeStatus(state: .running, health: "healthy", package: package, pid: child.processIdentifier, paths: paths) : makeStatus(state: .unhealthy, health: "not-ready", package: package, pid: child.processIdentifier, paths: paths)
    }

    public func start() throws -> MeilisearchStatus {
        guard let package = installedVersions().first(where: { $0.version == manifest.version }) else { throw MeilisearchModuleError.packageMissing(manifest.version) }
        let current = status()
        if current.state == .running { return current }
        if current.state == .unhealthy, current.pid != nil { throw MeilisearchModuleError.processIdentityMismatch }
        guard isPortAvailable(port) else { throw MeilisearchModuleError.portConflict(port) }

        let paths = instancePaths()
        try makeDirectories([paths.instance, paths.data, layout.meilisearchLogsDirectoryURL])
        if !manager.fileExists(atPath: paths.log.path) { manager.createFile(atPath: paths.log.path, contents: nil) }
        let args = arguments(paths)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: package.executablePath)
        process.arguments = args
        process.currentDirectoryURL = paths.instance
        var environment = ProcessInfo.processInfo.environment
        environment["MEILI_ENV"] = "development"
        environment["MEILI_HTTP_ADDR"] = "127.0.0.1:\(port)"
        environment["MEILI_DB_PATH"] = paths.data.path
        environment["MEILI_NO_ANALYTICS"] = "true"
        process.environment = environment
        let logHandle = try FileHandle(forWritingTo: paths.log)
        try logHandle.seekToEnd()
        process.standardOutput = logHandle
        process.standardError = logHandle
        try process.run()
        let child = OwnedChildProcess(process: process, label: "Meilisearch")
        ownedChild = child
        ownedPackage = package
        for _ in 0..<100 {
            let observed = status()
            if observed.state == .running { return observed }
            if !child.isRunningAndReapedIfExited() {
                ownedChild = nil
                ownedPackage = nil
                throw MeilisearchModuleError.processFailed(logText(paths.log))
            }
            usleep(50_000)
        }
        throw MeilisearchModuleError.unhealthy("Meilisearch did not become healthy before the startup timeout; its owned process remains available for a safe stop.")
    }

    public func stop() throws -> MeilisearchStatus {
        guard let child = ownedChild else { return status() }
        let observed = status()
        guard observed.pid == child.processIdentifier, let executable = child.executablePath, let package = ownedPackage,
              canonicalPath(executable) == canonicalPath(package.executablePath), child.arguments == arguments(instancePaths()) else { throw MeilisearchModuleError.processIdentityMismatch }
        guard child.terminateAndWait(timeout: 3) else { throw MeilisearchModuleError.unhealthy("Owned Meilisearch process did not exit after graceful termination; ownership was retained for retry.") }
        guard isPortAvailable(port) else { throw MeilisearchModuleError.unhealthy("Meilisearch exited, but its loopback listener release could not be confirmed.") }
        ownedChild = nil
        ownedPackage = nil
        let result = status()
        guard result.state == .stopped || result.state == .installed || result.state == .notInstalled else { throw MeilisearchModuleError.unhealthy("Meilisearch stopped, but provider status is \(result.health).") }
        return result
    }

    private struct InstancePaths {
        let instance: URL
        let data: URL
        let log: URL
    }

    private func instancePaths() -> InstancePaths {
        let instance = layout.meilisearchInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        return .init(instance: instance, data: instance.appendingPathComponent("data", isDirectory: true), log: layout.meilisearchLogsDirectoryURL.appendingPathComponent("default.log"))
    }

    private func arguments(_ paths: InstancePaths) -> [String] { ["--http-addr", "127.0.0.1:\(port)", "--db-path", paths.data.path] }

    private func makeStatus(state: MeilisearchState, health: String, package: MeilisearchPackage?, pid: Int32?, paths: InstancePaths) -> MeilisearchStatus {
        MeilisearchStatus(state: state, health: health, installedVersion: package?.version, pid: pid, port: port, endpoint: "http://127.0.0.1:\(port)", dataDirectory: paths.data.path, executablePath: package?.executablePath ?? "")
    }

    private func isValid(_ package: MeilisearchPackage) -> Bool {
        package.version == manifest.version && package.architecture == "arm64" && package.artifactSHA256 == manifest.artifactSHA256.lowercased() && manager.isExecutableFile(atPath: package.executablePath) && package.packagePath == layout.meilisearchPackagesDirectoryURL.appendingPathComponent(package.version).standardizedFileURL.path && canonicalPath(package.executablePath) == canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("meilisearch").path)
    }

    private func validateExecutable(_ executable: URL) throws {
        guard manager.isExecutableFile(atPath: executable.path) else { throw MeilisearchModuleError.validationFailed("Meilisearch release is not an executable file.") }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--version"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let version = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0, version.contains(manifest.version) else { throw MeilisearchModuleError.validationFailed("Meilisearch executable did not report version \(manifest.version).") }
    }

    private func healthReady() -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 0.4
        configuration.timeoutIntervalForResource = 0.8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let semaphore = DispatchSemaphore(value: 0)
        let probe = MeilisearchHealthProbe()
        session.dataTask(with: url) { receivedData, receivedResponse, _ in
            probe.set(data: receivedData, statusCode: (receivedResponse as? HTTPURLResponse)?.statusCode)
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + .seconds(1)) == .success,
              let (data, statusCode) = probe.get(),
              (200..<300).contains(statusCode),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return false }
        return result["status"] == "available"
    }

    private func isPortAvailable(_ port: Int) -> Bool {
        let probe = socket(AF_INET, SOCK_STREAM, 0)
        guard probe >= 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let connected = withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(probe, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        close(probe)
        if connected == 0 { return false }
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        let result = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        return result == 0
    }

    private func canonicalPath(_ value: String) -> String { URL(fileURLWithPath: value).standardizedFileURL.resolvingSymlinksInPath().path }

    private func makeDirectories(_ urls: [URL]) throws {
        for url in urls { try manager.createDirectory(at: url, withIntermediateDirectories: true); try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
    }

    private func atomicWrite<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
    }

    private func sha256(_ url: URL) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.arguments = ["-a", "256", url.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let value = String(data: data, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first else { throw MeilisearchModuleError.validationFailed("Could not verify the Meilisearch artifact checksum.") }
        return String(value)
    }

    private func logText(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)).map { String($0.suffix(4000)) } ?? "Meilisearch exited during startup." }
}
