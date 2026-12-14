import Foundation
import Darwin

public protocol ManagedServicePackageInfo: Codable, Equatable, Sendable {
    var version: String { get }
    var packagePath: String { get }
    var executablePath: String { get }
}

private final class ServiceHealthProbeBox: @unchecked Sendable {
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

public enum ServiceModulePrimitives {
    public static func canonicalPath(_ value: String) -> String {
        URL(fileURLWithPath: value).standardizedFileURL.resolvingSymlinksInPath().path
    }

    public static func makeDirectories(_ urls: [URL]) throws {
        for url in urls {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }

    public static func atomicWrite<T: Encodable>(_ value: T, to url: URL) throws {
        let data = try JSONEncoder().encode(value)
        try data.write(to: url, options: .atomic)
    }

    public static func sha256(of url: URL, makeFailure: () -> Error) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/shasum")
        process.arguments = ["-a", "256", url.path]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, let value = String(data: data, encoding: .utf8)?.split(whereSeparator: \.isWhitespace).first else {
            throw makeFailure()
        }
        return String(value)
    }

    public static func isPortAvailable(_ port: Int) -> Bool {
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

    public static func logText(_ url: URL, fallback: String) -> String {
        (try? String(contentsOf: url, encoding: .utf8)).map { String($0.suffix(4000)) } ?? fallback
    }

    public static func downloadFile(source: URL, to destination: URL, arguments: [String], makeFailure: () -> Error) throws {
        if source.isFileURL {
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = arguments + ["-o", destination.path, source.absoluteString]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw makeFailure() }
    }

    public static func httpHealthReady(url: URL, validate: (Data, Int) -> Bool) -> Bool {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 0.4
        configuration.timeoutIntervalForResource = 0.8
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let semaphore = DispatchSemaphore(value: 0)
        let probe = ServiceHealthProbeBox()
        session.dataTask(with: url) { receivedData, receivedResponse, _ in
            probe.set(data: receivedData, statusCode: (receivedResponse as? HTTPURLResponse)?.statusCode)
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + .seconds(1)) == .success,
              let (data, statusCode) = probe.get() else { return false }
        return validate(data, statusCode)
    }

    public static func validateExecutableVersion(_ executable: URL, expectedSubstring: String, notExecutableMessage: String, versionFailureMessage: String, makeFailure: (String) -> Error) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw makeFailure(notExecutableMessage)
        }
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
        guard process.terminationStatus == 0, version.contains(expectedSubstring) else {
            throw makeFailure(versionFailureMessage)
        }
    }

    public static func removePackageTree(at root: URL, packagesDirectory: URL, serviceName: String, makeValidationFailed: (String) -> Error) throws {
        guard root.standardizedFileURL.deletingLastPathComponent() == packagesDirectory.standardizedFileURL,
              (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw makeValidationFailed("\(serviceName) package ownership could not be verified; no files were removed.")
        }
        let urls = [root] + ((FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])?.allObjects as? [URL]) ?? [])
        for url in urls where (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink == true {
            throw makeValidationFailed("\(serviceName) package contains an unexpected symbolic link; no files were removed.")
        }
        for url in urls.reversed() { try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path) }
        try FileManager.default.removeItem(at: root)
    }

    public static func installedPackages<Package: ManagedServicePackageInfo>(in directory: URL, isValid: (Package) -> Bool) -> [Package] {
        guard let entries = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return [] }
        return entries.compactMap { url in
            guard let package = try? JSONDecoder().decode(Package.self, from: Data(contentsOf: url.appendingPathComponent(".vaelen-package.json"))), isValid(package) else { return nil }
            return package
        }.sorted { $0.version < $1.version }
    }
}

