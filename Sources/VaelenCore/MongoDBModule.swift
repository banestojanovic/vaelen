import Foundation
import CryptoKit
import Darwin

public struct MongoDBManifest: Codable, Equatable, Sendable {
    public let version: String
    public let architecture: String
    public let artifactFile: String
    public let artifactURL: URL
    public let artifactSHA256: String
    public let license: String

    public static let official8_0_34 = MongoDBManifest(
        version: "8.0.34",
        architecture: "arm64",
        artifactFile: "mongodb-macos-arm64-8.0.34.tgz",
        artifactURL: URL(string: "https://fastdl.mongodb.org/osx/mongodb-macos-arm64-8.0.34.tgz")!,
        artifactSHA256: "3255cbf2e70cc5de04220046e006067d20068656d1bfa674828768a51d20d5a6",
        license: "SSPL-1.0"
    )
}

public struct MongoDBPackage: Codable, Equatable, Sendable {
    public let version: String
    public let architecture: String
    public let packagePath: String
    public let executablePath: String
    public let source: String
    public let artifactSHA256: String
    public let license: String
    public let installedAt: Date
}

public enum MongoDBState: String, Codable, Sendable { case notInstalled, installed, stopped, running, unhealthy, conflict }

public struct MongoDBStatus: Codable, Equatable, Sendable {
    public let state: MongoDBState
    public let health: String
    public let installedVersion: String?
    public let pid: Int32?
    public let port: Int
    public let endpoint: String
    public let dataDirectory: String
    public let executablePath: String

