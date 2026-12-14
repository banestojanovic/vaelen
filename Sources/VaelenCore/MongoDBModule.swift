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

public struct MongoDBPackage: ManagedServicePackageInfo {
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
        try ServiceModulePrimitives.downloadFile(source: source, to: destination, arguments: ["-fL", "--connect-timeout", "15", "--max-time", "600", "--retry", "2", "--retry-max-time", "660"], makeFailure: { MongoDBModuleError.validationFailed("MongoDB download failed.") })
    }
}

public struct MongoDBInstancePaths {
    public let instance: URL
    public let data: URL
    public let log: URL
}

public final class MongoDBModule: DownloadableServiceModule<MongoDBPackage, MongoDBStatus, MongoDBState, MongoDBInstancePaths, MongoDBModuleError> {
    public static let manifest = MongoDBManifest.official8_0_34
    public static let defaultVersion = manifest.version
    public static let port = VaelenNetworkPorts.mongoDB

    private let manifest: MongoDBManifest
    private let downloader: any MongoDBArtifactDownloader
    private let port: Int

    public init(layout: VaelenFilesystemLayout = .init(), manifest: MongoDBManifest = .official8_0_34, downloader: any MongoDBArtifactDownloader = SystemMongoDBArtifactDownloader(), port: Int = VaelenNetworkPorts.mongoDB) {
        self.manifest = manifest
        self.downloader = downloader
        self.port = port
        super.init(layout: layout)
    }

    public func installedVersions() -> [MongoDBPackage] { installedVersionsInternal() }

    public func stopForShutdown() throws -> MongoDBStatus { try stop() }

    public override var serviceName: String { "MongoDB" }
    public override var stagingPrefix: String { "mongodb" }
    public override var manifestVersion: String { manifest.version }
    public override var packagesDirectoryURL: URL { layout.mongoDBPackagesDirectoryURL }
    public override var stateNotInstalled: MongoDBState { .notInstalled }
    public override var stateInstalled: MongoDBState { .installed }
    public override var stateStopped: MongoDBState { .stopped }
    public override var stateRunning: MongoDBState { .running }
    public override var stateUnhealthy: MongoDBState { .unhealthy }
    public override var stateConflict: MongoDBState { .conflict }
    public override var startupPollAttempts: Int { 200 }
    public override var terminationTimeoutSeconds: TimeInterval { 10 }
    public override var stopChecksListenerRelease: Bool { false }
    public override var stopVerifiesFinalState: Bool { false }
    public override var launchOutputToNullDevice: Bool { true }
    public override var terminationFailureMessage: String { "MongoDB did not exit after receiving a stop signal; ownership remains recorded." }

