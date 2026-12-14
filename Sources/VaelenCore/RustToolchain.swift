import Foundation
import CryptoKit

public enum RustToolchainError: Error, Equatable, Sendable, LocalizedError {
    case unavailable(String)
    case invalidToolchain(String)

    public var errorDescription: String? {
        switch self {
        case .unavailable(let detail): detail
        case .invalidToolchain(let name): "Invalid Rust toolchain name: \(name)."
        }
    }
}

public protocol CompiledArtifactDownloader: Sendable {
    func download(_ source: URL, to destination: URL) throws
}

public struct SystemCompiledArtifactDownloader: CompiledArtifactDownloader {
    public init() {}
    public func download(_ source: URL, to destination: URL) throws {
        if source.isFileURL { try FileManager.default.copyItem(at: source, to: destination); return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = ["-fL", "-o", destination.path, source.absoluteString]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw RustToolchainError.unavailable("Download failed for \(source.absoluteString): \(String(data: errorPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "curl failed")")
        }
    }
}

internal enum CompiledProcessRunner {
    static func run(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true), output: @escaping @Sendable (String) -> Void = { _ in }, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void = { _ in }) throws {
        let (child, outputHandle) = try OwnedProjectProcess.launch(executable: executable, arguments: arguments, workingDirectory: workingDirectory, environment: environment, label: executable.lastPathComponent)
        registerChild(child)
        final class Box: @unchecked Sendable {
            var text = ""
            let lock = NSLock()
        }
        let box = Box()
        outputHandle.readabilityHandler = { source in
            let data = source.availableData
            if data.isEmpty {
                source.readabilityHandler = nil
                return
            }
            let chunk = String(decoding: data, as: UTF8.self)
            box.lock.lock(); box.text += chunk; box.lock.unlock()
            output(chunk)
        }
        let status = child.waitUntilExit() ?? -1
        outputHandle.readabilityHandler = nil
        guard status == 0 else {
            throw RustToolchainError.unavailable("\(executable.lastPathComponent) failed with exit code \(status).")
        }
    }

    static func capture(executable: URL, arguments: [String], environment: [String: String]) throws -> String {
        final class Box: @unchecked Sendable {
            var text = ""
            let lock = NSLock()
        }
        let box = Box()
        try run(executable: executable, arguments: arguments, environment: environment) { chunk in
            box.lock.lock(); box.text += chunk; box.lock.unlock()
        }
        return box.text
    }
}

public struct RustToolchainManager: @unchecked Sendable {
    public static let targetTriple = "aarch64-apple-darwin"
    private let layout: VaelenFilesystemLayout
    private let downloader: any CompiledArtifactDownloader
    private let manager = FileManager.default

    public init(layout: VaelenFilesystemLayout = .init(), downloader: any CompiledArtifactDownloader = SystemCompiledArtifactDownloader()) {
        self.layout = layout
        self.downloader = downloader
    }

    public var rustupHomeURL: URL { layout.rustPackagesDirectoryURL.appendingPathComponent("rustup", isDirectory: true) }
    public var cargoHomeURL: URL { layout.rustPackagesDirectoryURL.appendingPathComponent("cargo", isDirectory: true) }
    public var sharedTargetDirectoryURL: URL { layout.cacheDirectoryURL.appendingPathComponent("cargo-target", isDirectory: true) }
    public var cargoExecutableURL: URL { cargoHomeURL.appendingPathComponent("bin/cargo") }
    public var samplyExecutableURL: URL { cargoHomeURL.appendingPathComponent("bin/samply") }
    public var cargoAuditExecutableURL: URL { cargoHomeURL.appendingPathComponent("bin/cargo-audit") }
    public var rustupExecutableURL: URL { cargoHomeURL.appendingPathComponent("bin/rustup") }