    public init(state: MongoDBState, health: String, installedVersion: String?, pid: Int32?, port: Int, endpoint: String, dataDirectory: String, executablePath: String) {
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

public enum MongoDBModuleError: Error, Equatable, Sendable {
    case unsupportedVersion(String)
    case verificationFailed
    case validationFailed(String)
    case packageMissing(String)
    case portConflict(Int)
    case processIdentityMismatch
    case processFailed(String)
    case unhealthy(String)
}

public protocol MongoDBArtifactDownloader: Sendable { func download(_ source: URL, to destination: URL) throws }

public struct SystemMongoDBArtifactDownloader: MongoDBArtifactDownloader {
    public init() {}

    public func download(_ source: URL, to destination: URL) throws {
        if source.isFileURL {
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-fL", "--connect-timeout", "15", "--max-time", "600", "--retry", "2", "--retry-max-time", "660", "-o", destination.path, source.absoluteString]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw MongoDBModuleError.validationFailed("MongoDB download failed.") }
    }
}

public final class MongoDBModule: @unchecked Sendable {
    public static let manifest = MongoDBManifest.official8_0_34
    public static let defaultVersion = manifest.version
    public static let port = VaelenNetworkPorts.mongoDB

    private let layout: VaelenFilesystemLayout
    private let manifest: MongoDBManifest
    private let downloader: any MongoDBArtifactDownloader
    private let port: Int
    private let manager = FileManager.default
    private let lock = NSLock()
    private var ownedChild: OwnedChildProcess?
    private var ownedPackage: MongoDBPackage?

    public init(layout: VaelenFilesystemLayout = .init(), manifest: MongoDBManifest = .official8_0_34, downloader: any MongoDBArtifactDownloader = SystemMongoDBArtifactDownloader(), port: Int = VaelenNetworkPorts.mongoDB) {
        self.layout = layout
        self.manifest = manifest
        self.downloader = downloader
        self.port = port
    }

    public func availableVersions() -> [String] { [manifest.version] }

    public func installedVersions() -> [MongoDBPackage] {
        guard let entries = try? manager.contentsOfDirectory(at: layout.mongoDBPackagesDirectoryURL, includingPropertiesForKeys: nil) else { return [] }
        return entries.compactMap { url in
            guard let data = try? Data(contentsOf: url.appendingPathComponent(".vaelen-package.json")),
                  let package = try? JSONDecoder().decode(MongoDBPackage.self, from: data), isValid(package) else { return nil }
            return package
        }.sorted { $0.version < $1.version }
    }

    @discardableResult
    public func install(requestedVersion: String) throws -> MongoDBPackage {
        lock.lock()
        defer { lock.unlock() }
        guard requestedVersion == manifest.version else { throw MongoDBModuleError.unsupportedVersion(requestedVersion) }
        guard manifest.architecture == "arm64", manifest.artifactSHA256.count == 64 else { throw MongoDBModuleError.validationFailed("Invalid MongoDB package manifest.") }
        if let existing = installedVersions().first(where: { $0.version == requestedVersion }) { return existing }

        let operation = UUID().uuidString
        let staging = layout.stagingDirectoryURL.appendingPathComponent("mongodb-\(manifest.version)-\(operation)", isDirectory: true)
        let download = layout.downloadsDirectoryURL.appendingPathComponent("mongodb-\(manifest.version)-\(operation)", isDirectory: true)
        try makeDirectories([layout.downloadsDirectoryURL, layout.stagingDirectoryURL, layout.mongoDBPackagesDirectoryURL, staging, download])
        defer { try? manager.removeItem(at: staging); try? manager.removeItem(at: download) }

        let artifact = download.appendingPathComponent(manifest.artifactFile)
        try downloader.download(manifest.artifactURL, to: artifact)
        guard try sha256(artifact) == manifest.artifactSHA256.lowercased() else { throw MongoDBModuleError.verificationFailed }
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = ["-xzf", artifact.path, "--strip-components=1", "-C", staging.path]
        extract.standardError = FileHandle.nullDevice
        try extract.run()
        extract.waitUntilExit()
        guard extract.terminationStatus == 0 else { throw MongoDBModuleError.validationFailed("Could not extract the verified MongoDB release.") }
        let executable = staging.appendingPathComponent("bin/mongod")
        try validateExecutable(executable)

        let final = layout.mongoDBPackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else { throw MongoDBModuleError.validationFailed("MongoDB package directory already exists.") }
        let package = MongoDBPackage(version: manifest.version, architecture: manifest.architecture, packagePath: final.path, executablePath: final.appendingPathComponent("bin/mongod").path, source: manifest.artifactURL.absoluteString, artifactSHA256: manifest.artifactSHA256.lowercased(), license: manifest.license, installedAt: Date())
        try atomicWrite(package, to: staging.appendingPathComponent(".vaelen-package.json"))
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: staging.appendingPathComponent(".vaelen-package.json").path)
        try manager.moveItem(at: staging, to: final)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: final.path)
        return package
    }

    @discardableResult
    public func remove(requestedVersion: String) throws -> [MongoDBPackage] {
        lock.lock()
        defer { lock.unlock() }
        guard let package = installedVersions().first(where: { $0.version == requestedVersion }),
              package.packagePath == layout.mongoDBPackagesDirectoryURL.appendingPathComponent(requestedVersion).standardizedFileURL.path else {
            throw MongoDBModuleError.packageMissing(requestedVersion)
        }
        let current = status()
        guard current.state == .installed || current.state == .stopped, current.pid == nil, ownedChild == nil else { throw MongoDBModuleError.processIdentityMismatch }
        let root = URL(fileURLWithPath: package.packagePath, isDirectory: true)
        guard root.standardizedFileURL.deletingLastPathComponent() == layout.mongoDBPackagesDirectoryURL.standardizedFileURL,
              (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw MongoDBModuleError.validationFailed("MongoDB package ownership could not be verified; no files were removed.")
        }
        let urls = [root] + ((manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])?.allObjects as? [URL]) ?? [])
        for url in urls where (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true {
            throw MongoDBModuleError.validationFailed("MongoDB package contains an unexpected symbolic link; no files were removed.")
        }
        for url in urls.reversed() { try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        try manager.removeItem(at: root)
        return installedVersions()
    }

    public func status() -> MongoDBStatus {
        let package = installedVersions().first(where: { $0.version == manifest.version })
        let paths = instancePaths()
        guard let child = ownedChild else {
            guard let package else { return makeStatus(state: .notInstalled, health: "not-installed", package: nil, pid: nil, paths: paths) }
            if !isPortAvailable(port) { return makeStatus(state: .conflict, health: "port-conflict", package: package, pid: nil, paths: paths) }
            let state: MongoDBState = manager.fileExists(atPath: paths.data.path) ? .stopped : .installed
            return makeStatus(state: state, health: state == .installed ? "installed" : "stopped", package: package, pid: nil, paths: paths)
        }
        guard child.isRunningAndReapedIfExited() else {
            ownedChild = nil
            ownedPackage = nil
            let listenerReleased = isPortAvailable(port)
            let stoppedState: MongoDBState = package == nil ? .notInstalled : manager.fileExists(atPath: paths.data.path) ? .stopped : .installed
            return makeStatus(state: listenerReleased ? stoppedState : .unhealthy, health: listenerReleased ? (stoppedState == .installed ? "installed" : "stopped") : "listener-release-incomplete", package: package, pid: nil, paths: paths)
        }
        guard let executable = child.executablePath, let ownedPackage,
              canonicalPath(executable) == canonicalPath(ownedPackage.executablePath), child.arguments == arguments(paths) else {
            return makeStatus(state: .unhealthy, health: "identity-unverified", package: package, pid: child.processIdentifier, paths: paths)
        }
        return isReady() ? makeStatus(state: .running, health: "healthy", package: package, pid: child.processIdentifier, paths: paths) : makeStatus(state: .unhealthy, health: "not-ready", package: package, pid: child.processIdentifier, paths: paths)
    }

    public func start() throws -> MongoDBStatus {
        guard let package = installedVersions().first(where: { $0.version == manifest.version }) else { throw MongoDBModuleError.packageMissing(manifest.version) }
        let current = status()
        if current.state == .running { return current }
        if current.state == .unhealthy, current.pid != nil { throw MongoDBModuleError.processIdentityMismatch }
        if !isPortAvailable(port) { throw MongoDBModuleError.portConflict(port) }
        let paths = instancePaths()
        try makeDirectories([paths.instance, paths.data, layout.mongoDBLogsDirectoryURL])
        if !manager.fileExists(atPath: paths.log.path) { _ = manager.createFile(atPath: paths.log.path, contents: nil) }

        let args = arguments(paths)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: package.executablePath)
        process.arguments = args
        process.currentDirectoryURL = paths.instance
        process.environment = ProcessInfo.processInfo.environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let child = OwnedChildProcess(process: process, label: "MongoDB")
        ownedChild = child
        ownedPackage = package
        for _ in 0..<200 {
            let observed = status()
            if observed.state == .running { return observed }
            if !child.isRunningAndReapedIfExited() {
                ownedChild = nil
                ownedPackage = nil
                throw MongoDBModuleError.processFailed(logText(paths.log))
            }
            usleep(50_000)
        }
        throw MongoDBModuleError.unhealthy("MongoDB did not become ready before the startup timeout; its owned process remains available for a safe stop.")
    }

