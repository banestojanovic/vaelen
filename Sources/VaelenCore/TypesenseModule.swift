import Foundation
import Darwin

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

public struct TypesensePackage: ManagedServicePackageInfo {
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
        try ServiceModulePrimitives.downloadFile(source: source, to: destination, arguments: ["-fL", "--connect-timeout", "15", "--max-time", "300", "--retry", "2", "--retry-max-time", "330"], makeFailure: { TypesenseModuleError.validationFailed("Typesense download failed.") })
    }
}

public struct TypesenseInstancePaths {
    public let instance: URL
    public let data: URL
    public let log: URL
}

public final class TypesenseModule: DownloadableServiceModule<TypesensePackage, TypesenseStatus, TypesenseState, TypesenseInstancePaths, TypesenseModuleError> {
    public static let defaultVersion = TypesenseManifest.official30_2.version
    public static let port = VaelenNetworkPorts.typesenseHTTP

    private let manifest: TypesenseManifest
    private let downloader: any TypesenseArtifactDownloader
    private let port: Int
    private let peeringPort: Int

    public init(layout: VaelenFilesystemLayout = .init(), manifest: TypesenseManifest = .official30_2, downloader: any TypesenseArtifactDownloader = SystemTypesenseArtifactDownloader(), port: Int = VaelenNetworkPorts.typesenseHTTP, peeringPort: Int = VaelenNetworkPorts.typesensePeering) {
        self.manifest = manifest
        self.downloader = downloader
        self.port = port
        self.peeringPort = peeringPort
        super.init(layout: layout)
    }

    public func installedVersions() -> [TypesensePackage] { installedVersionsInternal() }

    public override var serviceName: String { "Typesense" }
    public override var stagingPrefix: String { "typesense" }
    public override var manifestVersion: String { manifest.version }
    public override var packagesDirectoryURL: URL { layout.typesensePackagesDirectoryURL }
    public override var stateNotInstalled: TypesenseState { .notInstalled }
    public override var stateInstalled: TypesenseState { .installed }
    public override var stateStopped: TypesenseState { .stopped }
    public override var stateRunning: TypesenseState { .running }
    public override var stateUnhealthy: TypesenseState { .unhealthy }
    public override var stateConflict: TypesenseState { .conflict }
    public override var listenerReleaseFailureMessage: String { "Typesense exited, but its loopback listeners could not be confirmed released." }

    public override func validateManifest() throws {
        guard manifest.platform == "macos", manifest.architecture == "arm64", manifest.artifactSHA256.count == 64 else {
            throw TypesenseModuleError.validationFailed("Invalid Typesense package manifest.")
        }
    }

    public override func prepareInstall() throws {
        _ = try ensureAPIKey()
    }

