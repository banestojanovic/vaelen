import Foundation
import CryptoKit

public struct CloudflareTunnelManifest: Codable, Equatable, Sendable {
    public let version: String
    public let architecture: String
    public let artifactURL: URL
    public let artifactSHA256: String

    public static let official2026_10_7 = CloudflareTunnelManifest(
        version: "2026.10.7",
        architecture: "arm64",
        artifactURL: URL(string: "https://github.com/cloudflare/cloudflared/releases/download/2026.10.7/cloudflared-darwin-arm64.tgz")!,
        artifactSHA256: "3586ccf397e98e5f437e60e7c307ca6ac463e110580503af8bb8e6f9ebf831bd"
    )
}

public struct CloudflareTunnelPackage: Codable, Equatable, Sendable {
    public let version: String
    public let packagePath: String
    public let executablePath: String
    public let artifactSHA256: String
}

public enum CloudflareTunnelState: String, Codable, Sendable { case stopped, starting, running, failed }

public struct CloudflareTunnelStatus: Codable, Equatable, Sendable {
    public let state: CloudflareTunnelState
    public let projectPath: String?
    public let originURL: String?
    public let publicURL: String?
    public let allowedEmails: [String]
    public let pid: Int32?
    public let logPath: String
    public let startedAt: Date?

    public init(state: CloudflareTunnelState, projectPath: String?, originURL: String?, publicURL: String?, allowedEmails: [String], pid: Int32?, logPath: String, startedAt: Date? = nil) {
        self.state = state
        self.projectPath = projectPath
        self.originURL = originURL
        self.publicURL = publicURL
        self.allowedEmails = allowedEmails
        self.pid = pid
        self.logPath = logPath
        self.startedAt = startedAt
    }
}

public enum CloudflareTunnelError: Error, Equatable, Sendable {
    case invalidOrigin
    case invalidEmail(String)
    case alreadyRunning
    case startupInProgress
    case packageVerificationFailed
    case packageUnavailable
    case packageOwnershipConflict
    case processFailed(String)
    case stopUnconfirmed
}

public protocol CloudflareTunnelDownloader: Sendable { func download(_ source: URL, to destination: URL) throws }

private final class CloudflareTunnelOutputParser: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = ""

    func publicURL(in data: Data) -> String? {
        guard let text = String(data: data, encoding: .utf8) else { return nil }
        lock.lock()
        defer { lock.unlock() }
        buffer += text
        if buffer.count > 8192 { buffer = String(buffer.suffix(512)) }
        guard let range = buffer.range(of: #"https://[A-Za-z0-9-]+\.trycloudflare\.com"#, options: .regularExpression) else { return nil }
        return String(buffer[range])
    }
}

public struct SystemCloudflareTunnelDownloader: CloudflareTunnelDownloader {
    public init() {}

    public func download(_ source: URL, to destination: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-fL", "--connect-timeout", "15", "--max-time", "300", "--retry", "2", "--retry-max-time", "330", "-o", destination.path, source.absoluteString]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CloudflareTunnelError.packageUnavailable }
    }
}

public final class CloudflareTunnelModule: @unchecked Sendable {
    public static let manifest = CloudflareTunnelManifest.official2026_10_7

    private let layout: VaelenFilesystemLayout
    private let manifest: CloudflareTunnelManifest
    private let downloader: any CloudflareTunnelDownloader
    private let fileManager = FileManager.default
    private let lock = NSLock()
    private var child: OwnedProjectProcess?
    private var outputHandle: FileHandle?
    private var starting = false
    private var projectPath: String?
    private var originURL: String?
    private var publicURL: String?
    private var startedAt: Date?
    private var allowedEmails: [String] = []
    private var logPath: URL { layout.logsDirectoryURL.appendingPathComponent("cloudflare-tunnel.log") }
    private var packageDirectory: URL { layout.packagesDirectoryURL.appendingPathComponent("cloudflared", isDirectory: true) }
    private var executable: URL { packageDirectory.appendingPathComponent("cloudflared") }

    public init(layout: VaelenFilesystemLayout = .init(), manifest: CloudflareTunnelManifest = .official2026_10_7, downloader: any CloudflareTunnelDownloader = SystemCloudflareTunnelDownloader()) {
        self.layout = layout
        self.manifest = manifest
        self.downloader = downloader
    }

    public func status() -> CloudflareTunnelStatus {
        lock.lock()
        defer { lock.unlock() }
        let running = child?.isRunningAndReapedIfExited() == true
        let state: CloudflareTunnelState = starting ? .starting : (running ? (publicURL == nil ? .starting : .running) : (child == nil ? .stopped : .failed))
        return CloudflareTunnelStatus(state: state, projectPath: projectPath, originURL: originURL, publicURL: publicURL, allowedEmails: allowedEmails, pid: running ? child?.processIdentifier : nil, logPath: logPath.path, startedAt: running || starting ? startedAt : nil)
    }

