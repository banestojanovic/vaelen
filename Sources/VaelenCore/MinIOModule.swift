import Foundation
import Darwin
import Security

public struct MinIOManifest: Codable, Equatable, Sendable {
    public let version: String
    public let sourceModule: String
    public let sourceCommit: String
    public let goVersion: String
    public let goArchiveURL: URL
    public let goArchiveSHA256: String

    public static let community2025_10_15 = MinIOManifest(
        version: "RELEASE.2025-10-15T17-29-55Z",
        sourceModule: "github.com/minio/minio",
        sourceCommit: "9e49d5e7a648",
        goVersion: "1.27.3",
        goArchiveURL: URL(string: "https://go.dev/dl/go1.27.3.darwin-arm64.tar.gz")!,
        goArchiveSHA256: "dd3908cf20959d798c1e06ebe5b72213f0505ce01373b40ce3110975a6cd99c2"
    )
}

public struct MinIOPackage: ManagedServicePackageInfo {
    public let version: String
    public let architecture: String
    public let packagePath: String
    public let executablePath: String
    public let sourcePath: String
    public let sourceCommit: String
    public let goVersion: String
    public let installedAt: Date
}

public enum MinIOState: String, Codable, Sendable { case notInstalled, installed, stopped, running, unhealthy, conflict }

public struct MinIOStatus: Codable, Equatable, Sendable {
    public let state: MinIOState
    public let health: String
    public let installedVersion: String?
    public let pid: Int32?
    public let s3Port: Int
    public let consolePort: Int
    public let endpoint: String
    public let consoleURL: String
    public let dataDirectory: String
    public let logPath: String
    public let executablePath: String
    public let accessKey: String?
    public let secretKey: String?

    public init(state: MinIOState, health: String, installedVersion: String?, pid: Int32?, s3Port: Int, consolePort: Int, endpoint: String, consoleURL: String, dataDirectory: String, logPath: String, executablePath: String, accessKey: String?, secretKey: String?) {
        self.state = state
        self.health = health
        self.installedVersion = installedVersion
        self.pid = pid
        self.s3Port = s3Port
        self.consolePort = consolePort
        self.endpoint = endpoint
        self.consoleURL = consoleURL
        self.dataDirectory = dataDirectory
        self.logPath = logPath
        self.executablePath = executablePath
        self.accessKey = accessKey
        self.secretKey = secretKey
    }
}

public enum MinIOModuleError: Error, Equatable, Sendable {
    case unsupportedVersion(String)
    case unsupportedSystem(String)
    case verificationFailed(String)
    case validationFailed(String)
    case packageMissing(String)
    case portConflict(Int)
    case processIdentityMismatch
    case processFailed(String)
    case unhealthy(String)
}

public protocol MinIOArtifactDownloader: Sendable { func download(_ source: URL, to destination: URL) throws }

public struct SystemMinIOArtifactDownloader: MinIOArtifactDownloader {
    public init() {}

    public func download(_ source: URL, to destination: URL) throws {
        try ServiceModulePrimitives.downloadFile(source: source, to: destination, arguments: ["-fL", "--retry", "2"], makeFailure: { MinIOModuleError.validationFailed("The official Go toolchain download failed.") })
    }
}

public struct MinIOInstancePaths {
    public let instance: URL
    public let data: URL
    public let log: URL
}

public final class MinIOModule: DownloadableServiceModule<MinIOPackage, MinIOStatus, MinIOState, MinIOInstancePaths, MinIOModuleError> {
    public static let defaultVersion = MinIOManifest.community2025_10_15.version
    private static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    public static let s3Port = VaelenNetworkPorts.minioS3
    public static let consolePort = VaelenNetworkPorts.minioConsole

    private let manifest: MinIOManifest
    private let downloader: any MinIOArtifactDownloader
    private let s3Port: Int
    private let consolePort: Int

    public init(layout: VaelenFilesystemLayout = .init(), manifest: MinIOManifest = .community2025_10_15, downloader: any MinIOArtifactDownloader = SystemMinIOArtifactDownloader(), s3Port: Int = VaelenNetworkPorts.minioS3, consolePort: Int = VaelenNetworkPorts.minioConsole) {
        self.manifest = manifest
        self.downloader = downloader
        self.s3Port = s3Port
        self.consolePort = consolePort
        super.init(layout: layout)
    }

