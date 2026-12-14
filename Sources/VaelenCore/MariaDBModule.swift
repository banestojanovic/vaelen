import Foundation
import Darwin

public struct MariaDBBottle: Codable, Equatable, Sendable {
    public let formula: String
    public let version: String
    public let revision: Int
    public let repository: String
    public let sha256: String

    public var artifactURL: URL {
        URL(string: "https://ghcr.io/v2/homebrew/core/\(repository)/blobs/sha256:\(sha256)")!
    }

    public var formulaPath: String {
        "\(formula)/\(version)\(revision == 0 ? "" : "_\(revision)")"
    }

    public init(formula: String, version: String, revision: Int = 0, repository: String, sha256: String) {
        self.formula = formula
        self.version = version
        self.revision = revision
        self.repository = repository
        self.sha256 = sha256
    }
}

public struct MariaDBManifest: Codable, Equatable, Sendable {
    public let version: String
    public let minimumMacOS: String
    public let bottles: [MariaDBBottle]

    public static let official11_8_9 = MariaDBManifest(
        version: "11.8.9",
        minimumMacOS: "15.0",
        bottles: [
            MariaDBBottle(formula: "mariadb@11.8", version: "11.8.9", revision: 1, repository: "mariadb/11.8", sha256: "3529e71e2ac9f448fca625e2a07ba809294edccf0bec095dff8721a1a830bb98"),
            MariaDBBottle(formula: "openssl@4", version: "4.1.0", repository: "openssl/4", sha256: "6fcbad388ef13f6f9481e91676e2ec1b49f0a3dbd473e838297a3c8850283978"),
            MariaDBBottle(formula: "pcre2", version: "10.49", repository: "pcre2", sha256: "0ec47d18c50f5770db2b3f07b5b85644284cc6ee8e07e23b11d2727e95932b77")
        ]
    )

    public init(version: String, minimumMacOS: String, bottles: [MariaDBBottle]) {
        self.version = version
        self.minimumMacOS = minimumMacOS
        self.bottles = bottles
    }
}

public struct MariaDBPackage: Codable, Equatable, Sendable {
    public let version: String
    public let architecture: String
    public let packagePath: String
    public let serverPath: String
    public let clientPath: String
    public let adminPath: String
    public let source: String
    public let artifactSHA256: [String: String]
    public let license: String
    public let installedAt: Date
}

extension MariaDBPackage: ManagedServicePackageInfo {
    public var executablePath: String { serverPath }
}

public enum MariaDBState: String, Codable, Sendable {
    case notInstalled
    case installed
    case stopped
    case running
    case unhealthy
    case conflict
}

public struct MariaDBStatus: Codable, Equatable, Sendable {
    public let state: MariaDBState
    public let health: String
    public let installedVersion: String?
    public let pid: Int32?
    public let port: Int
    public let endpoint: String
    public let dataDirectory: String
    public let logPath: String
    public let executablePath: String

    public init(state: MariaDBState, health: String, installedVersion: String?, pid: Int32?, port: Int, endpoint: String, dataDirectory: String, logPath: String, executablePath: String) {
        self.state = state
        self.health = health
        self.installedVersion = installedVersion
        self.pid = pid
        self.port = port
        self.endpoint = endpoint
        self.dataDirectory = dataDirectory
        self.logPath = logPath
        self.executablePath = executablePath
    }
}

public enum MariaDBModuleError: Error, Equatable, Sendable {
    case unsupportedVersion(String)
    case unsupportedSystem(String)
    case verificationFailed(String)
    case validationFailed(String)
    case packageMissing(String)
    case partialInitialization
    case portConflict(Int)
    case processIdentityMismatch
    case processFailed(String)
    case unhealthy(String)
}

public protocol MariaDBArtifactDownloader: Sendable {
    func download(_ source: URL, repository: String, to destination: URL) throws
}

private final class MariaDBHTTPResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<(Data, HTTPURLResponse), Error>?

    func set(_ value: Result<(Data, HTTPURLResponse), Error>) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> Result<(Data, HTTPURLResponse), Error>? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class MariaDBDownloadResult: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Result<HTTPURLResponse, Error>?

    func set(_ value: Result<HTTPURLResponse, Error>) {
        lock.lock()
        self.value = value
        lock.unlock()
    }

    func get() -> Result<HTTPURLResponse, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

public struct SystemMariaDBArtifactDownloader: MariaDBArtifactDownloader {
    public init() {}

