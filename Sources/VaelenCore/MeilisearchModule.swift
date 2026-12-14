import Foundation
import Darwin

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

public struct MeilisearchPackage: ManagedServicePackageInfo {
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
        try ServiceModulePrimitives.downloadFile(source: source, to: destination, arguments: ["-fL", "--retry", "2"], makeFailure: { MeilisearchModuleError.validationFailed("Meilisearch download failed.") })
    }
}

public struct MeilisearchInstancePaths {
    let instance: URL
    let data: URL
    let log: URL
}

public final class MeilisearchModule: DownloadableServiceModule<MeilisearchPackage, MeilisearchStatus, MeilisearchState, MeilisearchInstancePaths, MeilisearchModuleError> {
    public static let defaultVersion = MeilisearchManifest.official1_56_0.version
    public static let port = VaelenNetworkPorts.meilisearchHTTP

    private let manifest: MeilisearchManifest
    private let downloader: any MeilisearchArtifactDownloader
    private let port: Int

    public init(layout: VaelenFilesystemLayout = .init(), manifest: MeilisearchManifest = .official1_56_0, downloader: any MeilisearchArtifactDownloader = SystemMeilisearchArtifactDownloader(), port: Int = VaelenNetworkPorts.meilisearchHTTP) {
        self.manifest = manifest
        self.downloader = downloader
        self.port = port
        super.init(layout: layout)
    }

    public func installedVersions() -> [MeilisearchPackage] { installedVersionsInternal() }

    public override var serviceName: String { "Meilisearch" }
    public override var stagingPrefix: String { "meilisearch" }
    public override var manifestVersion: String { manifest.version }
    public override var packagesDirectoryURL: URL { layout.meilisearchPackagesDirectoryURL }
    public override var stateNotInstalled: MeilisearchState { .notInstalled }
    public override var stateInstalled: MeilisearchState { .installed }
    public override var stateStopped: MeilisearchState { .stopped }
    public override var stateRunning: MeilisearchState { .running }
    public override var stateUnhealthy: MeilisearchState { .unhealthy }
    public override var stateConflict: MeilisearchState { .conflict }

    public override func validateManifest() throws {
        guard manifest.platform == "macos", manifest.architecture == "arm64", manifest.artifactSHA256.count == 64 else {
            throw MeilisearchModuleError.validationFailed("Invalid Meilisearch package manifest.")
        }
    }

    public override func isValidPackage(_ package: MeilisearchPackage) -> Bool {
        package.version == manifest.version && package.architecture == "arm64" && package.artifactSHA256 == manifest.artifactSHA256.lowercased() && manager.isExecutableFile(atPath: package.executablePath) && package.packagePath == layout.meilisearchPackagesDirectoryURL.appendingPathComponent(package.version).standardizedFileURL.path && ServiceModulePrimitives.canonicalPath(package.executablePath) == ServiceModulePrimitives.canonicalPath(URL(fileURLWithPath: package.packagePath).appendingPathComponent("meilisearch").path)
    }