    public func environment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var environment = base
        environment["RUSTUP_HOME"] = rustupHomeURL.path
        environment["CARGO_HOME"] = cargoHomeURL.path
        environment["HOME"] = layout.rootURL.path
        environment.removeValue(forKey: "RUSTUP_TOOLCHAIN")
        environment.removeValue(forKey: "CARGO_TARGET_DIR")
        environment.removeValue(forKey: "CARGO_BUILD_TARGET")
        environment.removeValue(forKey: "RUSTFLAGS")
        environment.removeValue(forKey: "CARGO_ENCODED_RUSTFLAGS")
        environment.removeValue(forKey: "RUSTDOCFLAGS")
        return environment
    }

    public func isInstalled(_ toolchain: String) -> Bool {
        toolchainDirectory(toolchain) != nil
    }

    public func toolchainDirectory(_ toolchain: String) -> URL? {
        let candidates = [toolchain, "\(toolchain)-\(Self.targetTriple)"]
        for candidate in candidates {
            let url = rustupHomeURL.appendingPathComponent("toolchains/\(candidate)", isDirectory: true)
            if manager.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    public func installedToolchains() -> [String] {
        let directory = rustupHomeURL.appendingPathComponent("toolchains", isDirectory: true)
        guard let entries = try? manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        let names = entries.compactMap { url -> String? in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            let name = url.lastPathComponent
            if name.hasSuffix("-\(Self.targetTriple)") { return String(name.dropLast(Self.targetTriple.count + 1)) }
            return name
        }
        return names.sorted { lhs, rhs in
            let rank: (String) -> Int = { $0 == "stable" ? 0 : $0 == "beta" ? 1 : $0 == "nightly" ? 2 : 3 }
            if rank(lhs) != rank(rhs) { return rank(lhs) < rank(rhs) }
            return lhs > rhs
        }
    }

    public func defaultToolchain() -> String? {
        guard let text = try? String(contentsOf: rustupHomeURL.appendingPathComponent("settings.toml"), encoding: .utf8) else { return nil }
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("default_toolchain") else { continue }
            guard let separator = trimmed.firstIndex(of: "=") else { continue }
            let value = trimmed[trimmed.index(after: separator)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if value.hasSuffix("-\(Self.targetTriple)") { return String(value.dropLast(Self.targetTriple.count + 1)) }
            return value
        }
        return nil
    }

    public func requiredChannel(at projectRoot: URL) -> String? {
        for name in ["rust-toolchain.toml", "rust-toolchain"] {
            let url = projectRoot.appendingPathComponent(name)
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var inToolchainSection = name == "rust-toolchain"
            for rawLine in text.components(separatedBy: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") { inToolchainSection = line == "[toolchain]" }
                guard inToolchainSection, line.hasPrefix("channel") else { continue }
                guard let separator = line.firstIndex(of: "=") else { continue }
                let value = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces)
                let unquoted = value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if !unquoted.isEmpty { return unquoted }
            }
        }
        return nil
    }

    public func resolvedToolchain(at projectRoot: URL) -> String {
        requiredChannel(at: projectRoot) ?? defaultToolchain() ?? installedToolchains().first ?? "stable"
    }

    public func availableToolchains() -> [String] {
        ["stable", "beta", "nightly"]
    }

    public func ensureInstalled(_ toolchain: String, output: @escaping @Sendable (String) -> Void = { _ in }, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void = { _ in }) throws {
        guard Self.isValidToolchainName(toolchain) else { throw RustToolchainError.invalidToolchain(toolchain) }
        if isInstalled(toolchain) { return }
        let manager = FileManager.default
        try manager.createDirectory(at: rustupHomeURL, withIntermediateDirectories: true)
        try manager.createDirectory(at: cargoHomeURL, withIntermediateDirectories: true)
        if manager.fileExists(atPath: rustupExecutableURL.path) {
            try CompiledProcessRunner.run(executable: rustupExecutableURL, arguments: ["toolchain", "install", toolchain], environment: environment(), output: output, registerChild: registerChild)
        } else {
            try bootstrapRustup(toolchain: toolchain, output: output, registerChild: registerChild)
        }
        guard isInstalled(toolchain) else { throw RustToolchainError.unavailable("Rust toolchain \(toolchain) was not installed by Vaelen's rustup.") }
    }

    public func remove(_ toolchain: String) throws {
        guard Self.isValidToolchainName(toolchain) else { throw RustToolchainError.invalidToolchain(toolchain) }
        guard isInstalled(toolchain) else { throw RustToolchainError.unavailable("Rust toolchain \(toolchain) is not installed by Vaelen.") }
        if defaultToolchain() == toolchain {
            guard let replacement = installedToolchains().first(where: { $0 != toolchain }) else {
                throw RustToolchainError.unavailable("Rust toolchain \(toolchain) is the Vaelen default and the only installed toolchain. Install another toolchain before removing it.")
            }
            try setDefault(replacement)
        }
        try CompiledProcessRunner.run(executable: rustupExecutableURL, arguments: ["toolchain", "uninstall", toolchain], environment: environment())
    }

    public func setDefault(_ toolchain: String) throws {
        guard Self.isValidToolchainName(toolchain) else { throw RustToolchainError.invalidToolchain(toolchain) }
        guard isInstalled(toolchain) else { throw RustToolchainError.unavailable("Rust toolchain \(toolchain) is not installed by Vaelen.") }
        try CompiledProcessRunner.run(executable: rustupExecutableURL, arguments: ["default", toolchain], environment: environment())
    }

    public static func isValidToolchainName(_ toolchain: String) -> Bool {
        guard !toolchain.isEmpty, toolchain.count <= 64 else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-+")
        return toolchain.unicodeScalars.allSatisfy { allowed.contains($0) } && !toolchain.hasPrefix("-")
    }

    private func bootstrapRustup(toolchain: String, output: @escaping @Sendable (String) -> Void, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void) throws {
        let manager = FileManager.default
        let downloads = layout.downloadsDirectoryURL
        try manager.createDirectory(at: downloads, withIntermediateDirectories: true)
        let initURL = URL(string: "https://static.rust-lang.org/rustup/dist/\(Self.targetTriple)/rustup-init")!
        let checksumURL = URL(string: "\(initURL.absoluteString).sha256")!
        let initPath = downloads.appendingPathComponent("rustup-init-\(Self.targetTriple)")
        let checksumPath = downloads.appendingPathComponent("rustup-init-\(Self.targetTriple).sha256")
        try downloader.download(initURL, to: initPath)
        try downloader.download(checksumURL, to: checksumPath)
        guard let checksumText = try? String(contentsOf: checksumPath, encoding: .utf8),
              let expected = checksumText.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).first.map(String.init),
              expected.count == 64,
              let data = try? Data(contentsOf: initPath),
              SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == expected.lowercased() else {
            throw RustToolchainError.unavailable("rustup-init download failed SHA-256 verification; nothing was installed.")
        }
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: initPath.path)
        try CompiledProcessRunner.run(executable: initPath, arguments: ["-y", "--no-modify-path", "--profile", "minimal", "--default-toolchain", toolchain], environment: environment(), output: output, registerChild: registerChild)
    }
}