    public func download(_ source: URL, repository: String, to destination: URL) throws {
        if source.isFileURL {
            try FileManager.default.copyItem(at: source, to: destination)
            return
        }
        let token = try registryToken(repository: repository)
        var request = URLRequest(url: source)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 45
        configuration.timeoutIntervalForResource = 300
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let result = MariaDBDownloadResult()
        let semaphore = DispatchSemaphore(value: 0)
        session.downloadTask(with: request) { file, response, error in
            if let error {
                result.set(.failure(error))
            } else if let file, let response = response as? HTTPURLResponse {
                if (200..<300).contains(response.statusCode) {
                    do {
                        try FileManager.default.moveItem(at: file, to: destination)
                        result.set(.success(response))
                    } catch {
                        result.set(.failure(error))
                    }
                } else {
                    result.set(.success(response))
                }
            } else {
                result.set(.failure(MariaDBModuleError.validationFailed("The MariaDB package registry returned no artifact.")))
            }
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + 305) == .success, let response = result.get() else {
            throw MariaDBModuleError.validationFailed("The MariaDB package download timed out.")
        }
        let http = try response.get()
        guard (200..<300).contains(http.statusCode) else {
            throw MariaDBModuleError.validationFailed("The MariaDB package registry returned HTTP \(http.statusCode).")
        }
    }

    private func registryToken(repository: String) throws -> String {
        var components = URLComponents(string: "https://ghcr.io/token")!
        components.queryItems = [
            URLQueryItem(name: "service", value: "ghcr.io"),
            URLQueryItem(name: "scope", value: "repository:homebrew/core/\(repository):pull")
        ]
        var request = URLRequest(url: components.url!)
        request.timeoutInterval = 15
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let result = MariaDBHTTPResult()
        let semaphore = DispatchSemaphore(value: 0)
        session.dataTask(with: request) { data, response, error in
            if let error {
                result.set(.failure(error))
            } else if let data, let response = response as? HTTPURLResponse {
                result.set(.success((data, response)))
            } else {
                result.set(.failure(MariaDBModuleError.validationFailed("The MariaDB package registry did not issue a download token.")))
            }
            semaphore.signal()
        }.resume()
        guard semaphore.wait(timeout: .now() + .seconds(20)) == .success, let response = result.get() else {
            throw MariaDBModuleError.validationFailed("The MariaDB package registry token request timed out.")
        }
        let (data, http) = try response.get()
        guard (200..<300).contains(http.statusCode),
              let payload = try? JSONSerialization.jsonObject(with: data) as? [String: String],
              let token = payload["token"] ?? payload["access_token"] else {
            throw MariaDBModuleError.validationFailed("The MariaDB package registry did not return a valid download token.")
        }
        return token
    }
}

public struct MariaDBInstancePaths {
    public let instance: URL
    public let data: URL
    public let initializedMarker: URL
    public let socket: URL
    public let log: URL
    public let pid: URL
}

public final class MariaDBModule: DownloadableServiceModule<MariaDBPackage, MariaDBStatus, MariaDBState, MariaDBInstancePaths, MariaDBModuleError> {
    public static let defaultVersion = MariaDBManifest.official11_8_9.version
    public static let port = VaelenNetworkPorts.mariaDB

    private let manifest: MariaDBManifest
    private let downloader: any MariaDBArtifactDownloader
    private let port: Int

    public init(layout: VaelenFilesystemLayout = .init(), manifest: MariaDBManifest = .official11_8_9, downloader: any MariaDBArtifactDownloader = SystemMariaDBArtifactDownloader(), port: Int = VaelenNetworkPorts.mariaDB) {
        self.manifest = manifest
        self.downloader = downloader
        self.port = port
        super.init(layout: layout)
    }

    public func installedVersions() -> [MariaDBPackage] { installedVersionsInternal() }

    public override func availableVersions() -> [String] {
        guard systemSupportsManifest() else { return [] }
        return [manifest.version]
    }

    public override func install(requestedVersion: String) throws -> MariaDBPackage {
        lock.lock()
        defer { lock.unlock() }
        guard systemSupportsManifest() else { throw MariaDBModuleError.unsupportedSystem(manifest.minimumMacOS) }
        return try super.install(requestedVersion: requestedVersion)
    }

    public override func start() throws -> MariaDBStatus {
        lock.lock()
        defer { lock.unlock() }
        guard systemSupportsManifest() else { throw MariaDBModuleError.unsupportedSystem(manifest.minimumMacOS) }
        return try super.start()
    }