    public func start(projectPath: String, origin: URL, allowedEmails: [String] = []) throws -> CloudflareTunnelStatus {
        guard Self.isValidOrigin(origin) else { throw CloudflareTunnelError.invalidOrigin }
        let emails = try Self.validatedEmails(allowedEmails)
        lock.lock()
        guard !starting else { lock.unlock(); throw CloudflareTunnelError.startupInProgress }
        let previousChild = child
        guard previousChild?.isRunningAndReapedIfExited() != true else { lock.unlock(); throw CloudflareTunnelError.alreadyRunning }
        starting = true
        lock.unlock()
        defer { lock.lock(); starting = false; lock.unlock() }
        if let previousChild, !previousChild.terminateAndWait(timeout: 5, signal: SIGTERM) { throw CloudflareTunnelError.stopUnconfirmed }
        lock.lock()
        if let previousChild, child === previousChild { child = nil }
        outputHandle?.readabilityHandler = nil
        outputHandle = nil
        publicURL = nil
        startedAt = nil
        self.projectPath = projectPath
        originURL = origin.absoluteString
        self.allowedEmails = emails
        lock.unlock()
        try installIfNeeded()
        try fileManager.createDirectory(at: logPath.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fileManager.createDirectory(at: layout.rootURL.appendingPathComponent("runtime/cloudflared-home", isDirectory: true), withIntermediateDirectories: true)
        if !fileManager.fileExists(atPath: logPath.path) { fileManager.createFile(atPath: logPath.path, contents: nil) }
        let arguments = ["tunnel", "--no-autoupdate", "--url", origin.absoluteString, "--http-host-header", origin.host!] + emails.flatMap { ["--allowed-mail", $0] }
        let environment = ProcessInfo.processInfo.environment.merging(["HOME": layout.rootURL.appendingPathComponent("runtime/cloudflared-home", isDirectory: true).path]) { _, latest in latest }
        let logHandle = try FileHandle(forWritingTo: logPath)
        _ = try? logHandle.seekToEnd()
        let launch: (process: OwnedProjectProcess, outputHandle: FileHandle)
        do {
            launch = try OwnedProjectProcess.launch(executable: executable, arguments: arguments, workingDirectory: layout.rootURL, environment: environment, label: "Cloudflare Quick Tunnel")
        } catch {
            try? logHandle.close()
            throw error
        }
        let (owned, output) = launch
        lock.lock()
        child = owned
        outputHandle = output
        startedAt = Date()
        lock.unlock()
        let parser = CloudflareTunnelOutputParser()
        output.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty else {
                handle.readabilityHandler = nil
                try? logHandle.close()
                if let self {
                    self.lock.lock()
                    if self.outputHandle === handle { self.outputHandle = nil }
                    self.lock.unlock()
                }
                return
            }
            try? logHandle.write(contentsOf: data)
            guard let publicURL = parser.publicURL(in: data) else { return }
            guard let self else { return }
            self.lock.lock()
            if self.child === owned { self.publicURL = publicURL }
            self.lock.unlock()
        }
        let deadline = Date().addingTimeInterval(30)
        while Date() < deadline {
            if let status = publicStatus(for: owned) { return status }
            if !owned.isRunningAndReapedIfExited() {
                _ = owned.terminateAndWait(timeout: 3, signal: SIGTERM)
                throw CloudflareTunnelError.processFailed("cloudflared exited before it produced a share URL. Review the tunnel log.")
            }
            Thread.sleep(forTimeInterval: 0.1)
        }
        _ = owned.terminateAndWait(timeout: 3, signal: SIGTERM)
        throw CloudflareTunnelError.processFailed("cloudflared did not produce a share URL within 30 seconds. Review the tunnel log.")
    }

    public func stop() throws -> CloudflareTunnelStatus {
        lock.lock()
        defer { lock.unlock() }
        guard !starting else { throw CloudflareTunnelError.startupInProgress }
        guard let child else { return statusWhileLocked(state: .stopped) }
        guard child.terminateAndWait(timeout: 5, signal: SIGTERM) else { throw CloudflareTunnelError.stopUnconfirmed }
        self.child = nil
        outputHandle?.readabilityHandler = nil
        outputHandle = nil
        publicURL = nil
        startedAt = nil
        projectPath = nil
        originURL = nil
        allowedEmails = []
        return statusWhileLocked(state: .stopped)
    }

