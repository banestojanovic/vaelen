import Foundation
import Darwin

private final class TypesenseHealthProbe: @unchecked Sendable {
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

public struct TypesenseManifest: Codable, Equatable, Sendable {
    public let schemaVersion: Int
    public let version: String
    public let platform: String
    public let architecture: String
    public let artifactFile: String
    public let artifactURL: URL
    public let artifactSHA256: String
    public let license: String

    public static let official30_2 = TypesenseManifest(
        version: "30.2",
        platform: "macos",
        architecture: "arm64",
        artifactFile: "typesense-server-30.2-darwin-arm64.tar.gz",
        artifactURL: URL(string: "https://dl.typesense.org/releases/30.2/typesense-server-30.2-darwin-arm64.tar.gz")!,
        artifactSHA256: "7d8d6d0c33930ad20ea23dd184250547b16615944be891b2078e8a075152fa7e",
        license: "GPL-3.0"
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

public struct TypesensePackage: Codable, Equatable, Sendable {
    public let version: String
    public let architecture: String
    public let packagePath: String
    public let executablePath: String
    public let source: String
    public let artifactSHA256: String
    public let license: String
    public let installedAt: Date
}

public enum TypesenseState: String, Codable, Sendable { case notInstalled, installed, stopped, running, unhealthy, conflict }

public struct TypesenseStatus: Codable, Equatable, Sendable {
    public let state: TypesenseState
    public let health: String
    public let installedVersion: String?
    public let pid: Int32?
    public let port: Int
    public let endpoint: String
    public let dataDirectory: String
    public let executablePath: String
    public let apiKey: String

    public init(state: TypesenseState, health: String, installedVersion: String?, pid: Int32?, port: Int, endpoint: String, dataDirectory: String, executablePath: String, apiKey: String) {
        self.state = state
        self.health = health
        self.installedVersion = installedVersion
        self.pid = pid
        self.port = port
        self.endpoint = endpoint
        self.dataDirectory = dataDirectory
        self.executablePath = executablePath
        self.apiKey = apiKey
    }
}

public enum TypesenseModuleError: Error, Equatable, Sendable {
    case unsupportedVersion(String)
    case verificationFailed(String)
    case validationFailed(String)
    case packageMissing(String)
    case portConflict(Int)
    case processIdentityMismatch
    case processFailed(String)
    case unhealthy(String)
}

public protocol TypesenseArtifactDownloader: Sendable { func download(_ source: URL, to destination: URL) throws }

public struct SystemTypesenseArtifactDownloader: TypesenseArtifactDownloader {
    public init() {}

    public func download(_ source: URL, to destination: URL) throws {
        if source.isFileURL {
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-fL", "--connect-timeout", "15", "--max-time", "300", "--retry", "2", "--retry-max-time", "330", "-o", destination.path, source.absoluteString]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw TypesenseModuleError.validationFailed("Typesense download failed.") }
    }
}

public final class TypesenseModule: @unchecked Sendable {
    public static let defaultVersion = TypesenseManifest.official30_2.version
    public static let port = VaelenNetworkPorts.typesenseHTTP

    private let layout: VaelenFilesystemLayout
    private let manifest: TypesenseManifest
    private let downloader: any TypesenseArtifactDownloader
    private let port: Int
    private let peeringPort: Int
    private let manager = FileManager.default
    private let lock = NSLock()
    private var ownedChild: OwnedChildProcess?
    private var ownedPackage: TypesensePackage?

    public init(layout: VaelenFilesystemLayout = .init(), manifest: TypesenseManifest = .official30_2, downloader: any TypesenseArtifactDownloader = SystemTypesenseArtifactDownloader(), port: Int = VaelenNetworkPorts.typesenseHTTP, peeringPort: Int = VaelenNetworkPorts.typesensePeering) {
        self.layout = layout
        self.manifest = manifest
        self.downloader = downloader
        self.port = port
        self.peeringPort = peeringPort
    }

    public func availableVersions() -> [String] { [manifest.version] }

    public func installedVersions() -> [TypesensePackage] {
        guard let entries = try? manager.contentsOfDirectory(at: layout.typesensePackagesDirectoryURL, includingPropertiesForKeys: nil) else { return [] }
        return entries.compactMap { url in
            guard let package = try? JSONDecoder().decode(TypesensePackage.self, from: Data(contentsOf: url.appendingPathComponent(".vaelen-package.json"))), isValid(package) else { return nil }
            return package
        }.sorted { $0.version < $1.version }
    }

    @discardableResult
    public func install(requestedVersion: String) throws -> TypesensePackage {
        lock.lock()
        defer { lock.unlock() }
        guard requestedVersion == manifest.version else { throw TypesenseModuleError.unsupportedVersion(requestedVersion) }
        guard manifest.platform == "macos", manifest.architecture == "arm64", manifest.artifactSHA256.count == 64 else { throw TypesenseModuleError.validationFailed("Invalid Typesense package manifest.") }
        if let existing = installedVersions().first(where: { $0.version == manifest.version }) { return existing }
        _ = try ensureAPIKey()

        let operation = UUID().uuidString
        let staging = layout.stagingDirectoryURL.appendingPathComponent("typesense-\(manifest.version)-\(operation)", isDirectory: true)
        let download = layout.downloadsDirectoryURL.appendingPathComponent("typesense-\(manifest.version)-\(operation)", isDirectory: true)
        try makeDirectories([layout.downloadsDirectoryURL, layout.stagingDirectoryURL, layout.typesensePackagesDirectoryURL, staging, download])
        defer { try? manager.removeItem(at: staging); try? manager.removeItem(at: download) }

        let artifact = download.appendingPathComponent(manifest.artifactFile)
        try downloader.download(manifest.artifactURL, to: artifact)
        guard try sha256(artifact) == manifest.artifactSHA256.lowercased() else { throw TypesenseModuleError.verificationFailed("Typesense SHA-256 did not match the official release checksum.") }
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = ["-xzf", artifact.path, "-C", staging.path]
        extract.standardError = FileHandle.nullDevice
        try extract.run()
        extract.waitUntilExit()
        guard extract.terminationStatus == 0 else { throw TypesenseModuleError.validationFailed("Could not extract the verified Typesense release.") }
        let executable = staging.appendingPathComponent("typesense-server")
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: executable.path)
        try validateExecutable(executable)

        let final = layout.typesensePackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else { throw TypesenseModuleError.validationFailed("Typesense package directory already exists.") }
        let package = TypesensePackage(version: manifest.version, architecture: manifest.architecture, packagePath: final.path, executablePath: final.appendingPathComponent("typesense-server").path, source: manifest.artifactURL.absoluteString, artifactSHA256: manifest.artifactSHA256.lowercased(), license: manifest.license, installedAt: Date())
        let metadata = staging.appendingPathComponent(".vaelen-package.json")
        try atomicWrite(package, to: metadata)
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: metadata.path)
        try manager.moveItem(at: staging, to: final)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: final.path)
        return package
    }