    public override func stop() throws -> MariaDBStatus {
        lock.lock()
        defer { lock.unlock() }
        return try super.stop()
    }

    public override func status() -> MariaDBStatus {
        lock.lock()
        defer { lock.unlock() }
        return super.status()
    }

    public override func remove(requestedVersion: String) throws -> [MariaDBPackage] {
        lock.lock()
        defer { lock.unlock() }
        guard let package = installedVersions().first(where: { $0.version == requestedVersion }),
              package.packagePath == layout.mariaDBPackagesDirectoryURL.appendingPathComponent(requestedVersion, isDirectory: true).standardizedFileURL.path else {
            throw MariaDBModuleError.packageMissing(requestedVersion)
        }
        let observed = status()
        guard observed.state == .installed || observed.state == .stopped else {
            throw MariaDBModuleError.processIdentityMismatch
        }
        let root = URL(fileURLWithPath: package.packagePath, isDirectory: true)
        try makePackageRemovable(at: root)
        try manager.removeItem(at: root)
        return installedVersions()
    }

    public override var serviceName: String { "MariaDB" }
    public override var stagingPrefix: String { "mariadb" }
    public override var manifestVersion: String { manifest.version }
    public override var packagesDirectoryURL: URL { layout.mariaDBPackagesDirectoryURL }
    public override var stateNotInstalled: MariaDBState { .notInstalled }
    public override var stateInstalled: MariaDBState { .installed }
    public override var stateStopped: MariaDBState { .stopped }
    public override var stateRunning: MariaDBState { .running }
    public override var stateUnhealthy: MariaDBState { .unhealthy }
    public override var stateConflict: MariaDBState { .conflict }
    public override var startupPollAttempts: Int { 300 }
    public override var terminationTimeoutSeconds: TimeInterval { 15 }
    public override var terminationFailureMessage: String { "The owned MariaDB process did not exit after graceful termination; ownership was retained for retry." }

    public override func extraIdentityFailureHealth() -> String? {
        ownedChild?.hasLiveOwnedDescendants == true ? "server-exited-children-running" : nil
    }

    public override func validateManifest() throws {
        guard manifest.bottles.count == 3, manifest.bottles.allSatisfy({ $0.sha256.count == 64 && !$0.repository.isEmpty }) else {
            throw MariaDBModuleError.validationFailed("The MariaDB package manifest is incomplete.")
        }
    }