    public func stop() throws -> MongoDBStatus {
        guard let child = ownedChild else { return status() }
        let observed = status()
        guard observed.pid == child.processIdentifier, let executable = child.executablePath, let package = ownedPackage,
              canonicalPath(executable) == canonicalPath(package.executablePath), child.arguments == arguments(instancePaths()) else {
            throw MongoDBModuleError.processIdentityMismatch
        }
        guard child.terminateAndWait(timeout: 10) else { throw MongoDBModuleError.unhealthy("MongoDB did not exit after receiving a stop signal; ownership remains recorded.") }
        ownedChild = nil
        ownedPackage = nil
        return status()
    }

    public func stopForShutdown() throws -> MongoDBStatus { try stop() }

    private struct InstancePaths {
        let instance: URL
        let data: URL
        let log: URL
    }

    private func instancePaths() -> InstancePaths {
        let instance = layout.mongoDBInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        return InstancePaths(instance: instance, data: instance.appendingPathComponent("data", isDirectory: true), log: layout.mongoDBLogsDirectoryURL.appendingPathComponent("mongodb.log"))
    }

    private func arguments(_ paths: InstancePaths) -> [String] {
        ["--dbpath", paths.data.path, "--bind_ip", "127.0.0.1", "--port", "\(port)", "--logpath", paths.log.path, "--logappend"]
    }

    private func makeStatus(state: MongoDBState, health: String, package: MongoDBPackage?, pid: Int32?, paths: InstancePaths) -> MongoDBStatus {
        MongoDBStatus(state: state, health: health, installedVersion: package?.version, pid: pid, port: port, endpoint: "mongodb://127.0.0.1:\(port)", dataDirectory: paths.data.path, executablePath: package?.executablePath ?? "")
    }