    public override func isValidPackage(_ package: TypesensePackage) -> Bool {
        package.version == manifest.version && package.architecture == "arm64" && package.artifactSHA256 == manifest.artifactSHA256.lowercased() && manager.isExecutableFile(atPath: package.executablePath) && package.packagePath == layout.typesensePackagesDirectoryURL.appendingPathComponent(package.version).standardizedFileURL.path && ServiceModulePrimitives.canonicalPath(package.executablePath) == ServiceModulePrimitives.canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("typesense-server").path)
    }

    public override func stageArtifact(downloadDirectory: URL, stagingDirectory: URL) throws -> URL {
        let artifact = downloadDirectory.appendingPathComponent(manifest.artifactFile)
        try downloader.download(manifest.artifactURL, to: artifact)
        guard try ServiceModulePrimitives.sha256(of: artifact, makeFailure: { TypesenseModuleError.validationFailed("Could not verify the Typesense artifact checksum.") }) == manifest.artifactSHA256.lowercased() else {
            throw TypesenseModuleError.verificationFailed("Typesense SHA-256 did not match the official release checksum.")
        }
        let extract = Process()
        extract.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        extract.arguments = ["-xzf", artifact.path, "-C", stagingDirectory.path]
        extract.standardError = FileHandle.nullDevice
        try extract.run()
        extract.waitUntilExit()
        guard extract.terminationStatus == 0 else { throw TypesenseModuleError.validationFailed("Could not extract the verified Typesense release.") }
        let executable = stagingDirectory.appendingPathComponent("typesense-server")
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: executable.path)
        try validateExecutable(executable)
        return executable
    }

    public override func finalizeInstall(stagedExecutable: URL, stagingDirectory: URL) throws -> TypesensePackage {
        let final = layout.typesensePackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else { throw TypesenseModuleError.validationFailed("Typesense package directory already exists.") }
        let package = TypesensePackage(version: manifest.version, architecture: manifest.architecture, packagePath: final.path, executablePath: final.appendingPathComponent("typesense-server").path, source: manifest.artifactURL.absoluteString, artifactSHA256: manifest.artifactSHA256.lowercased(), license: manifest.license, installedAt: Date())
        let metadata = stagingDirectory.appendingPathComponent(".vaelen-package.json")
        try ServiceModulePrimitives.atomicWrite(package, to: metadata)
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: metadata.path)
        try manager.moveItem(at: stagingDirectory, to: final)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: final.path)
        return package
    }

    public override func instancePaths() -> TypesenseInstancePaths {
        let instance = layout.typesenseInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        return .init(instance: instance, data: instance.appendingPathComponent("data", isDirectory: true), log: layout.typesenseLogsDirectoryURL.appendingPathComponent("default.log"))
    }

    public override func arguments(for paths: TypesenseInstancePaths, package: TypesensePackage) -> [String] {
        ["--config=\(paths.instance.appendingPathComponent("typesense.ini").path)"]
    }

    public override func buildStatus(state: TypesenseState, health: String, package: TypesensePackage?, pid: Int32?) -> TypesenseStatus {
        let paths = instancePaths()
        return TypesenseStatus(state: state, health: health, installedVersion: package?.version, pid: pid, port: port, endpoint: "http://127.0.0.1:\(port)", dataDirectory: paths.data.path, executablePath: package?.executablePath ?? "", apiKey: package == nil ? "" : apiKey() ?? "")
    }

    public override func statusState(_ status: TypesenseStatus) -> TypesenseState { status.state }
    public override func statusPID(_ status: TypesenseStatus) -> Int32? { status.pid }
    public override func statusHealth(_ status: TypesenseStatus) -> String { status.health }
    public override func conflictingPort() -> Int? { [port, peeringPort].first { !ServiceModulePrimitives.isPortAvailable($0) } }
    public override func dataDirectoryExists(_ paths: TypesenseInstancePaths) -> Bool { manager.fileExists(atPath: paths.data.path) }
    public override func launchDirectory(_ paths: TypesenseInstancePaths) -> URL { paths.instance }
    public override func logURL(_ paths: TypesenseInstancePaths) -> URL { paths.log }
    public override func startDirectories(_ paths: TypesenseInstancePaths) -> [URL] { [paths.instance, paths.data, layout.typesenseLogsDirectoryURL] }

    public override func prepareLaunch(_ paths: TypesenseInstancePaths, package: TypesensePackage) throws -> [String: String] {
        let key = try ensureAPIKey()
        let config = paths.instance.appendingPathComponent("typesense.ini")
        let configuration = "[server]\napi-address = 127.0.0.1\napi-port = \(port)\npeering-address = 127.0.0.1\npeering-port = \(peeringPort)\napi-key = \(key)\ndata-dir = \(paths.data.path)\nlog-dir = \(layout.typesenseLogsDirectoryURL.path)\nenable-cors = true\n"
        try Data(configuration.utf8).write(to: config, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: config.path)
        return [:]
    }

    public override func healthReady() -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        return ServiceModulePrimitives.httpHealthReady(url: url) { data, statusCode in
            (200..<300).contains(statusCode) && (try? JSONSerialization.jsonObject(with: data) as? [String: Bool])?["ok"] == true
        }
    }

    public override func errorUnsupportedVersion(_ version: String) -> TypesenseModuleError { .unsupportedVersion(version) }
    public override func errorValidationFailed(_ message: String) -> TypesenseModuleError { .validationFailed(message) }
    public override func errorVerificationFailed(_ message: String) -> TypesenseModuleError { .verificationFailed(message) }
    public override func errorPackageMissing(_ version: String) -> TypesenseModuleError { .packageMissing(version) }
    public override func errorPortConflict(_ port: Int) -> TypesenseModuleError { .portConflict(port) }
    public override func errorProcessIdentityMismatch() -> TypesenseModuleError { .processIdentityMismatch }
    public override func errorProcessFailed(_ message: String) -> TypesenseModuleError { .processFailed(message) }
    public override func errorUnhealthy(_ message: String) -> TypesenseModuleError { .unhealthy(message) }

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
}