    public override func stageArtifact(downloadDirectory: URL, stagingDirectory: URL) throws -> URL {
        let artifact = downloadDirectory.appendingPathComponent(manifest.artifactFile)
        try downloader.download(manifest.artifactURL, to: artifact)
        guard try ServiceModulePrimitives.sha256(of: artifact, makeFailure: { MeilisearchModuleError.validationFailed("Could not verify the Meilisearch artifact checksum.") }) == manifest.artifactSHA256.lowercased() else {
            throw MeilisearchModuleError.verificationFailed("Meilisearch SHA-256 did not match the official release checksum.")
        }
        let executable = stagingDirectory.appendingPathComponent("meilisearch")
        try manager.copyItem(at: artifact, to: executable)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: executable.path)
        try validateExecutable(executable)
        return executable
    }

    public override func finalizeInstall(stagedExecutable: URL, stagingDirectory: URL) throws -> MeilisearchPackage {
        let final = layout.meilisearchPackagesDirectoryURL.appendingPathComponent(manifest.version, isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else { throw MeilisearchModuleError.validationFailed("Meilisearch package directory already exists.") }
        try manager.moveItem(at: stagingDirectory, to: final)
        let package = MeilisearchPackage(version: manifest.version, architecture: manifest.architecture, packagePath: final.path, executablePath: final.appendingPathComponent("meilisearch").path, source: manifest.artifactURL.absoluteString, artifactSHA256: manifest.artifactSHA256.lowercased(), license: manifest.license, installedAt: Date())
        try ServiceModulePrimitives.atomicWrite(package, to: final.appendingPathComponent(".vaelen-package.json"))
        try manager.setAttributes([.posixPermissions: 0o444], ofItemAtPath: final.appendingPathComponent(".vaelen-package.json").path)
        try manager.setAttributes([.posixPermissions: 0o555], ofItemAtPath: final.path)
        return package
    }

    public override func instancePaths() -> MeilisearchInstancePaths {
        let instance = layout.meilisearchInstancesDirectoryURL.appendingPathComponent("default", isDirectory: true)
        return .init(instance: instance, data: instance.appendingPathComponent("data", isDirectory: true), log: layout.meilisearchLogsDirectoryURL.appendingPathComponent("default.log"))
    }

    public override func arguments(for paths: MeilisearchInstancePaths, package: MeilisearchPackage) -> [String] {
        ["--http-addr", "127.0.0.1:\(port)", "--db-path", paths.data.path]
    }

    public override func buildStatus(state: MeilisearchState, health: String, package: MeilisearchPackage?, pid: Int32?) -> MeilisearchStatus {
        let paths = instancePaths()
        return MeilisearchStatus(state: state, health: health, installedVersion: package?.version, pid: pid, port: port, endpoint: "http://127.0.0.1:\(port)", dataDirectory: paths.data.path, executablePath: package?.executablePath ?? "")
    }

    public override func statusState(_ status: MeilisearchStatus) -> MeilisearchState { status.state }
    public override func statusPID(_ status: MeilisearchStatus) -> Int32? { status.pid }
    public override func statusHealth(_ status: MeilisearchStatus) -> String { status.health }
    public override func conflictingPort() -> Int? { ServiceModulePrimitives.isPortAvailable(port) ? nil : port }
    public override func dataDirectoryExists(_ paths: MeilisearchInstancePaths) -> Bool { manager.fileExists(atPath: paths.data.path) }
    public override func launchDirectory(_ paths: MeilisearchInstancePaths) -> URL { paths.instance }
    public override func logURL(_ paths: MeilisearchInstancePaths) -> URL { paths.log }
    public override func startDirectories(_ paths: MeilisearchInstancePaths) -> [URL] { [paths.instance, paths.data, layout.meilisearchLogsDirectoryURL] }

    public override func prepareLaunch(_ paths: MeilisearchInstancePaths, package: MeilisearchPackage) throws -> [String: String] {
        [
            "MEILI_ENV": "development",
            "MEILI_HTTP_ADDR": "127.0.0.1:\(port)",
            "MEILI_DB_PATH": paths.data.path,
            "MEILI_NO_ANALYTICS": "true",
        ]
    }

    public override func healthReady() -> Bool {
        guard let url = URL(string: "http://127.0.0.1:\(port)/health") else { return false }
        return ServiceModulePrimitives.httpHealthReady(url: url) { data, statusCode in
            (200..<300).contains(statusCode) && (try? JSONSerialization.jsonObject(with: data) as? [String: String])?["status"] == "available"
        }
    }

    public override func errorUnsupportedVersion(_ version: String) -> MeilisearchModuleError { .unsupportedVersion(version) }
    public override func errorValidationFailed(_ message: String) -> MeilisearchModuleError { .validationFailed(message) }
    public override func errorVerificationFailed(_ message: String) -> MeilisearchModuleError { .verificationFailed(message) }
    public override func errorPackageMissing(_ version: String) -> MeilisearchModuleError { .packageMissing(version) }
    public override func errorPortConflict(_ port: Int) -> MeilisearchModuleError { .portConflict(port) }
    public override func errorProcessIdentityMismatch() -> MeilisearchModuleError { .processIdentityMismatch }
    public override func errorProcessFailed(_ message: String) -> MeilisearchModuleError { .processFailed(message) }
    public override func errorUnhealthy(_ message: String) -> MeilisearchModuleError { .unhealthy(message) }

    private func validateExecutable(_ executable: URL) throws {
        try ServiceModulePrimitives.validateExecutableVersion(
            executable,
            expectedSubstring: manifest.version,
            notExecutableMessage: "Meilisearch release is not an executable file.",
            versionFailureMessage: "Meilisearch executable did not report version \(manifest.version).",
            makeFailure: { MeilisearchModuleError.validationFailed($0) }
        )
    }
}