    @discardableResult
    public func remove(requestedVersion: String) throws -> [TypesensePackage] {
        lock.lock()
        defer { lock.unlock() }
        guard let package = installedVersions().first(where: { $0.version == requestedVersion }), package.packagePath == layout.typesensePackagesDirectoryURL.appendingPathComponent(requestedVersion, isDirectory: true).standardizedFileURL.path else {
            throw TypesenseModuleError.packageMissing(requestedVersion)
        }
        let current = status()
        guard current.state == .installed || current.state == .stopped, current.pid == nil, ownedChild == nil else { throw TypesenseModuleError.processIdentityMismatch }
        let root = URL(fileURLWithPath: package.packagePath, isDirectory: true)
        guard root.standardizedFileURL.deletingLastPathComponent() == layout.typesensePackagesDirectoryURL.standardizedFileURL,
              (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw TypesenseModuleError.validationFailed("Typesense package ownership could not be verified; no files were removed.") }
        let urls = [root] + ((manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])?.allObjects as? [URL]) ?? [])
        for url in urls where (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true {
            throw TypesenseModuleError.validationFailed("Typesense package contains an unexpected symbolic link; no files were removed.")
        }
        for url in urls.reversed() { try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        try manager.removeItem(at: root)
        return installedVersions()
    }

    public func status() -> TypesenseStatus {
        let package = installedVersions().first(where: { $0.version == manifest.version })
        let paths = instancePaths()
        guard let child = ownedChild else {
            guard let package else { return makeStatus(state: .notInstalled, health: "not-installed", package: nil, pid: nil, paths: paths) }
            if let conflict = unavailablePort { return makeStatus(state: .conflict, health: "port-conflict-\(conflict)", package: package, pid: nil, paths: paths) }
            let state: TypesenseState = manager.fileExists(atPath: paths.data.path) ? .stopped : .installed
            return makeStatus(state: state, health: state == .installed ? "installed" : "stopped", package: package, pid: nil, paths: paths)
        }
        guard child.isRunningAndReapedIfExited() else {
            ownedChild = nil
            ownedPackage = nil
            let listenerReleased = unavailablePort == nil
            let stoppedState: TypesenseState = package == nil ? .notInstalled : manager.fileExists(atPath: paths.data.path) ? .stopped : .installed
            return makeStatus(state: listenerReleased ? stoppedState : .unhealthy, health: listenerReleased ? (stoppedState == .installed ? "installed" : "stopped") : "listener-release-incomplete", package: package, pid: nil, paths: paths)
        }
        guard let executable = child.executablePath, let ownedPackage,
              canonicalPath(executable) == canonicalPath(ownedPackage.executablePath), child.arguments == arguments(paths) else {
            return makeStatus(state: .unhealthy, health: "identity-unverified", package: package, pid: child.processIdentifier, paths: paths)
        }
        return healthReady() ? makeStatus(state: .running, health: "healthy", package: package, pid: child.processIdentifier, paths: paths) : makeStatus(state: .unhealthy, health: "not-ready", package: package, pid: child.processIdentifier, paths: paths)
    }

    public func start() throws -> TypesenseStatus {
        guard let package = installedVersions().first(where: { $0.version == manifest.version }) else { throw TypesenseModuleError.packageMissing(manifest.version) }
        let current = status()
        if current.state == .running { return current }
        if current.state == .unhealthy, current.pid != nil { throw TypesenseModuleError.processIdentityMismatch }
        if let conflict = unavailablePort { throw TypesenseModuleError.portConflict(conflict) }

        let paths = instancePaths()
        try makeDirectories([paths.instance, paths.data, layout.typesenseLogsDirectoryURL])
        if !manager.fileExists(atPath: paths.log.path) { manager.createFile(atPath: paths.log.path, contents: nil) }
        let key = try ensureAPIKey()
        let config = paths.instance.appendingPathComponent("typesense.ini")
        let configuration = "[server]\napi-address = 127.0.0.1\napi-port = \(port)\npeering-address = 127.0.0.1\npeering-port = \(peeringPort)\napi-key = \(key)\ndata-dir = \(paths.data.path)\nlog-dir = \(layout.typesenseLogsDirectoryURL.path)\nenable-cors = true\n"
        try Data(configuration.utf8).write(to: config, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        let args = arguments(paths)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: package.executablePath)
        process.arguments = args
        process.currentDirectoryURL = paths.instance
        process.environment = ProcessInfo.processInfo.environment
        let logHandle = try FileHandle(forWritingTo: paths.log)
        try logHandle.seekToEnd()
        process.standardOutput = logHandle
        process.standardError = logHandle
        try process.run()
        let child = OwnedChildProcess(process: process, label: "Typesense")
        ownedChild = child
        ownedPackage = package
        for _ in 0..<100 {
            let observed = status()
            if observed.state == .running { return observed }
            if !child.isRunningAndReapedIfExited() {
                ownedChild = nil
                ownedPackage = nil
                throw TypesenseModuleError.processFailed(logText(paths.log))
            }
            usleep(50_000)
        }
        throw TypesenseModuleError.unhealthy("Typesense did not become healthy before the startup timeout; its owned process remains available for a safe stop.")
    }

    public func stop() throws -> TypesenseStatus {
        guard let child = ownedChild else { return status() }
        let observed = status()
        guard observed.pid == child.processIdentifier, let executable = child.executablePath, let package = ownedPackage,
              canonicalPath(executable) == canonicalPath(package.executablePath), child.arguments == arguments(instancePaths()) else { throw TypesenseModuleError.processIdentityMismatch }
        guard child.terminateAndWait(timeout: 3) else { throw TypesenseModuleError.unhealthy("Owned Typesense process did not exit after graceful termination; ownership was retained for retry.") }
        guard unavailablePort == nil else { throw TypesenseModuleError.unhealthy("Typesense exited, but its loopback listeners could not be confirmed released.") }
        ownedChild = nil
        ownedPackage = nil
        let result = status()
        guard result.state == .stopped || result.state == .installed || result.state == .notInstalled else { throw TypesenseModuleError.unhealthy("Typesense stopped, but provider status is \(result.health).") }
        return result
    }

    private struct InstancePaths {
        let instance: URL
        let data: URL
        let log: URL
    }

    private func instancePaths() -> InstancePaths {
        let instance = layout.typesenseInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        return .init(instance: instance, data: instance.appendingPathComponent("data", isDirectory: true), log: layout.typesenseLogsDirectoryURL.appendingPathComponent("default.log"))
    }

    private func apiKey() -> String? {
        let url = layout.typesenseInstancesDirectoryURL.appendingPathComponent("admin-api-key")
        guard let data = try? Data(contentsOf: url), let value = String(data: data, encoding: .utf8), !value.isEmpty else { return nil }
        return value
    }

    private func ensureAPIKey() throws -> String {
        let url = layout.typesenseInstancesDirectoryURL.appendingPathComponent("admin-api-key")
        if manager.fileExists(atPath: url.path) {
            guard let value = apiKey() else { throw TypesenseModuleError.validationFailed("The saved Typesense API key could not be read; it was preserved.") }
            return value
        }
        let value = (0..<4).map { _ in UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }.joined()
        try manager.createDirectory(at: layout.typesenseInstancesDirectoryURL, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: layout.typesenseInstancesDirectoryURL.path)
        let descriptor = url.path.withCString { open($0, O_WRONLY | O_CREAT | O_EXCL, mode_t(0o600)) }
        if descriptor < 0 {
            if errno == EEXIST, let existing = apiKey() { return existing }
            throw TypesenseModuleError.validationFailed("The Typesense API key could not be saved securely.")
        }
        let bytes = Data(value.utf8)
        let written = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        let closeResult = close(descriptor)
        guard written == bytes.count, closeResult == 0 else {
            _ = url.path.withCString { unlink($0) }
            throw TypesenseModuleError.validationFailed("The Typesense API key could not be saved completely.")
        }
        return value
    }

    private func arguments(_ paths: InstancePaths) -> [String] { ["--config=\(paths.instance.appendingPathComponent("typesense.ini").path)"] }

    private func makeStatus(state: TypesenseState, health: String, package: TypesensePackage?, pid: Int32?, paths: InstancePaths) -> TypesenseStatus {
        TypesenseStatus(state: state, health: health, installedVersion: package?.version, pid: pid, port: port, endpoint: "http://127.0.0.1:\(port)", dataDirectory: paths.data.path, executablePath: package?.executablePath ?? "", apiKey: package == nil ? "" : apiKey() ?? "")
    }

    private func isValid(_ package: TypesensePackage) -> Bool {
        package.version == manifest.version && package.architecture == "arm64" && package.artifactSHA256 == manifest.artifactSHA256.lowercased() && manager.isExecutableFile(atPath: package.executablePath) && package.packagePath == layout.typesensePackagesDirectoryURL.appendingPathComponent(package.version).standardizedFileURL.path && canonicalPath(package.executablePath) == canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("typesense-server").path)
    }