    private func publicStatus(for owned: OwnedProjectProcess) -> CloudflareTunnelStatus? {
        lock.lock()
        defer { lock.unlock() }
        guard child === owned, let publicURL else { return nil }
        return CloudflareTunnelStatus(state: .running, projectPath: projectPath, originURL: originURL, publicURL: publicURL, allowedEmails: allowedEmails, pid: owned.processIdentifier, logPath: logPath.path, startedAt: startedAt)
    }

    private func statusWhileLocked(state: CloudflareTunnelState) -> CloudflareTunnelStatus {
        CloudflareTunnelStatus(state: state, projectPath: projectPath, originURL: originURL, publicURL: publicURL, allowedEmails: allowedEmails, pid: nil, logPath: logPath.path)
    }

    private func installIfNeeded() throws {
        if fileManager.fileExists(atPath: packageDirectory.path) {
            guard let data = try? Data(contentsOf: packageDirectory.appendingPathComponent(".vaelen-cloudflared.json")),
                  let package = try? JSONDecoder().decode(CloudflareTunnelPackage.self, from: data),
                  package.version == manifest.version, package.packagePath == packageDirectory.path,
                  package.executablePath == executable.path, package.artifactSHA256 == manifest.artifactSHA256,
                  fileManager.isExecutableFile(atPath: executable.path) else { throw CloudflareTunnelError.packageOwnershipConflict }
            return
        }
        let downloads = layout.downloadsDirectoryURL
        let stagingRoot = layout.stagingDirectoryURL
        try fileManager.createDirectory(at: downloads, withIntermediateDirectories: true)
        try fileManager.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let token = UUID().uuidString
        let artifact = downloads.appendingPathComponent("cloudflared-\(token).tgz")
        let staging = stagingRoot.appendingPathComponent("cloudflared-\(token)", isDirectory: true)
        defer { try? fileManager.removeItem(at: artifact); try? fileManager.removeItem(at: staging) }
        try downloader.download(manifest.artifactURL, to: artifact)
        guard try sha256(artifact) == manifest.artifactSHA256.lowercased() else { throw CloudflareTunnelError.packageVerificationFailed }
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: true)
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = ["-xzf", artifact.path, "-C", staging.path]
        extract.standardError = FileHandle.nullDevice
        try extract.run()
        extract.waitUntilExit()
        let stagedExecutable = staging.appendingPathComponent("cloudflared")
        guard extract.terminationStatus == 0, fileManager.isExecutableFile(atPath: stagedExecutable.path) else { throw CloudflareTunnelError.packageUnavailable }
        let version = Process()
        version.executableURL = stagedExecutable
        version.arguments = ["--version"]
        let pipe = Pipe()
        version.standardOutput = pipe
        version.standardError = FileHandle.nullDevice
        try version.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        version.waitUntilExit()
        guard version.terminationStatus == 0, String(data: output, encoding: .utf8)?.contains(manifest.version) == true else { throw CloudflareTunnelError.packageUnavailable }
        let package = CloudflareTunnelPackage(version: manifest.version, packagePath: packageDirectory.path, executablePath: executable.path, artifactSHA256: manifest.artifactSHA256)
        try JSONEncoder().encode(package).write(to: staging.appendingPathComponent(".vaelen-cloudflared.json"), options: .atomic)
        try fileManager.createDirectory(at: packageDirectory.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard !fileManager.fileExists(atPath: packageDirectory.path) else { throw CloudflareTunnelError.packageOwnershipConflict }
        try fileManager.moveItem(at: staging, to: packageDirectory)
    }

    private func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            let chunk = try handle.read(upToCount: 1024 * 1024) ?? Data()
            if chunk.isEmpty { break }
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func isValidOrigin(_ origin: URL) -> Bool {
        guard let scheme = origin.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = origin.host, host.range(of: "^[A-Za-z0-9](?:[A-Za-z0-9.-]*[A-Za-z0-9])?$", options: .regularExpression) != nil,
              origin.user == nil, origin.password == nil, origin.port == nil,
              origin.path.isEmpty || origin.path == "/", origin.query == nil, origin.fragment == nil else { return false }
        return true
    }

    private static func validatedEmails(_ emails: [String]) throws -> [String] {
        let normalized = emails.map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }.filter { !$0.isEmpty }
        guard normalized.count <= 20 else { throw CloudflareTunnelError.invalidEmail("Use at most 20 allowed email addresses.") }
        for email in normalized where email.range(of: #"^(?:\*|[A-Z0-9.!#$%&'*+/=?^_`{|}~-]+)@[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?(?:\.[A-Z0-9](?:[A-Z0-9-]*[A-Z0-9])?)+$"#, options: [.regularExpression, .caseInsensitive]) == nil {
            throw CloudflareTunnelError.invalidEmail(email)
        }
        return Array(Set(normalized)).sorted()
    }
}
