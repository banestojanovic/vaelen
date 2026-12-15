import Foundation
import CryptoKit

public enum GoToolchainError: Error, Equatable, Sendable, LocalizedError {
    case unavailable(String)
    case invalidVersion(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let detail): detail
        case .invalidVersion(let version): "Invalid Go version: \(version)."
        }
    }
}

public struct GoVersion: Hashable, Codable, Sendable, CustomStringConvertible {
    public let major: Int
    public let minor: Int
    public let patch: Int
    public let description: String

    public init?(_ value: String) {
        let parts = value.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2 || parts.count == 3 else { return nil }
        var numbers = [Int]()
        for part in parts {
            guard !part.isEmpty, part.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(part) else { return nil }
            numbers.append(number)
        }
        while numbers.count < 3 { numbers.append(0) }
        major = numbers[0]; minor = numbers[1]; patch = numbers[2]
        description = value
    }

    public var normalized: String { "\(major).\(minor).\(patch)" }

    public func compare(_ other: GoVersion) -> ComparisonResult {
        if major != other.major { return major < other.major ? .orderedAscending : .orderedDescending }
        if minor != other.minor { return minor < other.minor ? .orderedAscending : .orderedDescending }
        if patch != other.patch { return patch < other.patch ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }

    public func isAtLeast(_ other: GoVersion) -> Bool { compare(other) != .orderedAscending }
}

public struct GoToolchainManager: @unchecked Sendable {
    private let layout: VaelenFilesystemLayout
    private let downloader: any CompiledArtifactDownloader
    private let manager = FileManager.default

    public init(layout: VaelenFilesystemLayout = .init(), downloader: any CompiledArtifactDownloader = SystemCompiledArtifactDownloader()) {
        self.layout = layout
        self.downloader = downloader
    }

    public var rootURL: URL { layout.goPackagesDirectoryURL }
    public var gopathURL: URL { rootURL.appendingPathComponent("gopath", isDirectory: true) }
    public var govulncheckExecutableURL: URL { gopathURL.appendingPathComponent("bin/govulncheck") }
    public var gomodcacheURL: URL { gopathURL.appendingPathComponent("pkg/mod", isDirectory: true) }
    public var gocacheURL: URL { layout.cacheDirectoryURL.appendingPathComponent("go-build", isDirectory: true) }

    public func versionRootURL(_ version: String) -> URL { rootURL.appendingPathComponent(version, isDirectory: true) }
    public func goExecutableURL(_ version: String) -> URL { versionRootURL(version).appendingPathComponent("go/bin/go") }

    public func isInstalled(_ version: String) -> Bool {
        manager.isExecutableFile(atPath: goExecutableURL(version).path)
    }

    public func installedVersions() -> [String] {
        guard let entries = try? manager.contentsOfDirectory(at: rootURL, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return entries
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true && GoVersion($0.lastPathComponent) != nil && isInstalled($0.lastPathComponent) }
            .map(\.lastPathComponent)
            .sorted { (GoVersion($0)?.compare(GoVersion($1) ?? GoVersion("0.0.0")!) ?? .orderedSame) == .orderedDescending }
    }