    private func isValid(_ package: MongoDBPackage) -> Bool {
        package.version == manifest.version && package.architecture == "arm64" && package.artifactSHA256 == manifest.artifactSHA256.lowercased() && manager.isExecutableFile(atPath: package.executablePath) && package.packagePath == layout.mongoDBPackagesDirectoryURL.appendingPathComponent(package.version).standardizedFileURL.path && canonicalPath(package.executablePath) == canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("bin/mongod").path)
    }

    private func validateExecutable(_ executable: URL) throws {
        guard manager.isExecutableFile(atPath: executable.path) else { throw MongoDBModuleError.validationFailed("MongoDB release does not contain an executable mongod.") }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--version"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0, text.contains("db version v\(manifest.version)") else {
            throw MongoDBModuleError.validationFailed("MongoDB executable did not report version \(manifest.version).")
        }
    }

    private func isReady() -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard connected == 0 else { return false }
        let requestID = Int32.random(in: 1...Int32.max)
        var document = Data()
        appendInt32(Int32(31), to: &document)
        document.append(0x10)
        document.append(contentsOf: Data("hello\0".utf8))
        appendInt32(1, to: &document)
        document.append(0x02)
        document.append(contentsOf: Data("$db\0".utf8))
        appendInt32(6, to: &document)
        document.append(contentsOf: Data("admin\0".utf8))
        document.append(0)
        var request = Data()
        appendInt32(Int32(21 + document.count), to: &request)
        appendInt32(requestID, to: &request)
        appendInt32(0, to: &request)
        appendInt32(2013, to: &request)
        appendInt32(0, to: &request)
        request.append(0)
        request.append(document)
        guard sendAll(request, on: descriptor),
              let header = receiveExactly(16, from: descriptor),
              let messageLength = int32(header, at: 0), messageLength >= 21, messageLength <= 65_536,
              int32(header, at: 8) == requestID,
              int32(header, at: 12) == 2013,
              let body = receiveExactly(Int(messageLength) - 16, from: descriptor) else { return false }
        let okValue = Data([0x01, 0x6f, 0x6b, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0xf0, 0x3f])
        return body.range(of: okValue) != nil
    }

    private func appendInt32(_ value: Int32, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }

    private func int32(_ data: Data, at offset: Int) -> Int32? {
        guard data.count >= offset + 4 else { return nil }
        return Int32(bitPattern: UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24)
    }

    private func sendAll(_ data: Data, on descriptor: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let sent = Darwin.send(descriptor, baseAddress.advanced(by: offset), bytes.count - offset, 0)
                guard sent > 0 else { return false }
                offset += sent
            }
            return true
        }
    }

    private func receiveExactly(_ count: Int, from descriptor: Int32) -> Data? {
        var data = Data(count: count)
        let received = data.withUnsafeMutableBytes { bytes -> Bool in
            guard let baseAddress = bytes.baseAddress else { return count == 0 }
            var offset = 0
            while offset < count {
                let amount = Darwin.recv(descriptor, baseAddress.advanced(by: offset), count - offset, 0)
                guard amount > 0 else { return false }
                offset += amount
            }
            return true
        }
        return received ? data : nil
    }

    private var unavailablePort: Bool { !isPortAvailable(port) }

    private func isPortAvailable(_ port: Int) -> Bool {
        let listenerProbe = socket(AF_INET, SOCK_STREAM, 0)
        guard listenerProbe >= 0 else { return false }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let connected = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(listenerProbe, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        close(listenerProbe)
        if connected == 0 { return false }
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }

    private func makeDirectories(_ urls: [URL]) throws {
        for url in urls {
            try manager.createDirectory(at: url, withIntermediateDirectories: true)
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    private func atomicWrite<T: Encodable>(_ value: T, to url: URL) throws {
        try JSONEncoder().encode(value).write(to: url, options: .atomic)
    }

    private func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let data = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if data.isEmpty { break }
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func canonicalPath(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path }

    private func logText(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "MongoDB exited during startup; see its managed log." }
        return String(decoding: data.suffix(16 * 1024), as: UTF8.self)
    }
}