    public func installedVersions() -> [MinIOPackage] { installedVersionsInternal() }

    public override func start() throws -> MinIOStatus {
        lock.lock()
        defer { lock.unlock() }
        return try super.start()
    }

    public override func stop() throws -> MinIOStatus {
        lock.lock()
        defer { lock.unlock() }
        return try super.stop()
    }

    public override var serviceName: String { "MinIO" }
    public override var stagingPrefix: String { "minio" }
    public override var manifestVersion: String { manifest.version }
    public override var packagesDirectoryURL: URL { layout.minioPackagesDirectoryURL }
    public override var stateNotInstalled: MinIOState { .notInstalled }
    public override var stateInstalled: MinIOState { .installed }
    public override var stateStopped: MinIOState { .stopped }
    public override var stateRunning: MinIOState { .running }
    public override var stateUnhealthy: MinIOState { .unhealthy }
    public override var stateConflict: MinIOState { .conflict }
    public override var startupPollAttempts: Int { 120 }
    public override var logFileAttributes: [FileAttributeKey: Any]? { [.posixPermissions: 0o600] }
    public override var listenerReleaseFailureMessage: String { "MinIO exited, but listener release could not be confirmed." }

    public override func startupTimeoutMessage(_ paths: MinIOInstancePaths) -> String {
        "MinIO did not become healthy before the startup timeout; its owned process remains available for a safe stop. \(startupFailureLogText(paths.log))"
    }

    public override func validateManifest() throws {
        guard ProcessInfo.processInfo.machineArchitecture == "arm64" else {
            throw MinIOModuleError.unsupportedSystem("MinIO Community source build currently supports Apple silicon only.")
        }
    }