    public func environment(for version: String, base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        environment["GOPATH"] = gopathURL.path
        environment["GOMODCACHE"] = gomodcacheURL.path
        environment["GOCACHE"] = gocacheURL.path
        environment["GOROOT"] = versionRootURL(version).appendingPathComponent("go").path
        environment["GOTOOLCHAIN"] = "local"
        environment.removeValue(forKey: "GOFLAGS")
        environment["GOENV"] = "off"
        environment["GOPROXY"] = "https://proxy.golang.org,direct"
        environment.removeValue(forKey: "GOPRIVATE")
        environment.removeValue(forKey: "GONOSUMDB")
        environment.removeValue(forKey: "GONOSUMCHECK")
        environment["HOME"] = layout.rootURL.path
        let goBin = goExecutableURL(version).deletingLastPathComponent().path
        let existingPath = environment["PATH"] ?? "/usr/bin:/bin"
        environment["PATH"] = [goBin, "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":") + ":\(existingPath)"
        return environment
    }

    public func defaultVersion() -> String? {
        loadDefaults()["goDefault"]
    }

    public func setDefault(_ version: String) throws {
        guard isInstalled(version) else { throw GoToolchainError.unavailable("Go \(version) is not installed by Vaelen.") }
        var defaults = loadDefaults()
        defaults["goDefault"] = version
        try saveDefaults(defaults)
    }

    public func remove(_ version: String) throws {
        guard let parsed = GoVersion(version), parsed.normalized == version else { throw GoToolchainError.invalidVersion(version) }
        let root = rootURL.standardizedFileURL.path
        let target = versionRootURL(version).standardizedFileURL.path
        guard target.hasPrefix(root + "/") else { throw GoToolchainError.invalidVersion(version) }
        guard isInstalled(version) else { throw GoToolchainError.unavailable("Go \(version) is not installed by Vaelen.") }
        if defaultVersion() == version {
            let remaining = installedVersions().filter { $0 != version }
            var defaults = loadDefaults()
            defaults["goDefault"] = remaining.first
            try saveDefaults(defaults)
        }
        try manager.removeItem(at: versionRootURL(version))
    }

    public func requiredSpec(at projectRoot: URL) -> (minimum: GoVersion?, exact: String?) {
        guard let text = try? String(contentsOf: projectRoot.appendingPathComponent("go.mod"), encoding: .utf8) else { return (nil, nil) }
        var minimum: GoVersion?
        var exact: String?
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("toolchain ") {
                let value = line.dropFirst("toolchain ".count).trimmingCharacters(in: .whitespaces)
                let versionText = value.hasPrefix("go") ? String(value.dropFirst(2)) : value
                if let version = GoVersion(versionText) {
                    exact = version.normalized
                    if minimum == nil || version.isAtLeast(minimum!) { minimum = version }
                }
            } else if line.hasPrefix("go ") {
                let value = line.dropFirst(3).trimmingCharacters(in: .whitespaces)
                if let version = GoVersion(value), minimum == nil || version.isAtLeast(minimum!) { minimum = version }
            }
        }
        return (minimum, exact)
    }

    public func resolvedVersion(at projectRoot: URL) -> String? {
        let spec = requiredSpec(at: projectRoot)
        if let exact = spec.exact { return exact }
        let installed = installedVersions()
        if let minimum = spec.minimum {
            if let candidate = installed.first(where: { GoVersion($0)?.isAtLeast(minimum) == true }) { return candidate }
            if let available = try? availableVersions(), let candidate = available.first(where: { GoVersion($0)?.isAtLeast(minimum) == true }), let version = GoVersion(candidate) {
                return version.normalized
            }
            return nil
        }
        if let storedDefault = defaultVersion(), isInstalled(storedDefault) { return storedDefault }
        if let latest = installed.first { return latest }
        if let available = try? availableVersions(), let first = available.first, let version = GoVersion(first) { return version.normalized }
        return nil
    }

    public func preferredInstalledVersion(at projectRoot: URL?) -> String? {
        if let projectRoot {
            let spec = requiredSpec(at: projectRoot)
            if let exact = spec.exact, isInstalled(exact) { return exact }
            if let minimum = spec.minimum, let candidate = installedVersions().first(where: { GoVersion($0)?.isAtLeast(minimum) == true }) { return candidate }
        }
        if let stored = defaultVersion(), isInstalled(stored) { return stored }
        return installedVersions().first
    }

    public func availableVersions() throws -> [String] {
        let url = URL(string: "https://go.dev/dl/?mode=json")!
        let data = try fetchData(url)
        let releases = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        return releases.compactMap { entry in
            guard entry["stable"] as? Bool == true, let versionText = entry["version"] as? String, versionText.hasPrefix("go") else { return nil }
            return GoVersion(String(versionText.dropFirst(2)))?.normalized
        }
    }

    public func ensureInstalled(_ version: String, output: @escaping @Sendable (String) -> Void = { _ in }, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void = { _ in }) throws {
        guard GoVersion(version) != nil else { throw GoToolchainError.invalidVersion(version) }
        if isInstalled(version) { return }
        try install(version, output: output, registerChild: registerChild)
    }

