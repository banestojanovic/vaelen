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

public struct MinIOPackage: Codable, Equatable, Sendable {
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
        guard process.terminationStatus == 0 else { throw MinIOModuleError.validationFailed("The official Go toolchain download failed.") }
    }
}

public final class MinIOModule: @unchecked Sendable {
    public static let defaultVersion = MinIOManifest.community2025_10_15.version
    private static let systemPath = "/usr/bin:/bin:/usr/sbin:/sbin"
    public static let s3Port = VaelenNetworkPorts.minioS3
    public static let consolePort = VaelenNetworkPorts.minioConsole

    private let layout: VaelenFilesystemLayout
    private let manifest: MinIOManifest
    private let downloader: any MinIOArtifactDownloader
    private let s3Port: Int
    private let consolePort: Int
    private let manager = FileManager.default
    private let lock = NSLock()
    private var ownedChild: OwnedChildProcess?
    private var ownedPackage: MinIOPackage?

    public init(layout: VaelenFilesystemLayout = .init(), manifest: MinIOManifest = .community2025_10_15, downloader: any MinIOArtifactDownloader = SystemMinIOArtifactDownloader(), s3Port: Int = VaelenNetworkPorts.minioS3, consolePort: Int = VaelenNetworkPorts.minioConsole) {
        self.layout = layout
        self.manifest = manifest
        self.downloader = downloader
        self.s3Port = s3Port
        self.consolePort = consolePort
    }

    public func availableVersions() -> [String] { [manifest.version] }

    public func installedVersions() -> [MinIOPackage] {
        guard let entries = try? manager.contentsOfDirectory(at: layout.minioPackagesDirectoryURL, includingPropertiesForKeys: nil) else { return [] }
        return entries.compactMap { url in
            guard let package = try? JSONDecoder().decode(MinIOPackage.self, from: Data(contentsOf: url.appendingPathComponent(".vaelen-package.json"))), isValid(package) else { return nil }
            return package
        }.sorted { $0.version < $1.version }
    }

