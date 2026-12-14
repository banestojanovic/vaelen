import Foundation
import CryptoKit

public enum LaravelCLIError: Error, Equatable, Sendable, LocalizedError {
    case unavailable(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let detail): detail
        }
    }
}

public struct LaravelCLIManager: Sendable {
    public let layout: VaelenFilesystemLayout
    public let binDirectoryURL: URL
    private let downloader: any CompiledArtifactDownloader

    public init(layout: VaelenFilesystemLayout = .init(), binDirectoryURL: URL? = nil, downloader: any CompiledArtifactDownloader = SystemCompiledArtifactDownloader()) {
        self.layout = layout
        self.binDirectoryURL = binDirectoryURL ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".laravel/bin", isDirectory: true)
        self.downloader = downloader
    }

    public var executableURL: URL { binDirectoryURL.appendingPathComponent("laravel") }

    public var isInstalled: Bool {
        FileManager.default.isExecutableFile(atPath: executableURL.path)
    }

    public func installedVersion() -> String? {
        guard isInstalled else { return nil }
        guard let output = try? CompiledProcessRunner.capture(executable: executableURL, arguments: ["--version"], environment: ProcessInfo.processInfo.environment) else { return nil }
        return Self.version(fromVersionOutput: output)
    }

    public func ensureInstalled(output: @escaping @Sendable (String) -> Void = { _ in }, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void = { _ in }) throws -> String {
        if isInstalled, let version = installedVersion() { return version }
        return try installLatest(output: output, registerChild: registerChild)
    }

    public func installLatest(output: @escaping @Sendable (String) -> Void = { _ in }, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void = { _ in }) throws -> String {
        let manager = FileManager.default
        let staging = layout.stagingDirectoryURL.appendingPathComponent("laravel-cli-\(UUID().uuidString)", isDirectory: true)
        let downloads = layout.downloadsDirectoryURL
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let releaseJSON = downloads.appendingPathComponent("laravel-cli-release-\(UUID().uuidString).json")
        defer { try? manager.removeItem(at: releaseJSON) }
        try downloader.download(URL(string: "https://api.github.com/repos/laravel/cli/releases/latest")!, to: releaseJSON)
        guard let releaseData = try? Data(contentsOf: releaseJSON),
              let release = try? JSONSerialization.jsonObject(with: releaseData) as? [String: Any],
              let tag = release["tag_name"] as? String, !tag.isEmpty,
              let assets = release["assets"] as? [[String: Any]] else {
            throw LaravelCLIError.unavailable("Vaelen could not read the latest Laravel CLI release from GitHub; nothing was installed.")
        }
        let expectedVersion = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        let assetName = Self.assetName()
        guard let asset = assets.first(where: { ($0["name"] as? String) == assetName }),
              let assetURLString = asset["browser_download_url"] as? String, let assetURL = URL(string: assetURLString),
              let checksumAsset = assets.first(where: { ($0["name"] as? String) == assetName + ".sha256" }),
              let checksumURLString = checksumAsset["browser_download_url"] as? String, let checksumURL = URL(string: checksumURLString) else {
            throw LaravelCLIError.unavailable("The latest Laravel CLI release has no \(assetName) download for this Mac; nothing was installed.")
        }
        let checksumFile = downloads.appendingPathComponent(assetName + ".sha256")
        defer { try? manager.removeItem(at: checksumFile) }
        try downloader.download(checksumURL, to: checksumFile)
        guard let checksumText = try? String(contentsOf: checksumFile, encoding: .utf8),
              let expectedSHA256 = Self.sha256(fromSidecar: checksumText) else {
            throw LaravelCLIError.unavailable("Vaelen could not read the Laravel CLI checksum; nothing was installed.")
        }
        let archive = downloads.appendingPathComponent(assetName)
        defer { try? manager.removeItem(at: archive) }
        try downloader.download(assetURL, to: archive)
        guard let archiveData = try? Data(contentsOf: archive),
              CryptoKit.SHA256.hash(data: archiveData).map({ String(format: "%02x", $0) }).joined() == expectedSHA256.lowercased() else {
            throw LaravelCLIError.unavailable("Laravel CLI download failed SHA-256 verification; nothing was installed.")
        }
        try CompiledProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-xJf", archive.path, "-C", staging.path], environment: ProcessInfo.processInfo.environment, output: output, registerChild: registerChild)
        guard let binary = Self.laravelBinary(in: staging) else {
            throw LaravelCLIError.unavailable("The Laravel CLI archive did not contain a laravel binary; nothing was installed.")
        }
        try manager.createDirectory(at: binDirectoryURL, withIntermediateDirectories: true)
        if manager.fileExists(atPath: executableURL.path) { try manager.removeItem(at: executableURL) }
        try manager.copyItem(at: binary, to: executableURL)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: executableURL.path)
        guard let version = installedVersion(), version == expectedVersion else {
            throw LaravelCLIError.unavailable("Installed Laravel CLI does not report version \(expectedVersion); it reports \(installedVersion() ?? "nothing").")
        }
        output("Installed Laravel CLI \(version) at \(executableURL.path).\n")
        return version
    }

    static func assetName() -> String {
        #if arch(arm64)
        return "laravel-cli-aarch64-apple-darwin.tar.xz"
        #elseif arch(x86_64)
        return "laravel-cli-x86_64-apple-darwin.tar.xz"
        #else
        return "laravel-cli-aarch64-apple-darwin.tar.xz"
        #endif
    }

    static func sha256(fromSidecar text: String) -> String? {
        guard let token = text.split(whereSeparator: { $0.isWhitespace }).first, token.count == 64,
              token.allSatisfy({ $0.isHexDigit }) else { return nil }
        return String(token)
    }

    static func version(fromVersionOutput output: String) -> String? {
        let tokens = output.split(whereSeparator: { $0.isWhitespace })
        guard let last = tokens.last else { return nil }
        let version = last.hasPrefix("v") ? String(last.dropFirst()) : String(last)
        guard !version.isEmpty, version.allSatisfy({ $0.isNumber || $0 == "." || $0 == "-" }) else { return nil }
        return version
    }

    private static func laravelBinary(in directory: URL) -> URL? {
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey]) else { return nil }
        for case let file as URL in enumerator where file.lastPathComponent == "laravel" {
            if FileManager.default.isExecutableFile(atPath: file.path) { return file }
        }
        return nil
    }
}