    private func validateExecutable(_ executable: URL) throws {
        guard manager.isExecutableFile(atPath: executable.path) else { throw TypesenseModuleError.validationFailed("Typesense release is not an executable file.") }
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
        guard version.split(whereSeparator: \.isNewline).first == "Typesense \(manifest.version)" else { throw TypesenseModuleError.validationFailed("Typesense executable did not report version \(manifest.version).") }
    }

    private func healthReady() -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 0.4
        configuration.timeoutIntervalForResource = 0.8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let semaphore = DispatchSemaphore(value: 0)
        let probe = TypesenseHealthProbe()
        session.dataTask(with: url) { receivedData, receivedResponse, _ in
            probe.set(data: receivedData, statusCode: (receivedResponse as? HTTPURLResponse)?.statusCode)
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + .seconds(1)) == .success,
              let (data, statusCode) = probe.get(),
              (200..<300).contains(statusCode),
              let result = try? JSONSerialization.jsonObject(with: data) as? [String: Bool] else { return false }
        return result["ok"] == true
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

    private var unavailablePort: Int? {
        [port, peeringPort].first(where: { !isPortAvailable($0) })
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
        guard process.terminationStatus == 0, let value = String(data: data, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first else { throw TypesenseModuleError.validationFailed("Could not verify the Typesense artifact checksum.") }
        return String(value)
    }

    private func logText(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)).map { String($0.suffix(4000)) } ?? "Typesense exited during startup." }
}