    @discardableResult
    public func install(requestedVersion: String) throws -> MinIOPackage {
        lock.lock()
        defer { lock.unlock() }
        guard requestedVersion == manifest.version else { throw MinIOModuleError.unsupportedVersion(requestedVersion) }
        guard ProcessInfo.processInfo.machineArchitecture == "arm64" else { throw MinIOModuleError.unsupportedSystem("MinIO Community source build currently supports Apple silicon only.") }
        if let existing = installedVersions().first(where: { $0.version == manifest.version }) { return existing }

        let operation = UUID().uuidString
        let staging = layout.stagingDirectoryURL.appendingPathComponent("minio-\(manifest.version)-\(operation)", isDirectory: true)
        let download = layout.downloadsDirectoryURL.appendingPathComponent("minio-\(manifest.version)-\(operation)", isDirectory: true)
        let toolchainRoot = layout.stagingDirectoryURL.appendingPathComponent("minio-go-\(operation)", isDirectory: true)
        try makeDirectories([layout.downloadsDirectoryURL, layout.stagingDirectoryURL, layout.minioPackagesDirectoryURL, layout.minioSourcesDirectoryURL, staging, download, toolchainRoot])
        defer { try? manager.removeItem(at: staging); try? manager.removeItem(at: download); try? manager.removeItem(at: toolchainRoot) }

        let archive = download.appendingPathComponent("go.tar.gz")
        try downloader.download(manifest.goArchiveURL, to: archive)
        guard try sha256(archive) == manifest.goArchiveSHA256.lowercased() else { throw MinIOModuleError.verificationFailed("The official Go toolchain SHA-256 did not match its pinned digest.") }
        try run(executable: "/usr/bin/tar", arguments: ["-xzf", archive.path, "-C", toolchainRoot.path], environment: nil, failure: "Could not extract the verified Go toolchain.")
        let go = toolchainRoot.appendingPathComponent("go/bin/go")
        guard manager.isExecutableFile(atPath: go.path) else { throw MinIOModuleError.validationFailed("The verified Go toolchain did not contain its compiler.") }

        let sourceCache = layout.minioSourcesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        let goPath = staging.appendingPathComponent("gopath", isDirectory: true)
        let goCache = layout.minioSourcesDirectoryURL.appendingPathComponent(".go-build-cache", isDirectory: true)
        try makeDirectories([goPath, goCache])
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
        let built = staging.appendingPathComponent("minio")
        environment["GOBIN"] = staging.path
        let releaseParts = manifest.version.dropFirst("RELEASE.".count).split(separator: "T", maxSplits: 1)
        guard releaseParts.count == 2 else { throw MinIOModuleError.validationFailed("The pinned MinIO release tag is malformed.") }
        let releaseTimestamp = "\(releaseParts[0])T\(releaseParts[1].replacingOccurrences(of: "-", with: ":"))"
        let ldflags = "-s -w -X github.com/minio/minio/cmd.Version=\(releaseTimestamp) -X github.com/minio/minio/cmd.CopyrightYear=2025 -X github.com/minio/minio/cmd.ReleaseTag=\(manifest.version) -X github.com/minio/minio/cmd.CommitID=\(manifest.sourceCommit) -X github.com/minio/minio/cmd.ShortCommitID=\(manifest.sourceCommit)"
        let process = Process()
        process.executableURL = go
        process.arguments = ["install", "-trimpath", "-ldflags", ldflags, "\(manifest.sourceModule)@\(manifest.version)"]
        process.environment = environment
        process.currentDirectoryURL = staging
        process.standardOutput = buildLog
        process.standardError = buildLog
        try process.run()
        process.waitUntilExit()
        try buildLog.close()
        guard process.terminationStatus == 0, manager.isExecutableFile(atPath: built.path) else {
            throw MinIOModuleError.processFailed("MinIO source compilation failed. Review the build log at \(sourceLog.path).")
        }
        try validateExecutable(URL(fileURLWithPath: built.path), go: go)

        let final = layout.minioPackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else { throw MinIOModuleError.validationFailed("MinIO package directory already exists.") }
        let packageStage = staging.appendingPathComponent("package", isDirectory: true)
        try manager.createDirectory(at: packageStage, withIntermediateDirectories: true)
        let stagedExecutable = packageStage.appendingPathComponent("minio")
        try manager.moveItem(at: built, to: stagedExecutable)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: stagedExecutable.path)
        let executable = final.appendingPathComponent("minio")
        let package = MinIOPackage(version: manifest.version, architecture: "arm64", packagePath: final.path, executablePath: executable.path, sourcePath: sourceCache.path, sourceCommit: manifest.sourceCommit, goVersion: manifest.goVersion, installedAt: Date())
        let stagedReceipt = packageStage.appendingPathComponent(".vaelen-package.json")
        try atomicWrite(package, to: stagedReceipt)
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: stagedReceipt.path)
        guard renamex_np(packageStage.path, final.path, UInt32(RENAME_EXCL)) == 0 else {
            let code = errno
            throw MinIOModuleError.validationFailed("Could not atomically publish the verified MinIO package: \(String(cString: strerror(code))).")
        }
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: final.path)
        return package
    }

    @discardableResult
    public func remove(requestedVersion: String) throws -> [MinIOPackage] {
        lock.lock()
        defer { lock.unlock() }
        guard let package = installedVersions().first(where: { $0.version == requestedVersion }), canonicalPath(package.packagePath) == canonicalPath(layout.minioPackagesDirectoryURL.appendingPathComponent(requestedVersion, isDirectory: true).path) else { throw MinIOModuleError.packageMissing(requestedVersion) }
        let current = status()
        guard current.state == .installed || current.state == .stopped, current.pid == nil, ownedChild == nil else { throw MinIOModuleError.processIdentityMismatch }
        let root = URL(fileURLWithPath: package.packagePath, isDirectory: true)
        guard root.standardizedFileURL.deletingLastPathComponent() == layout.minioPackagesDirectoryURL.standardizedFileURL,
              (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else { throw MinIOModuleError.validationFailed("MinIO package ownership could not be verified; no files were removed.") }
        let urls = [root] + ((manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])?.allObjects as? [URL]) ?? [])
        for url in urls where (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true { throw MinIOModuleError.validationFailed("MinIO package contains an unexpected symbolic link; no files were removed.") }
        for url in urls.reversed() { try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        try manager.removeItem(at: root)
        return installedVersions()
    }

    public func status() -> MinIOStatus {
        let package = installedVersions().first(where: { $0.version == manifest.version })
        let paths = instancePaths()
        let credentials = readCredentials()
        guard let child = ownedChild else {
            guard let package else { return makeStatus(state: .notInstalled, health: "not-installed", package: nil, pid: nil, paths: paths, credentials: credentials) }
            if let conflict = [s3Port, consolePort].first(where: { !isPortAvailable($0) }) { return makeStatus(state: .conflict, health: "port-conflict-\(conflict)", package: package, pid: nil, paths: paths, credentials: credentials) }
            let state: MinIOState = manager.fileExists(atPath: paths.data.path) ? .stopped : .installed
            return makeStatus(state: state, health: state == .installed ? "installed" : "stopped", package: package, pid: nil, paths: paths, credentials: credentials)
        }
        guard child.isRunningAndReapedIfExited() else {
            ownedChild = nil
            ownedPackage = nil
            let listenerReleased = [s3Port, consolePort].allSatisfy(isPortAvailable)
            let stoppedState: MinIOState = package == nil ? .notInstalled : manager.fileExists(atPath: paths.data.path) ? .stopped : .installed
            return makeStatus(state: listenerReleased ? stoppedState : .unhealthy, health: listenerReleased ? (stoppedState == .installed ? "installed" : "stopped") : "listener-release-incomplete", package: package, pid: nil, paths: paths, credentials: credentials)
        }
        guard let executable = child.executablePath, let ownedPackage, canonicalPath(executable) == canonicalPath(ownedPackage.executablePath), child.arguments == arguments(paths) else {
            return makeStatus(state: .unhealthy, health: "identity-unverified", package: package, pid: child.processIdentifier, paths: paths, credentials: credentials)
        }
        return healthReady() ? makeStatus(state: .running, health: "healthy", package: package, pid: child.processIdentifier, paths: paths, credentials: credentials) : makeStatus(state: .unhealthy, health: "not-ready", package: package, pid: child.processIdentifier, paths: paths, credentials: credentials)
    }

    public func start() throws -> MinIOStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let package = installedVersions().first(where: { $0.version == manifest.version }) else { throw MinIOModuleError.packageMissing(manifest.version) }
        let current = status()
        if current.state == .running { return current }
        if current.state == .unhealthy, current.pid != nil { throw MinIOModuleError.processIdentityMismatch }
        if let conflict = [s3Port, consolePort].first(where: { !isPortAvailable($0) }) { throw MinIOModuleError.portConflict(conflict) }
        let paths = instancePaths()
        try makeDirectories([paths.instance, paths.data, layout.minioLogsDirectoryURL])
        if !manager.fileExists(atPath: paths.log.path) { manager.createFile(atPath: paths.log.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let credential = try loadOrCreateCredentials()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: package.executablePath)
        process.arguments = arguments(paths)
        process.currentDirectoryURL = paths.instance
        var environment = ProcessInfo.processInfo.environment
        environment["MINIO_ROOT_USER"] = credential.accessKey
        environment["MINIO_ROOT_PASSWORD"] = credential.secretKey
        environment["MINIO_BROWSER_REDIRECT"] = "off"
        environment["PATH"] = Self.systemPath
        process.environment = environment
        let logHandle = try FileHandle(forWritingTo: paths.log)
        try logHandle.seekToEnd()
        process.standardOutput = logHandle
        process.standardError = logHandle
        try process.run()
        let child = OwnedChildProcess(process: process, label: "MinIO")
        ownedChild = child
        ownedPackage = package
        for _ in 0..<120 {
            let observed = status()
            if observed.state == .running { return observed }
            if !child.isRunningAndReapedIfExited() {
                ownedChild = nil
                ownedPackage = nil
                throw MinIOModuleError.processFailed(logText(paths.log))
            }
            usleep(50_000)
        }
        throw MinIOModuleError.unhealthy("MinIO did not become healthy before the startup timeout; its owned process remains available for a safe stop. \(logText(paths.log))")
    }

    public func stop() throws -> MinIOStatus {
        lock.lock()
        defer { lock.unlock() }
        guard let child = ownedChild else { return status() }
        let observed = status()
        guard observed.pid == child.processIdentifier, let executable = child.executablePath, let package = ownedPackage,
              canonicalPath(executable) == canonicalPath(package.executablePath), child.arguments == arguments(instancePaths()) else { throw MinIOModuleError.processIdentityMismatch }
        guard child.terminateAndWait(timeout: 3) else { throw MinIOModuleError.unhealthy("Owned MinIO process did not exit after graceful termination; ownership was retained for retry.") }
        guard [s3Port, consolePort].allSatisfy(isPortAvailable) else { throw MinIOModuleError.unhealthy("MinIO exited, but listener release could not be confirmed.") }
        ownedChild = nil
        ownedPackage = nil
        let result = status()
        guard result.state == .stopped || result.state == .installed || result.state == .notInstalled else { throw MinIOModuleError.unhealthy("MinIO stopped, but provider status is \(result.health).") }
        return result
    }

    private struct InstancePaths { let instance: URL; let data: URL; let log: URL }
    private struct Credentials: Codable { let accessKey: String; let secretKey: String }
    private func instancePaths() -> InstancePaths {
        let instance = layout.minioInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        return .init(instance: instance, data: instance.appendingPathComponent("data", isDirectory: true), log: layout.minioLogsDirectoryURL.appendingPathComponent("default.log"))
    }
    private func credentialURL() -> URL { layout.minioInstancesDirectoryURL.appendingPathComponent("root-credentials.json") }
    private func arguments(_ paths: InstancePaths) -> [String] { ["server", paths.data.path, "--address", "127.0.0.1:\(s3Port)", "--console-address", "127.0.0.1:\(consolePort)"] }
    private func makeStatus(state: MinIOState, health: String, package: MinIOPackage?, pid: Int32?, paths: InstancePaths, credentials: Credentials?) -> MinIOStatus {
        MinIOStatus(state: state, health: health, installedVersion: package?.version, pid: pid, s3Port: s3Port, consolePort: consolePort, endpoint: "http://127.0.0.1:\(s3Port)", consoleURL: "http://127.0.0.1:\(consolePort)", dataDirectory: paths.data.path, logPath: paths.log.path, executablePath: package?.executablePath ?? "", accessKey: credentials?.accessKey, secretKey: credentials?.secretKey)
    }
    private func isValid(_ package: MinIOPackage) -> Bool {
        package.version == manifest.version && package.architecture == "arm64" && package.sourceCommit == manifest.sourceCommit && package.goVersion == manifest.goVersion && manager.isExecutableFile(atPath: package.executablePath) && canonicalPath(package.packagePath) == canonicalPath(layout.minioPackagesDirectoryURL.appendingPathComponent(package.version).path) && canonicalPath(package.executablePath) == canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("minio").path)
    }
    private func validateExecutable(_ executable: URL, go: URL) throws {
        guard manager.isExecutableFile(atPath: executable.path) else { throw MinIOModuleError.validationFailed("MinIO source build is not executable.") }
        let output = try run(executable: executable.path, arguments: ["--version"], environment: ["PATH": Self.systemPath], failure: "MinIO source build could not report its version.")
        guard output.contains(manifest.version) else { throw MinIOModuleError.validationFailed("MinIO executable did not report the pinned source version.") }
        let metadata = try run(executable: go.path, arguments: ["version", "-m", executable.path], environment: nil, failure: "Could not inspect the MinIO source module identity.")
        let moduleIdentity = metadata.split(whereSeparator: \.isNewline).map { $0.split(separator: "\t") }
        guard moduleIdentity.contains(where: { $0.count >= 3 && $0[0] == "mod" && $0[1] == Substring(manifest.sourceModule) && $0[2].hasSuffix(manifest.sourceCommit) }) else { throw MinIOModuleError.verificationFailed("The built MinIO binary does not identify the pinned source commit.") }
    }
    private func healthReady() -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(s3Port)/minio/health/ready") else { return false }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 0.4
        configuration.timeoutIntervalForResource = 0.8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let semaphore = DispatchSemaphore(value: 0)
        let result = MinIOHealthResult()
        session.dataTask(with: url) { _, response, _ in result.set((response as? HTTPURLResponse)?.statusCode); semaphore.signal() }.resume()
        return semaphore.wait(timeout: .now() + .seconds(1)) == .success && result.status.map { (200..<300).contains($0) } == true
    }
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
    private func canonicalPath(_ value: String) -> String { URL(fileURLWithPath: value).standardizedFileURL.resolvingSymlinksInPath().path }
    private func makeDirectories(_ urls: [URL]) throws { for url in urls { try manager.createDirectory(at: url, withIntermediateDirectories: true); try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) } }
    private func atomicWrite<T: Encodable>(_ value: T, to url: URL) throws { try JSONEncoder().encode(value).write(to: url, options: .atomic) }
    private func sha256(_ url: URL) throws -> String {
        let process = Process(); process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum"); process.arguments = ["-a", "256", url.path]
        let output = Pipe(); process.standardOutput = output; process.standardError = FileHandle.nullDevice
        try process.run(); let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
        guard process.terminationStatus == 0, let value = String(data: data, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first else { throw MinIOModuleError.validationFailed("Could not verify the official Go toolchain checksum.") }
        return String(value)
    }
    private func run(executable: String, arguments: [String], environment: [String: String]?, failure: String) throws -> String {
        let process = Process(); process.executableURL = URL(fileURLWithPath: executable); process.arguments = arguments; process.environment = environment
        let output = Pipe(); process.standardOutput = output; process.standardError = output
        try process.run(); let data = output.fileHandleForReading.readDataToEndOfFile(); process.waitUntilExit()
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
    private func logText(_ url: URL) -> String { (try? String(contentsOf: url, encoding: .utf8)).map { String($0.suffix(4000)) } ?? "MinIO exited during startup." }
}

private final class MinIOHealthResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Int?
    var status: Int? { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ status: Int?) { lock.lock(); value = status; lock.unlock() }
}

private extension ProcessInfo {
    var machineArchitecture: String {
        var system = utsname()
        uname(&system)
        let capacity = MemoryLayout.size(ofValue: system.machine)
        return withUnsafePointer(to: &system.machine) { pointer in pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { String(cString: $0) } }
    }
}