    public override func conflictHealth(_ port: Int) -> String { "port-conflict" }
    public override func startupTimeoutMessage(_ paths: MongoDBInstancePaths) -> String {
        "MongoDB did not become ready before the startup timeout; its owned process remains available for a safe stop."
    }
    public override func startupFailureLogText(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "MongoDB exited during startup; see its managed log." }
        return String(decoding: data.suffix(16 * 1024), as: UTF8.self)
    }

    public override func validateManifest() throws {
        guard manifest.architecture == "arm64", manifest.artifactSHA256.count == 64 else {
            throw MongoDBModuleError.validationFailed("Invalid MongoDB package manifest.")
        }
    }

    public override func isValidPackage(_ package: MongoDBPackage) -> Bool {
        package.version == manifest.version && package.architecture == "arm64" && package.artifactSHA256 == manifest.artifactSHA256.lowercased() && manager.isExecutableFile(atPath: package.executablePath) && package.packagePath == layout.mongoDBPackagesDirectoryURL.appendingPathComponent(package.version).standardizedFileURL.path && ServiceModulePrimitives.canonicalPath(package.executablePath) == ServiceModulePrimitives.canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("bin/mongod").path)
    }

    public override func stageArtifact(downloadDirectory: URL, stagingDirectory: URL) throws -> URL {
        let artifact = downloadDirectory.appendingPathComponent(manifest.artifactFile)
        try downloader.download(manifest.artifactURL, to: artifact)
        guard try sha256(artifact) == manifest.artifactSHA256.lowercased() else { throw MongoDBModuleError.verificationFailed }
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = ["-xzf", artifact.path, "--strip-components=1", "-C", stagingDirectory.path]
        extract.standardError = FileHandle.nullDevice
        try extract.run()
        extract.waitUntilExit()
        guard extract.terminationStatus == 0 else { throw MongoDBModuleError.validationFailed("Could not extract the verified MongoDB release.") }
        let executable = stagingDirectory.appendingPathComponent("bin/mongod")
        try validateExecutable(executable)
        return executable
    }

    public override func finalizeInstall(stagedExecutable: URL, stagingDirectory: URL) throws -> MongoDBPackage {
        let final = layout.mongoDBPackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else { throw MongoDBModuleError.validationFailed("MongoDB package directory already exists.") }
        let package = MongoDBPackage(version: manifest.version, architecture: manifest.architecture, packagePath: final.path, executablePath: final.appendingPathComponent("bin/mongod").path, source: manifest.artifactURL.absoluteString, artifactSHA256: manifest.artifactSHA256.lowercased(), license: manifest.license, installedAt: Date())
        try ServiceModulePrimitives.atomicWrite(package, to: stagingDirectory.appendingPathComponent(".vaelen-package.json"))
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: stagingDirectory.appendingPathComponent(".vaelen-package.json").path)
        try manager.moveItem(at: stagingDirectory, to: final)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: final.path)
        return package
    }

    public override func instancePaths() -> MongoDBInstancePaths {
        let instance = layout.mongoDBInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        return MongoDBInstancePaths(instance: instance, data: instance.appendingPathComponent("data", isDirectory: true), log: layout.mongoDBLogsDirectoryURL.appendingPathComponent("mongodb.log"))
    }

    public override func arguments(for paths: MongoDBInstancePaths, package: MongoDBPackage) -> [String] {
        ["--dbpath", paths.data.path, "--bind_ip", "127.0.0.1", "--port", "\(port)", "--logpath", paths.log.path, "--logappend"]
    }

    public override func buildStatus(state: MongoDBState, health: String, package: MongoDBPackage?, pid: Int32?) -> MongoDBStatus {
        let paths = instancePaths()
        return MongoDBStatus(state: state, health: health, installedVersion: package?.version, pid: pid, port: port, endpoint: "mongodb://127.0.0.1:\(port)", dataDirectory: paths.data.path, executablePath: package?.executablePath ?? "")
    }

    public override func statusState(_ status: MongoDBStatus) -> MongoDBState { status.state }
    public override func statusPID(_ status: MongoDBStatus) -> Int32? { status.pid }
    public override func statusHealth(_ status: MongoDBStatus) -> String { status.health }
    public override func conflictingPort() -> Int? { ServiceModulePrimitives.isPortAvailable(port) ? nil : port }
    public override func dataDirectoryExists(_ paths: MongoDBInstancePaths) -> Bool { manager.fileExists(atPath: paths.data.path) }
    public override func launchDirectory(_ paths: MongoDBInstancePaths) -> URL { paths.instance }
    public override func logURL(_ paths: MongoDBInstancePaths) -> URL { paths.log }
    public override func startDirectories(_ paths: MongoDBInstancePaths) -> [URL] { [paths.instance, paths.data, layout.mongoDBLogsDirectoryURL] }
    public override func healthReady() -> Bool { isReady() }

    public override func errorUnsupportedVersion(_ version: String) -> MongoDBModuleError { .unsupportedVersion(version) }
    public override func errorValidationFailed(_ message: String) -> MongoDBModuleError { .validationFailed(message) }
    public override func errorVerificationFailed(_ message: String) -> MongoDBModuleError { .verificationFailed }
    public override func errorPackageMissing(_ version: String) -> MongoDBModuleError { .packageMissing(version) }
    public override func errorPortConflict(_ port: Int) -> MongoDBModuleError { .portConflict(port) }
    public override func errorProcessIdentityMismatch() -> MongoDBModuleError { .processIdentityMismatch }
    public override func errorProcessFailed(_ message: String) -> MongoDBModuleError { .processFailed(message) }
    public override func errorUnhealthy(_ message: String) -> MongoDBModuleError { .unhealthy(message) }

    private func validateExecutable(_ executable: URL) throws {
        try ServiceModulePrimitives.validateExecutableVersion(
            executable,
            expectedSubstring: "db version v\(manifest.version)",
            notExecutableMessage: "MongoDB release does not contain an executable mongod.",
            versionFailureMessage: "MongoDB executable did not report version \(manifest.version).",
            makeFailure: { MongoDBModuleError.validationFailed($0) }
        )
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
}