    public func install(_ version: String, output: @escaping @Sendable (String) -> Void = { _ in }, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void = { _ in }) throws {
        guard let parsed = GoVersion(version) else { throw GoToolchainError.invalidVersion(version) }
        let normalized = parsed.normalized
        if isInstalled(normalized) { return }
        let sha256 = try remoteSHA256(for: normalized)
        let downloads = layout.downloadsDirectoryURL
        let staging = layout.stagingDirectoryURL.appendingPathComponent("go-\(normalized)-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: staging) }
        let archive = downloads.appendingPathComponent("go\(normalized).darwin-arm64.tar.gz")
        defer { try? manager.removeItem(at: archive) }
        try downloader.download(URL(string: "https://go.dev/dl/go\(normalized).darwin-arm64.tar.gz")!, to: archive)
        guard let data = try? Data(contentsOf: archive), CryptoKit.SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256.lowercased() else {
            throw GoToolchainError.unavailable("Go \(normalized) download failed SHA-256 verification; nothing was installed.")
        }
        try CompiledProcessRunner.run(executable: URL(fileURLWithPath: "/usr/bin/tar"), arguments: ["-xzf", archive.path, "-C", staging.path], environment: ProcessInfo.processInfo.environment, output: output, registerChild: registerChild)
        let extracted = staging.appendingPathComponent("go", isDirectory: true)
        guard manager.isExecutableFile(atPath: extracted.appendingPathComponent("bin/go").path) else {
            throw GoToolchainError.unavailable("Go \(normalized) archive did not contain a go binary; nothing was installed.")
        }
        let destination = versionRootURL(normalized)
        try manager.createDirectory(at: rootURL, withIntermediateDirectories: true)
        guard !manager.fileExists(atPath: destination.path) else { throw GoToolchainError.unavailable("Go \(normalized) already exists in Vaelen's package folder.") }
        try manager.createDirectory(at: destination, withIntermediateDirectories: true)
        try manager.moveItem(at: extracted, to: destination.appendingPathComponent("go", isDirectory: true))
        let versionOutput = try CompiledProcessRunner.capture(executable: goExecutableURL(normalized), arguments: ["version"], environment: environment(for: normalized))
        guard versionOutput.contains(normalized) else {
            try? manager.removeItem(at: destination)
            throw GoToolchainError.unavailable("Installed Go binary does not report version \(normalized): \(versionOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    public func cacheSizeBytes() -> Int64 {
        Self.directorySize(gocacheURL)
    }

    public static func directorySize(_ url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let file as URL in enumerator {
            if let size = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize { total += Int64(size) }
        }
        return total
    }

    private func remoteSHA256(for version: String) throws -> String {
        let url = URL(string: "https://go.dev/dl/?mode=json&include=all")!
        let data = try fetchData(url)
        let releases = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] ?? []
        for entry in releases where (entry["version"] as? String) == "go\(version)" {
            let files = entry["files"] as? [[String: Any]] ?? []
            for file in files where (file["os"] as? String) == "darwin" && (file["arch"] as? String) == "arm64" && (file["kind"] as? String) == "archive" {
                if let sha = file["sha256"] as? String, sha.count == 64 { return sha }
            }
        }
        throw GoToolchainError.unavailable("Go \(version) was not found in the official go.dev download index.")
    }

    private func fetchData(_ url: URL) throws -> Data {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-fL", url.absoluteString]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw GoToolchainError.unavailable("Could not read \(url.absoluteString).") }
        return data
    }

    private var defaultsURL: URL { layout.configurationDirectoryURL.appendingPathComponent("compiled-toolchains.json") }

    private func loadDefaults() -> [String: String] {
        guard let data = try? Data(contentsOf: defaultsURL), let decoded = try? JSONDecoder().decode([String: String].self, from: data) else { return [:] }
        return decoded
    }

    private func saveDefaults(_ defaults: [String: String]) throws {
        try manager.createDirectory(at: defaultsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(defaults).write(to: defaultsURL, options: .atomic)
    }
}