open class DownloadableServiceModule<Package, Status, State, Paths, ServiceError>: @unchecked Sendable
where Package: ManagedServicePackageInfo, State: Equatable, ServiceError: Error {
    public let layout: VaelenFilesystemLayout
    let manager = FileManager.default
    let lock = NSRecursiveLock()
    var ownedChild: OwnedChildProcess?
    var ownedPackage: Package?

    public init(layout: VaelenFilesystemLayout) {
        self.layout = layout
    }

    open var serviceName: String { fatalError("serviceName must be overridden") }
    open var stagingPrefix: String { fatalError("stagingPrefix must be overridden") }
    open var manifestVersion: String { fatalError("manifestVersion must be overridden") }
    open var packagesDirectoryURL: URL { fatalError("packagesDirectoryURL must be overridden") }
    open var stateNotInstalled: State { fatalError("stateNotInstalled must be overridden") }
    open var stateInstalled: State { fatalError("stateInstalled must be overridden") }
    open var stateStopped: State { fatalError("stateStopped must be overridden") }
    open var stateRunning: State { fatalError("stateRunning must be overridden") }
    open var stateUnhealthy: State { fatalError("stateUnhealthy must be overridden") }
    open var stateConflict: State { fatalError("stateConflict must be overridden") }
    open var startupPollAttempts: Int { 100 }
    open var terminationTimeoutSeconds: TimeInterval { 3 }
    open var stopChecksListenerRelease: Bool { true }
    open var stopVerifiesFinalState: Bool { true }
    open var launchOutputToNullDevice: Bool { false }
    open var logFileAttributes: [FileAttributeKey: Any]? { nil }

    open func validateManifest() throws { fatalError("validateManifest must be overridden") }
    open func isValidPackage(_ package: Package) -> Bool { fatalError("isValidPackage must be overridden") }
    open func stageArtifact(downloadDirectory: URL, stagingDirectory: URL) throws -> URL { fatalError("stageArtifact must be overridden") }
    open func finalizeInstall(stagedExecutable: URL, stagingDirectory: URL) throws -> Package { fatalError("finalizeInstall must be overridden") }
    open func prepareInstall() throws {}
    open func instancePaths() -> Paths { fatalError("instancePaths must be overridden") }
    open func arguments(for paths: Paths, package: Package) -> [String] { fatalError("arguments must be overridden") }
    open func buildStatus(state: State, health: String, package: Package?, pid: Int32?) -> Status { fatalError("buildStatus must be overridden") }
    open func statusState(_ status: Status) -> State { fatalError("statusState must be overridden") }
    open func statusPID(_ status: Status) -> Int32? { fatalError("statusPID must be overridden") }
    open func statusHealth(_ status: Status) -> String { fatalError("statusHealth must be overridden") }
    open func conflictingPort() -> Int? { fatalError("conflictingPort must be overridden") }
    open func conflictHealth(_ port: Int) -> String { "port-conflict-\(port)" }
    open func dataDirectoryExists(_ paths: Paths) -> Bool { fatalError("dataDirectoryExists must be overridden") }
    open func healthReady() -> Bool { fatalError("healthReady must be overridden") }
    open func extraIdentityFailureHealth() -> String? { nil }
    open func launchDirectory(_ paths: Paths) -> URL { fatalError("launchDirectory must be overridden") }
    open func logURL(_ paths: Paths) -> URL { fatalError("logURL must be overridden") }
    open func startDirectories(_ paths: Paths) -> [URL] { fatalError("startDirectories must be overridden") }
    open func prepareLaunch(_ paths: Paths, package: Package) throws -> [String: String] { [:] }
    open func startupTimeoutMessage(_ paths: Paths) -> String {
        "\(serviceName) did not become healthy before the startup timeout; its owned process remains available for a safe stop."
    }
    open var startupFailureLogFallback: String { "\(serviceName) exited during startup." }
    open func startupFailureLogText(_ url: URL) -> String {
        ServiceModulePrimitives.logText(url, fallback: startupFailureLogFallback)
    }
    open var terminationFailureMessage: String {
        "Owned \(serviceName) process did not exit after graceful termination; ownership was retained for retry."
    }
    open var listenerReleaseFailureMessage: String {
        "\(serviceName) exited, but its loopback listener release could not be confirmed."
    }
    open func packagePathMatches(_ package: Package, requestedVersion: String) -> Bool {
        package.packagePath == packagesDirectoryURL.appendingPathComponent(requestedVersion, isDirectory: true).standardizedFileURL.path
    }
    open func errorUnsupportedVersion(_ version: String) -> ServiceError { fatalError("errorUnsupportedVersion must be overridden") }
    open func errorValidationFailed(_ message: String) -> ServiceError { fatalError("errorValidationFailed must be overridden") }
    open func errorVerificationFailed(_ message: String) -> ServiceError { fatalError("errorVerificationFailed must be overridden") }
    open func errorPackageMissing(_ version: String) -> ServiceError { fatalError("errorPackageMissing must be overridden") }
    open func errorPortConflict(_ port: Int) -> ServiceError { fatalError("errorPortConflict must be overridden") }
    open func errorProcessIdentityMismatch() -> ServiceError { fatalError("errorProcessIdentityMismatch must be overridden") }
    open func errorProcessFailed(_ message: String) -> ServiceError { fatalError("errorProcessFailed must be overridden") }
    open func errorUnhealthy(_ message: String) -> ServiceError { fatalError("errorUnhealthy must be overridden") }

    open func currentPackage() -> Package? {
        installedVersionsInternal().first { $0.version == manifestVersion }
    }

    func installedVersionsInternal() -> [Package] {
        ServiceModulePrimitives.installedPackages(in: packagesDirectoryURL, isValid: isValidPackage)
    }

    open func availableVersions() -> [String] { [manifestVersion] }

    @discardableResult
    open func install(requestedVersion: String) throws -> Package {
        lock.lock()
        defer { lock.unlock() }
        guard requestedVersion == manifestVersion else { throw errorUnsupportedVersion(requestedVersion) }
        try validateManifest()
        if let existing = installedVersionsInternal().first(where: { $0.version == manifestVersion }) { return existing }
        try prepareInstall()

        let operation = UUID().uuidString
        let staging = layout.stagingDirectoryURL.appendingPathComponent("\(stagingPrefix)-\(manifestVersion)-\(operation)", isDirectory: true)
        let download = layout.downloadsDirectoryURL.appendingPathComponent("\(stagingPrefix)-\(manifestVersion)-\(operation)", isDirectory: true)
        try ServiceModulePrimitives.makeDirectories([layout.downloadsDirectoryURL, layout.stagingDirectoryURL, packagesDirectoryURL, staging, download])
        defer { try? manager.removeItem(at: staging); try? manager.removeItem(at: download) }

        let stagedExecutable = try stageArtifact(downloadDirectory: download, stagingDirectory: staging)
        return try finalizeInstall(stagedExecutable: stagedExecutable, stagingDirectory: staging)
    }

    @discardableResult
    open func remove(requestedVersion: String) throws -> [Package] {
        lock.lock()
        defer { lock.unlock() }
        guard let package = installedVersionsInternal().first(where: { $0.version == requestedVersion }), packagePathMatches(package, requestedVersion: requestedVersion) else {
            throw errorPackageMissing(requestedVersion)
        }
        let current = status()
        guard statusState(current) == stateInstalled || statusState(current) == stateStopped, statusPID(current) == nil, ownedChild == nil else {
            throw errorProcessIdentityMismatch()
        }
        try ServiceModulePrimitives.removePackageTree(
            at: URL(fileURLWithPath: package.packagePath, isDirectory: true),
            packagesDirectory: packagesDirectoryURL,
            serviceName: serviceName,
            makeValidationFailed: { errorValidationFailed($0) }
        )
        return installedVersionsInternal()
    }

    open func status() -> Status {
        let package = currentPackage()
        let paths = instancePaths()
        guard let child = ownedChild else {
            guard let package else { return buildStatus(state: stateNotInstalled, health: "not-installed", package: nil, pid: nil) }
            if let conflict = conflictingPort() {
                return buildStatus(state: stateConflict, health: conflictHealth(conflict), package: package, pid: nil)
            }
            let state = dataDirectoryExists(paths) ? stateStopped : stateInstalled
            return buildStatus(state: state, health: state == stateInstalled ? "installed" : "stopped", package: package, pid: nil)
        }
        guard child.isRunningAndReapedIfExited() else {
            ownedChild = nil
            ownedPackage = nil
            let listenerReleased = conflictingPort() == nil
            let stoppedState: State = package == nil ? stateNotInstalled : (dataDirectoryExists(paths) ? stateStopped : stateInstalled)
            return buildStatus(
                state: listenerReleased ? stoppedState : stateUnhealthy,
                health: listenerReleased ? (stoppedState == stateInstalled ? "installed" : "stopped") : "listener-release-incomplete",
                package: package,
                pid: nil
            )
        }
        guard let executable = child.executablePath, let ownedPackage,
              ServiceModulePrimitives.canonicalPath(executable) == ServiceModulePrimitives.canonicalPath(ownedPackage.executablePath),
              child.arguments == arguments(for: paths, package: ownedPackage) else {
            return buildStatus(state: stateUnhealthy, health: "identity-unverified", package: package, pid: child.processIdentifier)
        }
        if let failureHealth = extraIdentityFailureHealth() {
            return buildStatus(state: stateUnhealthy, health: failureHealth, package: package, pid: child.processIdentifier)
        }
        return healthReady()
            ? buildStatus(state: stateRunning, health: "healthy", package: package, pid: child.processIdentifier)
            : buildStatus(state: stateUnhealthy, health: "not-ready", package: package, pid: child.processIdentifier)
    }

    open func start() throws -> Status {
        guard let package = currentPackage() else { throw errorPackageMissing(manifestVersion) }
        let current = status()
        if statusState(current) == stateRunning { return current }
        if statusState(current) == stateUnhealthy, statusPID(current) != nil { throw errorProcessIdentityMismatch() }
        if let conflict = conflictingPort() { throw errorPortConflict(conflict) }

        let paths = instancePaths()
        try ServiceModulePrimitives.makeDirectories(startDirectories(paths))
        let log = logURL(paths)
        if !manager.fileExists(atPath: log.path) { manager.createFile(atPath: log.path, contents: nil, attributes: logFileAttributes) }
        let environmentAdditions = try prepareLaunch(paths, package: package)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: package.executablePath)
        process.arguments = arguments(for: paths, package: package)
        process.currentDirectoryURL = launchDirectory(paths)
        var environment = ProcessInfo.processInfo.environment
        for (key, value) in environmentAdditions { environment[key] = value }
        process.environment = environment
        if launchOutputToNullDevice {
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        } else {
            let logHandle = try FileHandle(forWritingTo: log)
            try logHandle.seekToEnd()
            process.standardOutput = logHandle
            process.standardError = logHandle
        }
        try process.run()
        let child = OwnedChildProcess(process: process, label: serviceName)
        ownedChild = child
        ownedPackage = package
        for _ in 0..<startupPollAttempts {
            let observed = status()
            if statusState(observed) == stateRunning { return observed }
            if !child.isRunningAndReapedIfExited() {
                ownedChild = nil
                ownedPackage = nil
                throw errorProcessFailed(startupFailureLogText(log))
            }
            usleep(50_000)
        }
        throw errorUnhealthy(startupTimeoutMessage(paths))
    }

    open func stop() throws -> Status {
        guard let child = ownedChild else { return status() }
        let observed = status()
        guard statusPID(observed) == child.processIdentifier, let executable = child.executablePath, let package = ownedPackage,
              ServiceModulePrimitives.canonicalPath(executable) == ServiceModulePrimitives.canonicalPath(package.executablePath),
              child.arguments == arguments(for: instancePaths(), package: package) else {
            throw errorProcessIdentityMismatch()
        }
        guard child.terminateAndWait(timeout: terminationTimeoutSeconds) else {
            throw errorUnhealthy(terminationFailureMessage)
        }
        if stopChecksListenerRelease, conflictingPort() != nil {
            throw errorUnhealthy(listenerReleaseFailureMessage)
        }
        ownedChild = nil
        ownedPackage = nil
        let result = status()
        if stopVerifiesFinalState {
            guard statusState(result) == stateStopped || statusState(result) == stateInstalled || statusState(result) == stateNotInstalled else {
                throw errorUnhealthy("\(serviceName) stopped, but provider status is \(statusHealth(result)).")
            }
        }
        return result
    }
}