    public override func isValidPackage(_ package: MinIOPackage) -> Bool {
        package.version == manifest.version && package.architecture == "arm64" && package.sourceCommit == manifest.sourceCommit && package.goVersion == manifest.goVersion && manager.isExecutableFile(atPath: package.executablePath) && ServiceModulePrimitives.canonicalPath(package.packagePath) == ServiceModulePrimitives.canonicalPath(layout.minioPackagesDirectoryURL.appendingPathComponent(package.version).path) && ServiceModulePrimitives.canonicalPath(package.executablePath) == ServiceModulePrimitives.canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("minio").path)
    }

    public override func packagePathMatches(_ package: MinIOPackage, requestedVersion: String) -> Bool {
        ServiceModulePrimitives.canonicalPath(package.packagePath) == ServiceModulePrimitives.canonicalPath(layout.minioPackagesDirectoryURL.appendingPathComponent(requestedVersion, isDirectory: true).path)
    }

    public override func stageArtifact(downloadDirectory: URL, stagingDirectory: URL) throws -> URL {
        let toolchainRoot = layout.stagingDirectoryURL.appendingPathComponent("minio-go-\(UUID().uuidString)", isDirectory: true)
        try ServiceModulePrimitives.makeDirectories([layout.minioSourcesDirectoryURL, toolchainRoot])
        defer { try? manager.removeItem(at: toolchainRoot) }

        let archive = downloadDirectory.appendingPathComponent("go.tar.gz")
        try downloader.download(manifest.goArchiveURL, to: archive)
        guard try ServiceModulePrimitives.sha256(of: archive, makeFailure: { MinIOModuleError.validationFailed("Could not verify the official Go toolchain checksum.") }) == manifest.goArchiveSHA256.lowercased() else {
            throw MinIOModuleError.verificationFailed("The official Go toolchain SHA-256 did not match its pinned digest.")
        }
        try run(executable: "/usr/bin/tar", arguments: ["-xzf", archive.path, "-C", toolchainRoot.path], environment: nil, failure: "Could not extract the verified Go toolchain.")
        let go = toolchainRoot.appendingPathComponent("go/bin/go")
        guard manager.isExecutableFile(atPath: go.path) else { throw MinIOModuleError.validationFailed("The verified Go toolchain did not contain its compiler.") }

        let sourceCache = layout.minioSourcesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        let goPath = stagingDirectory.appendingPathComponent("gopath", isDirectory: true)
        let goCache = layout.minioSourcesDirectoryURL.appendingPathComponent(".go-build-cache", isDirectory: true)
        try ServiceModulePrimitives.makeDirectories([goPath, goCache])
        let sourceLog = layout.minioLogsDirectoryURL.appendingPathComponent("build-\(manifest.version).log")
        try manager.createDirectory(at: sourceLog.deletingLastPathComponent(), withIntermediateDirectories: true)
        if !manager.fileExists(atPath: sourceLog.path) { manager.createFile(atPath: sourceLog.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let buildLog = try FileHandle(forWritingTo: sourceLog)
        try buildLog.seekToEnd()
        var environment = ProcessInfo.processInfo.environment
        environment["GOROOT"] = toolchainRoot.appendingPathComponent("go").path
        environment["GOPATH"] = goPath.path
        environment["GOMODCACHE"] = sourceCache.path
        environment["GOCACHE"] = goCache.path
        environment["GOPROXY"] = "https://proxy.golang.org,direct"
        environment["GOSUMDB"] = "sum.golang.org"
        environment["GOPRIVATE"] = ""
        environment["GONOSUMDB"] = ""
        environment["GOINSECURE"] = ""
        environment["GOFLAGS"] = ""
        environment["PATH"] = Self.systemPath
        environment["GOTOOLCHAIN"] = "local"
        environment["CGO_ENABLED"] = "0"
        let built = stagingDirectory.appendingPathComponent("minio")
        environment["GOBIN"] = stagingDirectory.path
        let releaseParts = manifest.version.dropFirst("RELEASE.".count).split(separator: "T", maxSplits: 1)
        guard releaseParts.count == 2 else { throw MinIOModuleError.validationFailed("The pinned MinIO release tag is malformed.") }
        let releaseTimestamp = "\(releaseParts[0])T\(releaseParts[1].replacingOccurrences(of: "-", with: ":"))"
        let ldflags = "-s -w -X github.com/minio/minio/cmd.Version=\(releaseTimestamp) -X github.com/minio/minio/cmd.CopyrightYear=2025 -X github.com/minio/minio/cmd.ReleaseTag=\(manifest.version) -X github.com/minio/minio/cmd.CommitID=\(manifest.sourceCommit) -X github.com/minio/minio/cmd.ShortCommitID=\(manifest.sourceCommit)"
        let process = Process()
        process.executableURL = go
        process.arguments = ["install", "-trimpath", "-ldflags", ldflags, "\(manifest.sourceModule)@\(manifest.version)"]
        process.environment = environment
        process.currentDirectoryURL = stagingDirectory
        process.standardOutput = buildLog
        process.standardError = buildLog
        try process.run()
        process.waitUntilExit()
        try buildLog.close()
        guard process.terminationStatus == 0, manager.isExecutableFile(atPath: built.path) else {
            throw MinIOModuleError.processFailed("MinIO source compilation failed. Review the build log at \(sourceLog.path).")
        }
        try validateExecutable(URL(fileURLWithPath: built.path), go: go)
        return built
    }

    public override func finalizeInstall(stagedExecutable: URL, stagingDirectory: URL) throws -> MinIOPackage {
        let final = layout.minioPackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else { throw MinIOModuleError.validationFailed("MinIO package directory already exists.") }
        let packageStage = stagingDirectory.appendingPathComponent("package", isDirectory: true)
        try manager.createDirectory(at: packageStage, withIntermediateDirectories: true)
        let publishedExecutable = packageStage.appendingPathComponent("minio")
        try manager.moveItem(at: stagedExecutable, to: publishedExecutable)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: publishedExecutable.path)
        let executable = final.appendingPathComponent("minio")
        let sourceCache = layout.minioSourcesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        let package = MinIOPackage(version: manifest.version, architecture: "arm64", packagePath: final.path, executablePath: executable.path, sourcePath: sourceCache.path, sourceCommit: manifest.sourceCommit, goVersion: manifest.goVersion, installedAt: Date())
        let stagedReceipt = packageStage.appendingPathComponent(".vaelen-package.json")
        try ServiceModulePrimitives.atomicWrite(package, to: stagedReceipt)
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: stagedReceipt.path)
        guard renamex_np(packageStage.path, final.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            throw MinIOModuleError.validationFailed("Could not atomically publish the verified MinIO package: \(String(cString: strerror(code))).")
        }
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: final.path)
        return package
    }

    public override func instancePaths() -> MinIOInstancePaths {
        let instance = layout.minioInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        return .init(instance: instance, data: instance.appendingPathComponent("data", isDirectory: true), log: layout.minioLogsDirectoryURL.appendingPathComponent("default.log"))
    }

    public override func arguments(for paths: MinIOInstancePaths, package: MinIOPackage) -> [String] {
        ["server", paths.data.path, "--address", "127.0.0.1:\(s3Port)", "--console-address", "127.0.0.1:\(consolePort)"]
    }

    public override func buildStatus(state: MinIOState, health: String, package: MinIOPackage?, pid: Int32?) -> MinIOStatus {
        let paths = instancePaths()
        let credentials = readCredentials()
        return MinIOStatus(state: state, health: health, installedVersion: package?.version, pid: pid, s3Port: s3Port, consolePort: consolePort, endpoint: "http://127.0.0.1:\(s3Port)", consoleURL: "http://127.0.0.1:\(consolePort)", dataDirectory: paths.data.path, logPath: paths.log.path, executablePath: package?.executablePath ?? "", accessKey: credentials?.accessKey, secretKey: credentials?.secretKey)
    }

    public override func statusState(_ status: MinIOStatus) -> MinIOState { status.state }
    public override func statusPID(_ status: MinIOStatus) -> Int32? { status.pid }
    public override func statusHealth(_ status: MinIOStatus) -> String { status.health }
    public override func conflictingPort() -> Int? { [s3Port, consolePort].first { !isPortAvailable($0) } }
    public override func dataDirectoryExists(_ paths: MinIOInstancePaths) -> Bool { manager.fileExists(atPath: paths.data.path) }
    public override func launchDirectory(_ paths: MinIOInstancePaths) -> URL { paths.instance }
    public override func logURL(_ paths: MinIOInstancePaths) -> URL { paths.log }
    public override func startDirectories(_ paths: MinIOInstancePaths) -> [URL] { [paths.instance, paths.data, layout.minioLogsDirectoryURL] }

    public override func prepareLaunch(_ paths: MinIOInstancePaths, package: MinIOPackage) throws -> [String: String] {
        let credential = try loadOrCreateCredentials()
        return [
            "MINIO_ROOT_USER": credential.accessKey,
            "MINIO_ROOT_PASSWORD": credential.secretKey,
            "MINIO_BROWSER_REDIRECT": "off",
            "PATH": Self.systemPath,
        ]
    }

    public override func healthReady() -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(s3Port)/minio/health/ready") else { return false }
        return ServiceModulePrimitives.httpHealthReady(url: url) { _, statusCode in (200..<300).contains(statusCode) }
    }

    public override func errorUnsupportedVersion(_ version: String) -> MinIOModuleError { .unsupportedVersion(version) }
    public override func errorValidationFailed(_ message: String) -> MinIOModuleError { .validationFailed(message) }
    public override func errorVerificationFailed(_ message: String) -> MinIOModuleError { .verificationFailed(message) }
    public override func errorPackageMissing(_ version: String) -> MinIOModuleError { .packageMissing(version) }
    public override func errorPortConflict(_ port: Int) -> MinIOModuleError { .portConflict(port) }
    public override func errorProcessIdentityMismatch() -> MinIOModuleError { .processIdentityMismatch }
    public override func errorProcessFailed(_ message: String) -> MinIOModuleError { .processFailed(message) }
    public override func errorUnhealthy(_ message: String) -> MinIOModuleError { .unhealthy(message) }

    private struct Credentials: Codable {
        let accessKey: String
        let secretKey: String
    }

    private func credentialURL() -> URL { layout.minioInstancesDirectoryURL.appendingPathComponent("root-credentials.json") }

    private func isPortAvailable(_ port: Int) -> Bool {
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(port).bigEndian
        address.sin_addr = in_addr(s_addr: in_addr_t(0x7f000001).bigEndian)
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var reuse: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        return withUnsafePointer(to: &address) { pointer in pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }

    private func validateExecutable(_ executable: URL, go: URL) throws {
        guard manager.isExecutableFile(atPath: executable.path) else { throw MinIOModuleError.validationFailed("MinIO source build is not executable.") }
        let output = try run(executable: executable.path, arguments: ["--version"], environment: ["PATH": Self.systemPath], failure: "MinIO source build could not report its version.")
        guard output.contains(manifest.version) else { throw MinIOModuleError.validationFailed("MinIO executable did not report the pinned source version.") }
        let metadata = try run(executable: go.path, arguments: ["version", "-m", executable.path], environment: nil, failure: "Could not inspect the MinIO source module identity.")
        let moduleIdentity = metadata.split(whereSeparator: \.isNewline).map { $0.split(separator: "\t") }
        guard moduleIdentity.contains(where: { $0.count >= 3 && $0[0] == "mod" && $0[1] == Substring(manifest.sourceModule) && $0[2].hasSuffix(manifest.sourceCommit) }) else {
            throw MinIOModuleError.verificationFailed("The built MinIO binary does not identify the pinned source commit.")
        }
    }

    private func run(executable: String, arguments: [String], environment: [String: String]?, failure: String) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let text = String(data: data, encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else { throw MinIOModuleError.validationFailed("\(failure) (exit \(process.terminationStatus)): \(text.trimmingCharacters(in: .whitespacesAndNewlines))") }
        return text
    }

    private func loadOrCreateCredentials() throws -> Credentials {
        let url = credentialURL()
        if manager.fileExists(atPath: url.path) || (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == true {
            guard let credentials = readCredentials() else { throw MinIOModuleError.validationFailed("Saved MinIO credentials cannot be safely read; the existing file was preserved.") }
            return credentials
        }
        var random = Data(count: 32)
        let randomStatus = random.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!) }
        guard randomStatus == errSecSuccess else { throw MinIOModuleError.validationFailed("Could not generate MinIO credentials securely.") }
        let credentials = Credentials(accessKey: "vaelen", secretKey: random.map { String(format: "%02x", $0) }.joined())
        try manager.createDirectory(at: layout.minioInstancesDirectoryURL, withIntermediateDirectories: true)
        try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: layout.minioInstancesDirectoryURL.path)
        let temporary = url.appendingPathExtension(UUID().uuidString)
        let data = try JSONEncoder().encode(credentials)
        let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL, S_IRUSR | S_IWUSR)
        guard descriptor >= 0 else { throw MinIOModuleError.validationFailed("Could not securely create MinIO credentials.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        do {
            try handle.write(contentsOf: data)
            try handle.synchronize()
            try handle.close()
            guard link(temporary.path, url.path) == 0 else {
                let code = errno
                try? manager.removeItem(at: temporary)
                if code == EEXIST, let credentials = readCredentials() { return credentials }
                throw MinIOModuleError.validationFailed("Could not securely save MinIO credentials.")
            }
            guard unlink(temporary.path) == 0 else { throw MinIOModuleError.validationFailed("Could not finish saving MinIO credentials securely.") }
        }
        catch { close(descriptor); try? manager.removeItem(at: temporary); throw error }
        return credentials
    }

    private func readCredentials() -> Credentials? {
        let url = credentialURL()
        guard (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true else { return nil }
        guard let attributes = try? manager.attributesOfItem(atPath: url.path),
              let mode = attributes[.posixPermissions] as? NSNumber,
              mode.intValue & 0o077 == 0 else { return nil }
        do {
            let credentials = try JSONDecoder().decode(Credentials.self, from: Data(contentsOf: url))
            guard credentials.accessKey == "vaelen", credentials.secretKey.count >= 32 else { return nil }
            return credentials
        } catch {
            return nil
        }
    }
}

private extension ProcessInfo {
    var machineArchitecture: String {
        var system = utsname()
        uname(&system)
        let capacity = MemoryLayout.size(ofValue: system.machine)
        return withUnsafePointer(to: &system.machine) { pointer in pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) } }
    }
}