    public override func isValidPackage(_ package: MariaDBPackage) -> Bool {
        package.version == manifest.version &&
            package.architecture == "arm64" &&
            package.artifactSHA256 == Dictionary(uniqueKeysWithValues: manifest.bottles.map { ($0.formula, $0.sha256.lowercased()) }) &&
            package.packagePath == layout.mariaDBPackagesDirectoryURL.resolvingSymlinksInPath().appendingPathComponent(package.version).standardizedFileURL.path &&
            manager.isExecutableFile(atPath: package.serverPath) &&
            manager.isExecutableFile(atPath: package.clientPath) &&
            manager.isExecutableFile(atPath: package.adminPath) &&
            ServiceModulePrimitives.canonicalPath(package.serverPath) == ServiceModulePrimitives.canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("bin/mariadbd").path)
    }

    public override func stageArtifact(downloadDirectory: URL, stagingDirectory: URL) throws -> URL {
        let unpacked = stagingDirectory.appendingPathComponent("unpacked", isDirectory: true)
        let packageRoot = stagingDirectory.appendingPathComponent(manifest.version, isDirectory: true)
        try ServiceModulePrimitives.makeDirectories([unpacked, packageRoot])
        for bottle in manifest.bottles {
            let archive = downloadDirectory.appendingPathComponent("\(bottle.formula)-\(bottle.version).tar.gz")
            try downloader.download(bottle.artifactURL, repository: bottle.repository, to: archive)
            guard try ServiceModulePrimitives.sha256(of: archive, makeFailure: { MariaDBModuleError.verificationFailed("The MariaDB package checksum could not be computed.") }) == bottle.sha256.lowercased() else {
                throw MariaDBModuleError.verificationFailed("The \(bottle.formula) package checksum did not match its pinned release digest.")
            }
            try extract(archive, to: unpacked)
        }

        let serverBottle = manifest.bottles[0]
        let serverRoot = unpacked.appendingPathComponent(serverBottle.formulaPath, isDirectory: true)
        guard manager.fileExists(atPath: serverRoot.appendingPathComponent("bin/mariadbd").path),
              manager.fileExists(atPath: serverRoot.appendingPathComponent("COPYING").path) else {
            throw MariaDBModuleError.validationFailed("The MariaDB bottle contents did not match the pinned layout.")
        }
        try copyContents(of: serverRoot, to: packageRoot)
        let opensslRoot = unpacked.appendingPathComponent(manifest.bottles[1].formulaPath, isDirectory: true)
        let pcreRoot = unpacked.appendingPathComponent(manifest.bottles[2].formulaPath, isDirectory: true)
        try bundleRuntimeLibraries(from: opensslRoot, names: ["libssl.4.dylib", "libcrypto.4.dylib"], into: packageRoot)
        try bundleRuntimeLibraries(from: pcreRoot, names: ["libpcre2-8.0.dylib", "libpcre2-posix.3.dylib"], into: packageRoot)
        try bundleLicense(opensslRoot.appendingPathComponent("LICENSE.txt"), named: "OpenSSL-LICENSE.txt", into: packageRoot)
        try bundleLicense(pcreRoot.appendingPathComponent("COPYING"), named: "PCRE2-COPYING", into: packageRoot)
        try relocateAndPruneMachOFiles(in: packageRoot)
        try validateRuntime(packageRoot)
        return packageRoot.appendingPathComponent("bin/mariadbd")
    }

    public override func finalizeInstall(stagedExecutable: URL, stagingDirectory: URL) throws -> MariaDBPackage {
        let final = layout.mariaDBPackagesDirectoryURL.resolvingSymlinksInPath().appendingPathComponent(manifest.version, isDirectory: true).standardizedFileURL
        guard !manager.fileExists(atPath: final.path) else { throw MariaDBModuleError.validationFailed("The MariaDB package directory already exists.") }
        try manager.moveItem(at: stagingDirectory.appendingPathComponent(manifest.version, isDirectory: true), to: final)
        let package = MariaDBPackage(
            version: manifest.version,
            architecture: "arm64",
            packagePath: final.path,
            serverPath: final.appendingPathComponent("bin/mariadbd").path,
            clientPath: final.appendingPathComponent("bin/mariadb").path,
            adminPath: final.appendingPathComponent("bin/mariadb-admin").path,
            source: "https://github.com/Homebrew/homebrew-core/commit/3096a170a7495cedcf1a47f0d75a2d4df238a845",
            artifactSHA256: Dictionary(uniqueKeysWithValues: manifest.bottles.map { ($0.formula, $0.sha256.lowercased()) }),
            license: "GPL-2.0-only",
            installedAt: Date()
        )
        try ServiceModulePrimitives.atomicWrite(package, to: final.appendingPathComponent(".vaelen-package.json"))
        return package
    }

    public override func instancePaths() -> MariaDBInstancePaths {
        let instance = layout.mariaDBInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        let data = instance.appendingPathComponent("data", isDirectory: true)
        return MariaDBInstancePaths(
            instance: instance,
            data: data,
            initializedMarker: data.appendingPathComponent("mysql", isDirectory: true),
            socket: layout.rootURL.appendingPathComponent("runtime/sockets/mariadb/default.sock"),
            log: layout.mariaDBLogsDirectoryURL.appendingPathComponent("default.log"),
            pid: instance.appendingPathComponent("mariadbd.pid")
        )
    }

    public override func arguments(for paths: MariaDBInstancePaths, package: MariaDBPackage) -> [String] {
        [
            "--no-defaults",
            "--basedir=\(package.packagePath)",
            "--datadir=\(paths.data.path)",
            "--plugin-dir=\(URL(fileURLWithPath: package.packagePath).appendingPathComponent("lib/plugin").path)",
            "--socket=\(paths.socket.path)",
            "--pid-file=\(paths.pid.path)",
            "--log-error=\(paths.log.path)",
            "--bind-address=127.0.0.1",
            "--port=\(port)"
        ]
    }

    public override func buildStatus(state: MariaDBState, health: String, package: MariaDBPackage?, pid: Int32?) -> MariaDBStatus {
        let paths = instancePaths()
        return MariaDBStatus(
            state: state,
            health: health,
            installedVersion: package?.version,
            pid: pid,
            port: port,
            endpoint: "127.0.0.1:\(port)",
            dataDirectory: paths.data.path,
            logPath: paths.log.path,
            executablePath: package?.serverPath ?? ""
        )
    }

    public override func statusState(_ status: MariaDBStatus) -> MariaDBState { status.state }
    public override func statusPID(_ status: MariaDBStatus) -> Int32? { status.pid }
    public override func statusHealth(_ status: MariaDBStatus) -> String { status.health }
    public override func conflictingPort() -> Int? { ServiceModulePrimitives.isPortAvailable(port) ? nil : port }
    public override func dataDirectoryExists(_ paths: MariaDBInstancePaths) -> Bool { manager.fileExists(atPath: paths.initializedMarker.path) }
    public override func launchDirectory(_ paths: MariaDBInstancePaths) -> URL { paths.instance }
    public override func logURL(_ paths: MariaDBInstancePaths) -> URL { paths.log }
    public override func startDirectories(_ paths: MariaDBInstancePaths) -> [URL] {
        [paths.instance, layout.mariaDBLogsDirectoryURL, paths.socket.deletingLastPathComponent()]
    }

    public override func prepareLaunch(_ paths: MariaDBInstancePaths, package: MariaDBPackage) throws -> [String: String] {
        try initializeIfNeeded(package: package, paths: paths)
        return [:]
    }

    public override func healthReady() -> Bool {
        guard let ownedPackage else { return false }
        return pingService(package: ownedPackage, paths: instancePaths())
    }

    public override func errorUnsupportedVersion(_ version: String) -> MariaDBModuleError { .unsupportedVersion(version) }
    public override func errorValidationFailed(_ message: String) -> MariaDBModuleError { .validationFailed(message) }
    public override func errorVerificationFailed(_ message: String) -> MariaDBModuleError { .verificationFailed(message) }
    public override func errorPackageMissing(_ version: String) -> MariaDBModuleError { .packageMissing(version) }
    public override func errorPortConflict(_ port: Int) -> MariaDBModuleError { .portConflict(port) }
    public override func errorProcessIdentityMismatch() -> MariaDBModuleError { .processIdentityMismatch }
    public override func errorProcessFailed(_ message: String) -> MariaDBModuleError { .processFailed(message) }
    public override func errorUnhealthy(_ message: String) -> MariaDBModuleError { .unhealthy(message) }

    private func initializeIfNeeded(package: MariaDBPackage, paths: MariaDBInstancePaths) throws {
        if manager.fileExists(atPath: paths.initializedMarker.path) { return }
        let contents = (try? manager.contentsOfDirectory(atPath: paths.data.path)) ?? []
        guard contents.isEmpty else { throw MariaDBModuleError.partialInitialization }
        let initializer = URL(fileURLWithPath: package.packagePath).appendingPathComponent("bin/mariadb-install-db")
        let output = try runTool(initializer, arguments: [
            "--no-defaults",
            "--basedir=\(package.packagePath)",
            "--datadir=\(paths.data.path)",
            "--auth-root-authentication-method=normal",
            "--skip-test-db"
        ], timeout: 120)
        guard output.status == 0, manager.fileExists(atPath: paths.initializedMarker.path) else {
            throw MariaDBModuleError.processFailed(output.text.isEmpty ? "MariaDB could not initialize its new data directory." : output.text)
        }
    }

    private func pingService(package: MariaDBPackage, paths: MariaDBInstancePaths) -> Bool {
        let result = try? runTool(URL(fileURLWithPath: package.adminPath), arguments: [
            "--no-defaults",
            "--connect-timeout=1",
            "--protocol=socket",
            "--socket=\(paths.socket.path)",
            "--user=root",
            "--password=",
            "ping"
        ], timeout: 2)
        return result?.status == 0
    }

    private func systemSupportsManifest() -> Bool {
        #if arch(arm64)
        let required = manifest.minimumMacOS.split(separator: ".").compactMap { Int($0) }
        guard required.count >= 2 else { return false }
        let current = ProcessInfo.processInfo.operatingSystemVersion
        return current.majorVersion > required[0] || (current.majorVersion == required[0] && current.minorVersion >= required[1])
        #else
        return false
        #endif
    }

    private func bundleRuntimeLibraries(from root: URL, names: [String], into packageRoot: URL) throws {
        let destination = packageRoot.appendingPathComponent("lib/runtime", isDirectory: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        for name in names {
            let source = root.appendingPathComponent("lib", isDirectory: true).appendingPathComponent(name)
            let resolved = source.resolvingSymlinksInPath().standardizedFileURL
            guard manager.fileExists(atPath: resolved.path) else { throw MariaDBModuleError.validationFailed("A required MariaDB runtime library is missing: \(name).") }
            let target = destination.appendingPathComponent(name)
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
            try manager.copyItem(at: resolved, to: target)
            guard manager.fileExists(atPath: target.path) else { throw MariaDBModuleError.validationFailed("A required MariaDB runtime library could not be placed in the package: \(name).") }
        }
    }

    private func bundleLicense(_ source: URL, named name: String, into packageRoot: URL) throws {
        guard manager.fileExists(atPath: source.path) else { throw MariaDBModuleError.validationFailed("A required third-party license file is missing: \(name).") }
        let destination = packageRoot.appendingPathComponent("licenses", isDirectory: true)
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        try manager.copyItem(at: source, to: destination.appendingPathComponent(name))
    }

    private func relocateAndPruneMachOFiles(in packageRoot: URL) throws {
        let required = Set(["bin/mariadbd", "bin/mariadb", "bin/mariadb-admin", "bin/mariadb-dump", "bin/my_print_defaults", "lib/runtime/libssl.4.dylib", "lib/runtime/libcrypto.4.dylib", "lib/runtime/libpcre2-8.0.dylib", "lib/runtime/libpcre2-posix.3.dylib"])
        let enumerator = manager.enumerator(at: packageRoot, includingPropertiesForKeys: [.isSymbolicLinkKey])
        let files = (enumerator?.allObjects as? [URL] ?? []).filter { url in
            (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) != true
        }
        for file in files {
            let relative = file.pathComponents.dropFirst(packageRoot.pathComponents.count).joined(separator: "/")
            let runtimeLibrary = file.deletingLastPathComponent().standardizedFileURL == packageRoot.appendingPathComponent("lib/runtime", isDirectory: true).standardizedFileURL
            guard hasSupportedMachOHeader(file) else { continue }
            let output = try runTool(URL(fileURLWithPath: "/usr/bin/otool"), arguments: ["-L", file.path], timeout: 5)
            guard output.status == 0 else { throw MariaDBModuleError.validationFailed("A MariaDB executable could not be inspected for dependencies.") }
            let dependencies = output.text.split(whereSeparator: \.isNewline).dropFirst().compactMap { line -> String? in
                let value = line.trimmingCharacters(in: .whitespaces)
                return value.isEmpty ? nil : String(value.split(separator: " ").first ?? "")
            }
            var changes: [(String, String)] = []
            var unsupportedDependency: String?
            for dependency in dependencies where dependency.contains("HOMEBREW") || dependency.contains("/opt/homebrew/") {
                guard let target = bundledTarget(for: dependency, packageRoot: packageRoot), manager.fileExists(atPath: target.path) else {
                    unsupportedDependency = dependency
                    break
                }
                changes.append((dependency, "@loader_path/\(relativePath(from: file.deletingLastPathComponent(), to: target))"))
            }
            if let unsupportedDependency {
                guard !runtimeLibrary && !required.contains(relative) else { throw MariaDBModuleError.validationFailed("A required MariaDB package file depends on an unbundled library: \(relative) -> \(unsupportedDependency).") }
                try manager.removeItem(at: file)
                continue
            }
            for (old, new) in changes { try rewriteMachODependency(file, old: old, new: new) }
            if !changes.isEmpty {
                let signature = try runTool(URL(fileURLWithPath: "/usr/bin/codesign"), arguments: ["--force", "--sign", "-", "--timestamp=none", file.path], timeout: 10)
                guard signature.status == 0 else { throw MariaDBModuleError.validationFailed("A bundled MariaDB executable could not be signed after relocation.") }
            }
        }

        for path in [".brew", ".bottle", "bin/mariadbd-safe", "bin/mysql.server", "bin/mysql_install_db"] {
            let target = packageRoot.appendingPathComponent(path)
            if manager.fileExists(atPath: target.path) { try manager.removeItem(at: target) }
        }
        let installer = packageRoot.appendingPathComponent("bin/mariadb-install-db")
        if manager.fileExists(atPath: installer.path), let text = try? String(contentsOf: installer, encoding: .utf8) {
            let basedir = "basedir=\"@@HOMEBREW_CELLAR@@/mariadb@11.8/11.8.9_1\""
            let portable = "basedir=\"$(CDPATH= cd -- \"$(dirname -- \"$0\")/..\" && pwd)\""
            let relocated = text.replacingOccurrences(of: basedir, with: portable).replacingOccurrences(of: "@@HOMEBREW_PREFIX@@/var/mysql", with: "$basedir/var/mysql")
            try Data(relocated.utf8).write(to: installer, options: .atomic)
        }
        try manager.createSymbolicLink(at: packageRoot.appendingPathComponent("bin/mysql_install_db"), withDestinationURL: URL(fileURLWithPath: "mariadb-install-db"))
    }

    private func hasSupportedMachOHeader(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
        defer { try? handle.close() }
        guard let bytes = try? handle.read(upToCount: 4), bytes.count == 4 else { return false }
        return bytes == Data([0xcf, 0xfa, 0xed, 0xfe])
    }

    private func bundledTarget(for dependency: String, packageRoot: URL) -> URL? {
        let runtime = packageRoot.appendingPathComponent("lib/runtime", isDirectory: true)
        if dependency.contains("openssl@4/") && dependency.contains("/lib/") { return runtime.appendingPathComponent(URL(fileURLWithPath: dependency).lastPathComponent) }
        if dependency.contains("pcre2/") && dependency.contains("/lib/") { return runtime.appendingPathComponent(URL(fileURLWithPath: dependency).lastPathComponent) }
        if dependency.contains("mariadb@11.8/11.8.9_1/lib/") || dependency.contains("/opt/mariadb@11.8/lib/") {
            guard let range = dependency.range(of: "/lib/") else { return nil }
            return packageRoot.appendingPathComponent("lib/\(dependency[range.upperBound...])")
        }
        return nil
    }

    private func relativePath(from base: URL, to target: URL) -> String {
        let sourceComponents = base.standardizedFileURL.pathComponents
        let targetComponents = target.standardizedFileURL.pathComponents
        var common = 0
        while common < sourceComponents.count && common < targetComponents.count && sourceComponents[common] == targetComponents[common] { common += 1 }
        return (Array(repeating: "..", count: sourceComponents.count - common) + targetComponents.dropFirst(common)).joined(separator: "/")
    }

    private func rewriteMachODependency(_ file: URL, old: String, new: String) throws {
        var data = try Data(contentsOf: file)
        guard data.count >= 32, data[0] == 0xcf, data[1] == 0xfa, data[2] == 0xed, data[3] == 0xfe else {
            throw MariaDBModuleError.validationFailed("A bundled MariaDB file has an unsupported Mach-O format.")
        }
        let commandCount = Int(readUInt32(data, at: 16))
        let commandBytes = Int(readUInt32(data, at: 20))
        var cursor = 32
        let commandEnd = cursor + commandBytes
        var replaced = false
        for _ in 0..<commandCount {
            guard cursor + 8 <= commandEnd else { throw MariaDBModuleError.validationFailed("A MariaDB Mach-O load command is malformed.") }
            let command = readUInt32(data, at: cursor)
            let size = Int(readUInt32(data, at: cursor + 4))
            guard size >= 8, cursor + size <= commandEnd else { throw MariaDBModuleError.validationFailed("A MariaDB Mach-O load command is malformed.") }
            if [0x0000000c, 0x0000000d, 0x00000018, 0x80000018, 0x0000001f, 0x8000001f, 0x00000023, 0x80000023, 0x00000020].contains(command), size >= 24 {
                let nameOffset = Int(readUInt32(data, at: cursor + 8))
                let start = cursor + nameOffset
                guard nameOffset >= 8, start < cursor + size else { throw MariaDBModuleError.validationFailed("A MariaDB Mach-O dependency name is malformed.") }
                let end = data[start..<(cursor + size)].firstIndex(of: 0) ?? (cursor + size)
                let current = String(decoding: data[start..<end], as: UTF8.self)
                if current == old {
                    let replacement = Array(new.utf8) + [0]
                    guard replacement.count <= cursor + size - start else { throw MariaDBModuleError.validationFailed("A MariaDB library path could not be relocated safely.") }
                    data.replaceSubrange(start..<(cursor + size), with: replacement + Array(repeating: 0, count: cursor + size - start - replacement.count))
                    replaced = true
                }
            }
            cursor += size
        }
        guard replaced else { throw MariaDBModuleError.validationFailed("A MariaDB library reference changed while the package was being relocated.") }
        try data.write(to: file, options: .atomic)
    }

    private func readUInt32(_ data: Data, at offset: Int) -> UInt32 {
        UInt32(data[offset]) | UInt32(data[offset + 1]) << 8 | UInt32(data[offset + 2]) << 16 | UInt32(data[offset + 3]) << 24
    }

    private func validateRuntime(_ packageRoot: URL) throws {
        for library in ["libssl.4.dylib", "libcrypto.4.dylib", "libpcre2-8.0.dylib", "libpcre2-posix.3.dylib"] {
            guard manager.isReadableFile(atPath: packageRoot.appendingPathComponent("lib/runtime/\(library)").path) else {
                let found = (try? manager.contentsOfDirectory(atPath: packageRoot.appendingPathComponent("lib/runtime").path))?.joined(separator: ", ") ?? "directory missing"
                throw MariaDBModuleError.validationFailed("A bundled MariaDB runtime library is unreadable: \(library). Found: \(found).")
            }
        }
        for path in ["bin/mariadbd", "bin/mariadb", "bin/mariadb-admin", "bin/mariadb-dump", "bin/my_print_defaults", "bin/mariadb-install-db"] {
            guard manager.isExecutableFile(atPath: packageRoot.appendingPathComponent(path).path) else {
                throw MariaDBModuleError.validationFailed("A required MariaDB executable is missing: \(path).")
            }
        }
        for path in ["bin/mariadbd", "bin/mariadb", "bin/mariadb-admin"] {
            let executable = packageRoot.appendingPathComponent(path)
            let output = try runTool(executable, arguments: ["--version"], timeout: 5)
            guard output.status == 0, output.text.contains(manifest.version), output.text.contains("MariaDB") else {
                throw MariaDBModuleError.validationFailed("The MariaDB executable did not report version \(manifest.version). Exit \(output.status): \(output.text.suffix(1200))")
            }
            let dependencies = try runTool(URL(fileURLWithPath: "/usr/bin/otool"), arguments: ["-L", executable.path], timeout: 5)
            guard dependencies.status == 0, !dependencies.text.contains("@@HOMEBREW_") && !dependencies.text.contains("/opt/homebrew/") else {
                throw MariaDBModuleError.validationFailed("The MariaDB runtime still contains an external package-manager library path.")
            }
        }
    }

    private func extract(_ archive: URL, to directory: URL) throws {
        let result = try runTool(URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-xzf", archive.path, "-C", directory.path, "--no-same-owner"], timeout: 120)
        guard result.status == 0 else { throw MariaDBModuleError.validationFailed("A verified MariaDB package archive could not be extracted.") }
    }

    private func copyContents(of source: URL, to destination: URL) throws {
        for entry in try manager.contentsOfDirectory(at: source, includingPropertiesForKeys: nil) {
            try manager.copyItem(at: entry, to: destination.appendingPathComponent(entry.lastPathComponent))
        }
    }

    private func runTool(_ executable: URL, arguments: [String], timeout: TimeInterval) throws -> (status: Int32, text: String) {
        let outputURL = manager.temporaryDirectory.appendingPathComponent("vaelen-tool-\(UUID().uuidString).log")
        guard manager.createFile(atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
            throw MariaDBModuleError.validationFailed("A MariaDB package tool could not create a private output file.")
        }
        defer { try? manager.removeItem(at: outputURL) }
        let output = try FileHandle(forWritingTo: outputURL)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning && Date() < deadline { usleep(20_000) }
        if process.isRunning {
            process.terminate()
            let terminationDeadline = Date().addingTimeInterval(1)
            while process.isRunning && Date() < terminationDeadline { usleep(20_000) }
            if process.isRunning { _ = kill(process.processIdentifier, SIGKILL) }
            process.waitUntilExit()
            try? output.close()
            return (-1, "\(executable.lastPathComponent) timed out.")
        }
        process.waitUntilExit()
        try output.close()
        let data = (try? Data(contentsOf: outputURL)) ?? Data()
        return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
    }

    private func makePackageRemovable(at root: URL) throws {
        guard root.standardizedFileURL.deletingLastPathComponent() == layout.mariaDBPackagesDirectoryURL.standardizedFileURL,
              (try root.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true else {
            throw MariaDBModuleError.validationFailed("MariaDB package ownership could not be verified; no files were removed.")
        }
        let urls = [root] + ((manager.enumerator(at: root, includingPropertiesForKeys: [.isSymbolicLinkKey])?.allObjects as? [URL]) ?? [])
        for url in urls.reversed() where (try url.resourceValues(forKeys: [.isSymbolicLinkKey])).isSymbolicLink != true {
            try manager.setAttributes([.posixPermissions: 0o700], ofItemAtPath: url.path)
        }
    }
}
