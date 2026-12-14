import Foundation
import Darwin

public struct CompileDiagnostic: Codable, Equatable, Sendable {
    public let file: String
    public let line: Int
    public let column: Int?
    public let message: String

    public init(file: String, line: Int, column: Int? = nil, message: String) {
        self.file = file; self.line = line; self.column = column; self.message = message
    }

    public var locationText: String {
        if file.isEmpty { return message }
        var text = "\(file):\(line)"
        if let column { text += ":\(column)" }
        return text
    }
}

public enum CompiledSiteState: String, Codable, Sendable {
    case stopped
    case building
    case running
    case compileFailed
    case failed
}

public struct CompiledSiteSnapshot: Codable, Equatable, Sendable {
    public let projectID: ProjectID
    public let projectName: String
    public let projectPath: String
    public let kind: CompiledSiteKind?
    public let state: CompiledSiteState
    public let building: Bool
    public let port: Int?
    public let activePort: Int?
    public let processIdentifier: Int32?
    public let toolchain: String?
    public let output: String
    public let errors: [CompileDiagnostic]
    public let buildSizeBytes: Int64?
    public let detail: String?
    public let isLaravel: Bool

    public init(projectID: ProjectID, projectName: String, projectPath: String, kind: CompiledSiteKind?, state: CompiledSiteState, building: Bool, port: Int?, activePort: Int?, processIdentifier: Int32?, toolchain: String?, output: String, errors: [CompileDiagnostic], buildSizeBytes: Int64?, detail: String?, isLaravel: Bool = false) {
        self.projectID = projectID; self.projectName = projectName; self.projectPath = projectPath; self.kind = kind
        self.state = state; self.building = building; self.port = port; self.activePort = activePort
        self.processIdentifier = processIdentifier; self.toolchain = toolchain; self.output = output
        self.errors = errors; self.buildSizeBytes = buildSizeBytes; self.detail = detail; self.isLaravel = isLaravel
    }
}

public struct CompiledToolchainSnapshot: Codable, Equatable, Sendable {
    public let language: CompiledSiteKind
    public let installed: [String]
    public let defaultVersion: String?
    public let available: [String]
    public let cacheSizeBytes: Int64?
    public let detail: String?

    public init(language: CompiledSiteKind, installed: [String], defaultVersion: String?, available: [String], cacheSizeBytes: Int64?, detail: String? = nil) {
        self.language = language; self.installed = installed; self.defaultVersion = defaultVersion; self.available = available; self.cacheSizeBytes = cacheSizeBytes; self.detail = detail
    }
}

public struct CompiledBuildOutcome: Sendable {
    public let toolchain: String
    public init(toolchain: String) { self.toolchain = toolchain }
}

public struct CompiledBuildFailure: Error, Sendable {
    public let diagnostics: [CompileDiagnostic]
    public init(diagnostics: [CompileDiagnostic]) { self.diagnostics = diagnostics }
}

public protocol CompiledSiteBuilding: Sendable {
    func build(info: CompiledSiteInfo, projectRoot: URL, artifactURL: URL, output: @escaping @Sendable (String) -> Void, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void) throws -> CompiledBuildOutcome
}

internal enum CompiledBuildProcess {
    static func run(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL, output: @escaping @Sendable (String) -> Void, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void) throws -> (exitCode: Int32, output: String) {
        let (child, handle) = try OwnedProjectProcess.launch(executable: executable, arguments: arguments, workingDirectory: workingDirectory, environment: environment, label: executable.lastPathComponent)
        registerChild(child)
        final class Box: @unchecked Sendable {
            var data = Data()
            let lock = NSLock()
        }
        let box = Box()
        let limit = 16 * 1_048_576
        handle.readabilityHandler = { source in
            let data = source.availableData
            if data.isEmpty {
                source.readabilityHandler = nil
                return
            }
            box.lock.lock()
            if box.data.count < limit { box.data.append(data.prefix(limit - box.data.count)) }
            box.lock.unlock()
            output(String(decoding: data, as: UTF8.self))
        }
        let status = child.waitUntilExit() ?? -1
        handle.readabilityHandler = nil
        box.lock.lock()
        let text = String(decoding: box.data, as: UTF8.self)
        box.lock.unlock()
        return (status, text)
    }
}

public struct RustSiteBuilder: CompiledSiteBuilding {
    public let rust: RustToolchainManager
    public let layout: VaelenFilesystemLayout

    public init(rust: RustToolchainManager, layout: VaelenFilesystemLayout) {
        self.rust = rust; self.layout = layout
    }

    public func sharedTargetDirectoryURL() -> URL {
        layout.cacheDirectoryURL.appendingPathComponent("cargo-target", isDirectory: true)
    }

    public func build(info: CompiledSiteInfo, projectRoot: URL, artifactURL: URL, output: @escaping @Sendable (String) -> Void, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void) throws -> CompiledBuildOutcome {
        let manager = FileManager.default
        let toolchain = rust.resolvedToolchain(at: projectRoot)
        try rust.ensureInstalled(toolchain, output: { output($0) }, registerChild: registerChild)
        var environment = rust.environment()
        let cargoBin = rust.cargoHomeURL.appendingPathComponent("bin").path
        environment["PATH"] = "\(cargoBin):\(environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")"
        let ownBuildDir = Self.projectBuildDirectory(at: projectRoot, layout: layout)
        let targetDirectory: URL
        if let ownBuildDir {
            targetDirectory = ownBuildDir
        } else {
            targetDirectory = sharedTargetDirectoryURL()
            try manager.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
            environment["CARGO_TARGET_DIR"] = targetDirectory.path
        }
        let cargo = rust.cargoExecutableURL
        guard manager.isExecutableFile(atPath: cargo.path) else {
            throw CompiledBuildFailure(diagnostics: [.init(file: "", line: 0, message: "Vaelen's Cargo is unavailable. Install the Rust toolchain again from Settings → Rust.")])
        }
        let result = try CompiledBuildProcess.run(
            executable: cargo,
            arguments: ["build", "--message-format=json"],
            environment: environment,
            workingDirectory: projectRoot,
            output: output,
            registerChild: registerChild
        )
        if result.exitCode != 0 {
            throw CompiledBuildFailure(diagnostics: Self.diagnostics(fromCargoOutput: result.output, projectRoot: projectRoot))
        }
        let built = targetDirectory.appendingPathComponent("debug/\(info.binaryName)")
        guard manager.fileExists(atPath: built.path) else {
            throw CompiledBuildFailure(diagnostics: [.init(file: "", line: 0, message: "Cargo reported success but did not produce \(info.binaryName) in \(targetDirectory.path).")])
        }
        try manager.createDirectory(at: artifactURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staged = artifactURL.deletingLastPathComponent().appendingPathComponent(".\(artifactURL.lastPathComponent).tmp-\(UUID().uuidString)")
        try manager.copyItem(at: built, to: staged)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: staged.path)
        if manager.fileExists(atPath: artifactURL.path) { try manager.removeItem(at: artifactURL) }
        try manager.moveItem(at: staged, to: artifactURL)
        return CompiledBuildOutcome(toolchain: toolchain)
    }

    public static func projectBuildDirectory(at projectRoot: URL, layout: VaelenFilesystemLayout) -> URL? {
        for name in ["config.toml", "config"] {
            let url = projectRoot.appendingPathComponent(".cargo/\(name)")
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { continue }
            var inBuildSection = false
            for rawLine in text.components(separatedBy: "\n") {
                let line = rawLine.trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("[") { inBuildSection = line == "[build]" }
                guard inBuildSection, line.hasPrefix("build-dir") else { continue }
                guard let separator = line.firstIndex(of: "=") else { continue }
                let rawValue = line[line.index(after: separator)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if rawValue.isEmpty { continue }
                if let resolved = Self.expandedBuildDirectory(rawValue, projectRoot: projectRoot, layout: layout) {
                    return resolved
                }
            }
        }
        return nil
    }

    static func resolvedPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var remainder: [String] = []
        while !FileManager.default.fileExists(atPath: existing.path), existing.path != "/" {
            remainder.insert(existing.lastPathComponent, at: 0)
            existing = existing.deletingLastPathComponent()
        }
        let resolvedExisting = existing.resolvingSymlinksInPath().standardizedFileURL.path
        return remainder.reduce(resolvedExisting) { $0.hasSuffix("/") ? $0 + $1 : $0 + "/" + $1 }
    }

    static func expandedBuildDirectory(_ rawValue: String, projectRoot: URL, layout: VaelenFilesystemLayout) -> URL? {
        let resolvedProjectRoot = resolvedPath(projectRoot)
        let cargoHome = resolvedPath(layout.rustPackagesDirectoryURL.appendingPathComponent("cargo", isDirectory: true))
        var value = rawValue.replacingOccurrences(of: "{workspace-root}", with: resolvedProjectRoot)
        value = value.replacingOccurrences(of: "{cargo-cache-home}", with: cargoHome)
        guard !value.contains("{") else { return nil }
        let candidate = value.hasPrefix("/") ? URL(fileURLWithPath: value, isDirectory: true) : projectRoot.appendingPathComponent(value, isDirectory: true)
        let resolved = resolvedPath(candidate)
        let resolvedCache = resolvedPath(layout.cacheDirectoryURL)
        guard resolved.hasPrefix(resolvedProjectRoot + "/") || resolved.hasPrefix(resolvedCache + "/") || resolved.hasPrefix(cargoHome + "/") else { return nil }
        func covers(_ target: String) -> Bool { resolved == target || target.hasPrefix(resolved + "/") }
        guard !covers(resolvedProjectRoot + "/Cargo.toml"), !covers(resolvedProjectRoot + "/src") else { return nil }
        return URL(fileURLWithPath: resolved, isDirectory: true)
    }

    static func diagnostics(fromCargoOutput output: String, projectRoot: URL) -> [CompileDiagnostic] {
        var diagnostics: [CompileDiagnostic] = []
        var pendingErrorText: String?
        for rawLine in output.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("{") {
                if let diagnostic = cargoJSONDiagnostic(line: line, projectRoot: projectRoot) {
                    diagnostics.append(diagnostic)
                }
                continue
            }
            if line.hasPrefix("error") {
                pendingErrorText = line
                continue
            }
            if line.hasPrefix("-->"), let text = pendingErrorText {
                if let parsed = parseArrowLocation(line, message: text) { diagnostics.append(parsed) }
                pendingErrorText = nil
            }
        }
        if diagnostics.isEmpty, let text = pendingErrorText {
            diagnostics.append(.init(file: "", line: 0, message: text))
        }
        if diagnostics.isEmpty {
            let tail = output.components(separatedBy: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "Cargo build failed."
            diagnostics.append(.init(file: "", line: 0, message: tail.trimmingCharacters(in: .whitespaces)))
        }
        return deduplicated(diagnostics)
    }

    private static func cargoJSONDiagnostic(line: String, projectRoot: URL) -> CompileDiagnostic? {
        guard let data = line.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              object["reason"] as? String == "compiler-message",
              let message = object["message"] as? [String: Any],
              (message["level"] as? String) == "error" else { return nil }
        let text = (message["message"] as? String) ?? "Compilation failed."
        let spans = message["spans"] as? [[String: Any]] ?? []
        let primary = spans.first { ($0["is_primary"] as? Bool) == true } ?? spans.first
        guard let span = primary, let fileName = span["file_name"] as? String else {
            return .init(file: "", line: 0, message: text)
        }
        let filePath = fileName.hasPrefix("/") ? fileName : projectRoot.appendingPathComponent(fileName).standardizedFileURL.path
        return .init(file: filePath, line: span["line_start"] as? Int ?? 0, column: span["column_start"] as? Int, message: text)
    }

    private static func parseArrowLocation(_ line: String, message: String) -> CompileDiagnostic? {
        let location = String(line.dropFirst(3)).trimmingCharacters(in: .whitespaces)
        let parts = location.components(separatedBy: ":")
        guard parts.count >= 2, let lineNumber = Int(parts[parts.count - 2]) else { return nil }
        let columnText = parts.last ?? ""
        let ownColumn: Int? = parts.count >= 3 ? Int(columnText) : nil
        let file = parts[..<(parts.count - 2)].joined(separator: ":")
        return .init(file: file, line: lineNumber, column: ownColumn, message: message)
    }

    static func deduplicated(_ diagnostics: [CompileDiagnostic]) -> [CompileDiagnostic] {
        var seen = Set<String>()
        return diagnostics.filter { seen.insert("\($0.file)\u{0}\($0.line)\u{0}\($0.column ?? -1)\u{0}\($0.message)").inserted }
    }
}

public struct GoSiteBuilder: CompiledSiteBuilding {
    public let go: GoToolchainManager

    public init(go: GoToolchainManager) { self.go = go }

    public func build(info: CompiledSiteInfo, projectRoot: URL, artifactURL: URL, output: @escaping @Sendable (String) -> Void, registerChild: @escaping @Sendable (OwnedProjectProcess) -> Void) throws -> CompiledBuildOutcome {
        let manager = FileManager.default
        guard let version = go.resolvedVersion(at: projectRoot) else {
            throw CompiledBuildFailure(diagnostics: [.init(file: "", line: 0, message: "Vaelen could not resolve a Go toolchain for this project.")])
        }
        try go.ensureInstalled(version, output: { output($0) }, registerChild: registerChild)
        let environment = go.environment(for: version)
        try manager.createDirectory(at: artifactURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staged = artifactURL.deletingLastPathComponent().appendingPathComponent(".\(artifactURL.lastPathComponent).tmp-\(UUID().uuidString)")
        let result = try CompiledBuildProcess.run(
            executable: go.goExecutableURL(version),
            arguments: ["build", "-o", staged.path, "."],
            environment: environment,
            workingDirectory: projectRoot.appendingPathComponent(info.buildDirectory, isDirectory: true),
            output: output,
            registerChild: registerChild
        )
        if result.exitCode != 0 {
            try? manager.removeItem(at: staged)
            let buildDirectory = projectRoot.appendingPathComponent(info.buildDirectory, isDirectory: true)
            let diagnostics = Self.diagnostics(fromGoOutput: result.output).map { diagnostic -> CompileDiagnostic in
                guard !diagnostic.file.isEmpty, !diagnostic.file.hasPrefix("/") else { return diagnostic }
                return .init(file: buildDirectory.appendingPathComponent(diagnostic.file).standardizedFileURL.path, line: diagnostic.line, column: diagnostic.column, message: diagnostic.message)
            }
            throw CompiledBuildFailure(diagnostics: diagnostics)
        }
        if manager.fileExists(atPath: artifactURL.path) { try manager.removeItem(at: artifactURL) }
        try manager.moveItem(at: staged, to: artifactURL)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: artifactURL.path)
        return CompiledBuildOutcome(toolchain: version)
    }

    static func diagnostics(fromGoOutput output: String) -> [CompileDiagnostic] {
        var diagnostics: [CompileDiagnostic] = []
        for rawLine in output.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if let parsed = parseCompilerLine(line) { diagnostics.append(parsed) }
        }
        if diagnostics.isEmpty {
            let tail = output.components(separatedBy: "\n").last { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? "Go build failed."
            diagnostics.append(.init(file: "", line: 0, message: tail.trimmingCharacters(in: .whitespaces)))
        }
        return RustSiteBuilder.deduplicated(diagnostics)
    }

    private static func parseCompilerLine(_ line: String) -> CompileDiagnostic? {
        guard let goRange = line.range(of: ".go:") else { return nil }
        let file = String(line[..<goRange.lowerBound]) + ".go"
        let rest = String(line[goRange.upperBound...])
        let parts = rest.split(separator: ":", maxSplits: 3, omittingEmptySubsequences: false)
        guard let first = parts.first, let lineNumber = Int(first) else { return nil }
        if parts.count >= 3, let column = Int(parts[1]) {
            return .init(file: file, line: lineNumber, column: column, message: parts[2...].joined(separator: ":").trimmingCharacters(in: .whitespaces))
        }
        if parts.count >= 2 {
            return .init(file: file, line: lineNumber, message: parts[1].trimmingCharacters(in: .whitespaces))
        }
        return nil
    }
}

public struct CompiledReclaimItem: Codable, Equatable, Sendable {
    public let id: String
    public let title: String
    public let detail: String
    public let bytes: Int64

    public init(id: String, title: String, detail: String, bytes: Int64) {
        self.id = id; self.title = title; self.detail = detail; self.bytes = bytes
    }
}

public struct CompiledReclaimProject: Sendable {
    public let id: ProjectID
    public let name: String
    public let path: String
    public let kind: CompiledSiteKind

    public init(id: ProjectID, name: String, path: String, kind: CompiledSiteKind) {
        self.id = id; self.name = name; self.path = path; self.kind = kind
    }
}

private typealias Site = CompiledSiteSupervisorSite

public actor CompiledSiteSupervisor {
    public typealias RouteSink = @Sendable (_ projectID: ProjectID, _ activePort: Int?, _ compileErrorBody: String?) async -> Bool

    private let layout: VaelenFilesystemLayout
    private let rust: RustToolchainManager
    private let go: GoToolchainManager
    private let builders: [CompiledSiteKind: any CompiledSiteBuilding]
    private let editorScheme: @Sendable () -> String?
    private final class RouteSinkBox: @unchecked Sendable {
        var sink: RouteSink = { _, _, _ in true }
        let lock = NSLock()
    }
    private let routeSinkBox = RouteSinkBox()
    private var sites: [ProjectID: Site] = [:]

    public init(layout: VaelenFilesystemLayout = .init(), rust: RustToolchainManager? = nil, go: GoToolchainManager? = nil, builders: [CompiledSiteKind: any CompiledSiteBuilding]? = nil, editorScheme: @escaping @Sendable () -> String? = { CompiledSiteSupervisor.defaultEditorScheme() }) {
        self.layout = layout
        let resolvedRust = rust ?? RustToolchainManager(layout: layout)
        let resolvedGo = go ?? GoToolchainManager(layout: layout)
        self.rust = resolvedRust
        self.go = resolvedGo
        self.builders = builders ?? [
            .rust: RustSiteBuilder(rust: resolvedRust, layout: layout),
            .go: GoSiteBuilder(go: resolvedGo)
        ]
        self.editorScheme = editorScheme
    }

    public nonisolated func setRouteSink(_ sink: @escaping RouteSink) {
        routeSinkBox.lock.lock(); routeSinkBox.sink = sink; routeSinkBox.lock.unlock()
    }

    private nonisolated func currentRouteSink() -> RouteSink {
        routeSinkBox.lock.lock(); defer { routeSinkBox.lock.unlock() }; return routeSinkBox.sink
    }

    public static func defaultEditorScheme() -> String? {
        guard let preference = (try? EditorPreferenceStore().load()).flatMap({ $0 }) else { return nil }
        switch preference.bundleIdentifier {
        case "com.microsoft.VSCode", "com.visualstudio.code.oss", "com.vscodium":
            return "vscode"
        case "com.todesktop.230313mzl4w4u92":
            return "cursor"
        case "dev.zed.Zed":
            return "zed"
        default:
            return nil
        }
    }

    @discardableResult
    public func register(projectID: ProjectID, name: String, path: String, kind: CompiledSiteKind, port: Int) -> CompiledSiteSnapshot {
        let site = siteFor(projectID: projectID, name: name, path: path, kind: kind, port: port)
        return site.snapshot()
    }

    public func snapshot(projectID: ProjectID, name: String, path: String, kind: CompiledSiteKind, port: Int) -> CompiledSiteSnapshot {
        siteFor(projectID: projectID, name: name, path: path, kind: kind, port: port).snapshot()
    }

    public func isRunning(projectID: ProjectID) -> Bool {
        sites[projectID]?.isActive() ?? false
    }

    public func runningKinds() -> Set<CompiledSiteKind> {
        Set(sites.values.filter { $0.isActive() }.map { $0.kind })
    }

    public func start(projectID: ProjectID, name: String, path: String, kind: CompiledSiteKind, port: Int, rebuildOnSave: Bool) async -> CompiledSiteSnapshot {
        let site = siteFor(projectID: projectID, name: name, path: path, kind: kind, port: port)
        site.update(rebuildOnSave: rebuildOnSave)
        startWatcherIfNeeded(site)
        launchBuildIfNeeded(site)
        return site.snapshot()
    }

    public func rebuild(projectID: ProjectID, rebuildOnSave: Bool? = nil) async -> CompiledSiteSnapshot? {
        guard let site = sites[projectID] else { return nil }
        if let rebuildOnSave { site.update(rebuildOnSave: rebuildOnSave) }
        startWatcherIfNeeded(site)
        launchBuildIfNeeded(site)
        return site.snapshot()
    }

    public func isToolchainInUse(kind: CompiledSiteKind, version: String) -> Bool {
        sites.values.contains { site in
            site.kind == kind && site.isActive() && (site.toolchain == version || site.buildingToolchain == version)
        }
    }

    public func stop(projectID: ProjectID) async -> CompiledSiteSnapshot? {
        guard let site = sites[projectID] else { return nil }
        await stopSite(site)
        return site.snapshot()
    }

    public func routeToProfilePort(projectID: ProjectID, port: Int) async -> Bool {
        guard let site = sites[projectID] else { return false }
        guard await waitForPortAccepting(site: site, port: port) else { return false }
        return await sinkWithRetry(site: site, port: port, body: nil)
    }

    public func restoreSupervisedRoute(projectID: ProjectID) async -> Bool {
        guard let site = sites[projectID] else { return false }
        return await sinkWithRetry(site: site, port: site.activePort ?? site.port, body: nil)
    }

    private func waitForPortAccepting(site: Site, port: Int) async -> Bool {
        let laravel = site.info.isLaravel
        for _ in 0..<200 {
            if laravel ? Self.httpReady(port: port, path: "/up") : Self.acceptsConnection(port: port) { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return laravel ? Self.httpReady(port: port, path: "/up") : Self.acceptsConnection(port: port)
    }

    @discardableResult
    public func stopAll() async -> Bool {
        var clean = true
        for site in Array(sites.values) {
            clean = await stopSite(site) && clean
        }
        return clean
    }

    public func unlink(projectID: ProjectID) async {
        guard let site = sites.removeValue(forKey: projectID) else { return }
        await stopSite(site)
    }

    public func reclaimPreview(projects: [CompiledReclaimProject]) -> [CompiledReclaimItem] {
        var items: [CompiledReclaimItem] = []
        let running = runningKinds()
        if !running.contains(.rust) {
            let sharedTarget = RustSiteBuilder(rust: rust, layout: layout).sharedTargetDirectoryURL()
            let bytes = GoToolchainManager.directorySize(sharedTarget)
            if bytes > 0 {
                items.append(.init(id: "shared:rust", title: "Shared Rust build cache", detail: sharedTarget.path, bytes: bytes))
            }
        }
        if !running.contains(.go) {
            let bytes = go.cacheSizeBytes()
            if bytes > 0 {
                items.append(.init(id: "shared:go", title: "Shared Go build cache", detail: go.gocacheURL.path, bytes: bytes))
            }
        }
        for project in projects where sites[project.id]?.isActive() != true {
            let artifactDirectory = artifactDirectoryURL(projectID: project.id)
            let artifactBytes = GoToolchainManager.directorySize(artifactDirectory)
            if artifactBytes > 0 {
                items.append(.init(id: "site:\(project.id.rawValue.uuidString)", title: "\(project.name) built app", detail: artifactDirectory.path, bytes: artifactBytes))
            }
            if project.kind == .rust, let ownBuildDir = RustSiteBuilder.projectBuildDirectory(at: URL(fileURLWithPath: project.path, isDirectory: true), layout: layout) {
                let bytes = GoToolchainManager.directorySize(ownBuildDir)
                if bytes > 0 {
                    items.append(.init(id: "build:\(project.id.rawValue.uuidString)", title: "\(project.name) build directory", detail: ownBuildDir.path, bytes: bytes))
                }
            }
        }
        return items.sorted { $0.bytes > $1.bytes }
    }

    public func performReclaim(ids: [String], projects: [CompiledReclaimProject]) -> [String] {
        let candidates = reclaimPreview(projects: projects)
        var removed: [String] = []
        for item in candidates where ids.contains(item.id) {
            let url = URL(fileURLWithPath: item.detail)
            let containsProjectSources = FileManager.default.fileExists(atPath: url.appendingPathComponent("Cargo.toml").path)
                || (try? url.appendingPathComponent("src").resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
            if containsProjectSources { continue }
            do {
                try FileManager.default.removeItem(at: url)
                removed.append(item.title)
            } catch {
                continue
            }
        }
        return removed
    }

    public static func compileErrorHTML(diagnostics: [CompileDiagnostic], editorScheme: String?) -> String {
        func escaped(_ text: String) -> String {
            text.replacingOccurrences(of: "&", with: "&amp;")
                .replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;")
                .replacingOccurrences(of: "\"", with: "&quot;")
        }
        var rows = ""
        for diagnostic in diagnostics {
            let location = diagnostic.locationText
            let label = diagnostic.file.isEmpty ? escaped(diagnostic.message) : "\(escaped(location)) — \(escaped(diagnostic.message))"
            if let editorScheme, !diagnostic.file.isEmpty {
                let path = diagnostic.file.hasPrefix("/") ? diagnostic.file : "/" + diagnostic.file
                var target = "\(editorScheme)://file\(path):\(diagnostic.line)"
                if let column = diagnostic.column { target += ":\(column)" }
                rows += "<li><a href=\"\(escaped(target))\">\(label)</a></li>\n"
            } else {
                rows += "<li>\(label)</li>\n"
            }
        }
        return """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><title>Compile error — Vaelen</title>
        <style>body{font:14px -apple-system,Helvetica,sans-serif;margin:40px;color:#1d1d1f;background:#fff}h1{font-size:20px}li{margin:6px 0}a{color:#b3123f}code{font-family:ui-monospace,monospace}</style></head>
        <body><h1>Vaelen compile error</h1><p>The latest build did not compile. The previous build is still serving non-page requests. Fix the error below and save to rebuild.</p><ul>
        \(rows)</ul></body></html>
        """
    }

    private func siteFor(projectID: ProjectID, name: String, path: String, kind: CompiledSiteKind, port: Int) -> Site {
        if let existing = sites[projectID] {
            existing.update(name: name, path: path, kind: kind, port: port)
            return existing
        }
        let site = Site(projectID: projectID, name: name, path: path, kind: kind, port: port, layout: layout)
        sites[projectID] = site
        return site
    }

    private func artifactDirectoryURL(projectID: ProjectID) -> URL {
        layout.compiledInstancesDirectoryURL.appendingPathComponent(projectID.rawValue.uuidString, isDirectory: true)
    }

    public func compiledArtifactURL(projectID: ProjectID) -> URL {
        artifactDirectoryURL(projectID: projectID).appendingPathComponent("app")
    }

    private func launchBuildIfNeeded(_ site: Site) {
        guard site.beginBuild() else {
            site.markPendingRebuild()
            return
        }
        let generation = site.generation
        let task = Task {
            await self.performBuild(site: site, generation: generation)
        }
        site.setBuildTask(task)
    }

    private func performBuild(site: Site, generation: Int) async {
        let info = site.info
        guard let builder = builders[info.kind] else {
            await finishBuildFailure(site: site, generation: generation, diagnostics: [.init(file: "", line: 0, message: "No builder is configured for this site kind.")])
            return
        }
        let artifactURL = artifactDirectoryURL(projectID: site.projectID).appendingPathComponent("app")
        let projectRoot = URL(fileURLWithPath: site.path, isDirectory: true)
        switch info.kind {
        case .rust: site.setBuildingToolchain(rust.resolvedToolchain(at: projectRoot))
        case .go: site.setBuildingToolchain(go.resolvedVersion(at: projectRoot) ?? "")
        }
        do {
            let outcome = try await Task.detached(priority: .userInitiated) {
                try builder.build(info: info, projectRoot: projectRoot, artifactURL: artifactURL, output: { [site] text in
                    site.appendOutput(text)
                }, registerChild: { [site] child in
                    site.setBuildProcess(child)
                })
            }.value
            await finishBuildSuccess(site: site, generation: generation, outcome: outcome, artifactURL: artifactURL)
        } catch let failure as CompiledBuildFailure {
            await finishBuildFailure(site: site, generation: generation, diagnostics: failure.diagnostics)
        } catch {
            await finishBuildFailure(site: site, generation: generation, diagnostics: [.init(file: "", line: 0, message: error.localizedDescription)])
        }
    }

    private func sinkWithRetry(site: Site, port: Int?, body: String?) async -> Bool {
        for attempt in 0..<3 {
            if await currentRouteSink()(site.projectID, port, body) { return true }
            if attempt < 2 { try? await Task.sleep(for: .milliseconds(500)) }
        }
        return false
    }

    private func finishBuild(site: Site, generation: Int) {
        site.endBuild(generation: generation)
        if site.generation == generation, site.consumePendingRebuild() {
            launchBuildIfNeeded(site)
        }
    }

    private func finishBuildFailure(site: Site, generation: Int, diagnostics: [CompileDiagnostic]) async {
        guard site.generation == generation, !site.isStopped else {
            finishBuild(site: site, generation: generation)
            return
        }
        let resolved = diagnostics.isEmpty ? [CompileDiagnostic(file: "", line: 0, message: "The build failed. Output is shown in Vaelen.")] : diagnostics
        site.recordCompileFailure(resolved)
        let body = Self.compileErrorHTML(diagnostics: resolved, editorScheme: editorScheme())
        let applied = await sinkWithRetry(site: site, port: site.activePort ?? site.port, body: body)
        if !applied {
            site.recordRunFailure("Vaelen could not update the site route with the compile error page; the previous build keeps serving.")
        }
        finishBuild(site: site, generation: generation)
    }

    private func finishBuildSuccess(site: Site, generation: Int, outcome: CompiledBuildOutcome, artifactURL: URL) async {
        guard site.generation == generation, !site.isStopped else {
            finishBuild(site: site, generation: generation)
            return
        }
        site.recordBuildSuccess(toolchain: outcome.toolchain)
        let hadActiveChild = site.activeChildValue != nil
        let targetPort: Int
        if hadActiveChild {
            guard let spare = VaelenLoopbackPort.freePort(), spare != site.activePort else {
                site.recordRunFailure("Vaelen could not find a spare loopback port for the new build. The previous build keeps serving.")
                finishBuild(site: site, generation: generation)
                return
            }
            targetPort = spare
        } else if (1...65535).contains(site.port) {
            targetPort = site.port
        } else if let spare = VaelenLoopbackPort.freePort() {
            targetPort = spare
        } else {
            site.recordRunFailure("Vaelen could not find a free loopback port for the new build.")
            finishBuild(site: site, generation: generation)
            return
        }
        do {
            let child = try launch(site: site, artifactURL: artifactURL, port: targetPort)
            site.setCandidate(child)
            guard await waitUntilAccepting(site: site, generation: generation, port: targetPort) else {
                let exitStatus = child.terminationStatus
                _ = await Task.detached { child.terminateAndWait(timeout: 3, signal: SIGTERM) }.value
                site.recordRunFailure("The new build did not accept connections on port \(targetPort) within 10 seconds.\(exitStatus.map { " It exited with status \($0)." } ?? "") \(hadActiveChild ? "The previous build keeps serving." : "")")
                finishBuild(site: site, generation: generation)
                return
            }
            guard await sinkWithRetry(site: site, port: targetPort, body: nil) else {
                _ = await Task.detached { child.terminateAndWait(timeout: 3, signal: SIGTERM) }.value
                site.recordRunFailure("Vaelen could not switch the site route to the new build. \(hadActiveChild ? "The previous build keeps serving." : "Nothing is serving yet.")")
                finishBuild(site: site, generation: generation)
                return
            }
            let previousChild = site.swapActiveChild(child)
            site.recordRunSuccess(port: targetPort)
            if let previousChild {
                site.setPendingTermination(Task.detached { _ = previousChild.terminateAndWait(timeout: 3, signal: SIGTERM) })
            }
        } catch {
            site.recordRunFailure("The new build could not be started: \(error.localizedDescription) \(hadActiveChild ? "The previous build keeps serving." : "")")
        }
        finishBuild(site: site, generation: generation)
    }

    private func launch(site: Site, artifactURL: URL, port: Int) throws -> OwnedProjectProcess {
        let environment: [String: String]
        switch site.kind {
        case .rust:
            var env = rust.environment()
            env["PATH"] = "\(rust.cargoHomeURL.appendingPathComponent("bin").path):\(env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")"
            environment = env
        case .go:
            environment = go.environment(for: site.toolchain ?? go.defaultVersion() ?? "")
        }
        var launchEnvironment = environment
        launchEnvironment["PORT"] = String(port)
        launchEnvironment["SERVER_HOST"] = "127.0.0.1"
        launchEnvironment["SERVER_PORT"] = String(port)
        let (child, outputHandle) = try OwnedProjectProcess.launch(
            executable: artifactURL,
            arguments: [],
            workingDirectory: URL(fileURLWithPath: site.path, isDirectory: true),
            environment: launchEnvironment,
            label: "Compiled \(site.kind.rawValue) \(site.name)"
        )
        site.setCandidateOutputHandle(outputHandle)
        outputHandle.readabilityHandler = { [site] handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                site.clearOutputHandle(handle)
            } else {
                site.appendOutput(String(decoding: data, as: UTF8.self))
            }
        }
        return child
    }

    private func waitUntilAccepting(site: Site, generation: Int, port: Int) async -> Bool {
        let laravel = site.info.isLaravel
        for _ in 0..<200 {
            if site.generation != generation || site.isStopped { return false }
            if let child = site.activeCandidate, !child.isRunningAndReapedIfExited() { return false }
            if laravel ? Self.httpReady(port: port, path: "/up") : Self.acceptsConnection(port: port) {
                try? await Task.sleep(for: .milliseconds(150))
                if site.activeCandidate?.isRunningAndReapedIfExited() != true { return false }
                return laravel ? Self.httpReady(port: port, path: "/up") : Self.acceptsConnection(port: port)
            }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return laravel ? Self.httpReady(port: port, path: "/up") : Self.acceptsConnection(port: port)
    }

    static func httpReady(port: Int, path: String) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 1, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        guard withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0 else { return false }
        let request = "GET \(path) HTTP/1.0\r\nHost: 127.0.0.1\r\nConnection: close\r\n\r\n"
        guard Darwin.send(descriptor, request, request.utf8.count, 0) == request.utf8.count else { return false }
        var buffer = [UInt8](repeating: 0, count: 256)
        let count = Darwin.recv(descriptor, &buffer, buffer.count, 0)
        guard count > 0 else { return false }
        let statusLine = String(decoding: buffer.prefix(count), as: UTF8.self)
        guard let codeText = statusLine.split(separator: " ").dropFirst().first, let code = Int(codeText) else { return false }
        return (200..<500).contains(code)
    }

    private static func acceptsConnection(port: Int) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 0, tv_usec: 200_000)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = in_port_t(UInt16(port).bigEndian)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } } == 0
    }

    private func startWatcherIfNeeded(_ site: Site) {
        guard !site.hasWatcher else { return }
        site.setHasWatcher(true)
        let projectID = site.projectID
        let root = URL(fileURLWithPath: site.path, isDirectory: true)
        let kind = site.kind
        let task = Task.detached(priority: .utility) { [weak self] in
            guard let self else { return }
            var lastScan = Self.scanSources(root: root, kind: kind)
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(300))
                if Task.isCancelled { break }
                let scan = Self.scanSources(root: root, kind: kind)
                if scan != lastScan {
                    var settled = scan
                    for _ in 0..<10 {
                        try? await Task.sleep(for: .milliseconds(300))
                        if Task.isCancelled { break }
                        let next = Self.scanSources(root: root, kind: kind)
                        if next == settled { break }
                        settled = next
                    }
                    lastScan = settled
                    if await self.siteWantsWatchRebuild(projectID) {
                        await self.requestWatchRebuild(projectID)
                    }
                }
            }
        }
        site.setWatcherTask(task)
    }

    private func siteWantsWatchRebuild(_ projectID: ProjectID) -> Bool {
        guard let site = sites[projectID] else { return false }
        return !site.isStopped && site.rebuildOnSaveValue
    }

    public func requestWatchRebuild(_ projectID: ProjectID) async {
        guard let site = sites[projectID] else { return }
        launchBuildIfNeeded(site)
    }

    @discardableResult
    private func stopSite(_ site: Site) async -> Bool {
        site.beginStop()
        site.watcherTask?.cancel()
        site.setWatcherTask(nil)
        site.setHasWatcher(false)
        if let buildChild = site.buildProcessValue {
            _ = await Task.detached { buildChild.terminateAndWait(timeout: 2, signal: SIGTERM) }.value
        }
        if let buildTask = site.buildTaskValue {
            await buildTask.value
        }
        if let pending = site.pendingTerminationValue {
            await pending.value
            site.clearPendingTermination()
        }
        var clean = true
        if let child = site.activeChildValue {
            clean = await Task.detached { child.terminateAndWait(timeout: 4, signal: SIGTERM) }.value && clean
        }
        if let candidate = site.activeCandidate {
            clean = await Task.detached { candidate.terminateAndWait(timeout: 4, signal: SIGTERM) }.value && clean
        }
        site.finishStop()
        _ = await currentRouteSink()(site.projectID, site.port, nil)
        return clean
    }

    static func scanSources(root: URL, kind: CompiledSiteKind) -> [String: Double] {
        let manager = FileManager.default
        var result: [String: Double] = [:]
        let skipped: Set<String> = ["target", ".git", "node_modules", "vendor", ".vaelen", ".build"]
        let explicit = ["Cargo.toml", "Cargo.lock", "rust-toolchain.toml", "rust-toolchain", "go.mod", "go.sum", ".cargo/config.toml", ".cargo/config"]
        for name in explicit {
            let url = root.appendingPathComponent(name)
            if let values = try? url.resourceValues(forKeys: [.contentModificationDateKey]), let date = values.contentModificationDate {
                result[url.path] = date.timeIntervalSinceReferenceDate
            }
        }
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .contentModificationDateKey]) else { return result }
        var fileCount = 0
        for case let url as URL in enumerator {
            let name = url.lastPathComponent
            let isDirectory = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDirectory, skipped.contains(name) {
                enumerator.skipDescendants()
                continue
            }
            if isDirectory { continue }
            let matches: Bool
            switch kind {
            case .rust: matches = url.pathExtension == "rs"
            case .go: matches = url.pathExtension == "go"
            }
            guard matches else { continue }
            fileCount += 1
            if fileCount > 10_000 { break }
            if let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) {
                result[url.path] = date.timeIntervalSinceReferenceDate
            }
        }
        return result
    }
}

final class CompiledSiteSupervisorSite: @unchecked Sendable {
    let projectID: ProjectID
    private let layout: VaelenFilesystemLayout
    private let lock = NSLock()
    private let output = ProjectDevProcessOutput()
    private let logLock = NSLock()
    private var logHandle: FileHandle?
    private var storedName: String
    private var storedPath: String
    private var storedKind: CompiledSiteKind
    private var storedPort: Int
    private var rebuildOnSave = true
    private var stopped = true
    private var building = false
    private var pendingRebuild = false
    private var compileFailed = false
    private var failureDetail: String?
    private var errors: [CompileDiagnostic] = []
    private var toolchainValue: String?
    private var activePortValue: Int?
    private var buildSizeBytesValue: Int64?
    private var activeChild: OwnedProjectProcess?
    private var candidateChild: OwnedProjectProcess?
    private var candidateOutputHandle: FileHandle?
    private var activeOutputHandle: FileHandle?
    private var buildProcess: OwnedProjectProcess?
    private var buildingGeneration: Int?
    private var buildingToolchainValue: String?
    private var pendingTerminationTask: Task<Void, Never>?
    private var buildTask: Task<Void, Never>?
    private var watcherTaskValue: Task<Void, Never>?
    private var hasWatcherFlag = false
    private var generationValue = 0

    init(projectID: ProjectID, name: String, path: String, kind: CompiledSiteKind, port: Int, layout: VaelenFilesystemLayout) {
        self.projectID = projectID; storedName = name; storedPath = path; storedKind = kind; storedPort = port; self.layout = layout
        refreshBuildSize()
    }

    var generation: Int { lock.lock(); defer { lock.unlock() }; return generationValue }
    var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }
    var rebuildOnSaveValue: Bool { lock.lock(); defer { lock.unlock() }; return rebuildOnSave }
    var toolchain: String? { lock.lock(); defer { lock.unlock() }; return toolchainValue }
    var activePort: Int? { lock.lock(); defer { lock.unlock() }; return activePortValue }
    var port: Int { lock.lock(); defer { lock.unlock() }; return storedPort }
    var kind: CompiledSiteKind { lock.lock(); defer { lock.unlock() }; return storedKind }
    var name: String { lock.lock(); defer { lock.unlock() }; return storedName }
    var path: String { lock.lock(); defer { lock.unlock() }; return storedPath }
    var activeChildValue: OwnedProjectProcess? { lock.lock(); defer { lock.unlock() }; return activeChild }
    var activeCandidate: OwnedProjectProcess? { lock.lock(); defer { lock.unlock() }; return candidateChild }
    var buildProcessValue: OwnedProjectProcess? { lock.lock(); defer { lock.unlock() }; return buildProcess }
    var buildTaskValue: Task<Void, Never>? { lock.lock(); defer { lock.unlock() }; return buildTask }
    var buildingToolchain: String? { lock.lock(); defer { lock.unlock() }; return buildingToolchainValue }
    var watcherTask: Task<Void, Never>? { lock.lock(); defer { lock.unlock() }; return watcherTaskValue }
    var hasWatcher: Bool { lock.lock(); defer { lock.unlock() }; return hasWatcherFlag }

    func update(name: String, path: String, kind: CompiledSiteKind, port: Int) {
        lock.lock(); storedName = name; storedPath = path; storedKind = kind
        if (1...65535).contains(port) { storedPort = port }
        lock.unlock()
    }

    func update(rebuildOnSave: Bool) {
        lock.lock(); self.rebuildOnSave = rebuildOnSave; lock.unlock()
    }

    var info: CompiledSiteInfo {
        lock.lock()
        let currentPath = storedPath
        let currentKind = storedKind
        lock.unlock()
        let root = URL(fileURLWithPath: currentPath, isDirectory: true)
        if let detected = CompiledSiteDetector.inspect(root: root) { return detected }
        return .init(kind: currentKind, binaryName: root.lastPathComponent, buildDirectory: ".", moduleName: root.lastPathComponent, evidence: [])
    }

    func appendOutput(_ text: String) {
        let data = Data(text.utf8)
        output.append(data)
        logLock.lock()
        defer { logLock.unlock() }
        if logHandle == nil {
            let directory = layout.compiledLogsDirectoryURL
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("\(projectID.rawValue.uuidString).log")
            if !FileManager.default.fileExists(atPath: file.path) {
                FileManager.default.createFile(atPath: file.path, contents: nil)
            }
            logHandle = try? FileHandle(forWritingTo: file)
            try? logHandle?.seekToEnd()
        }
        try? logHandle?.write(contentsOf: data)
    }

    func setBuildTask(_ task: Task<Void, Never>) {
        lock.lock(); buildTask = task; lock.unlock()
    }

    func setBuildProcess(_ process: OwnedProjectProcess) {
        lock.lock(); buildProcess = process; lock.unlock()
    }

    func setWatcherTask(_ task: Task<Void, Never>?) {
        lock.lock(); watcherTaskValue = task; lock.unlock()
    }

    func setHasWatcher(_ value: Bool) {
        lock.lock(); hasWatcherFlag = value; lock.unlock()
    }

    func setCandidate(_ child: OwnedProjectProcess) {
        lock.lock(); candidateChild = child; lock.unlock()
    }

    func beginBuild() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if building { return false }
        building = true
        stopped = false
        buildingGeneration = generationValue
        return true
    }

    func setBuildingToolchain(_ toolchain: String?) {
        lock.lock(); buildingToolchainValue = toolchain; lock.unlock()
    }

    func setPendingTermination(_ task: Task<Void, Never>) {
        lock.lock(); pendingTerminationTask = task; lock.unlock()
    }

    func clearPendingTermination() {
        lock.lock(); pendingTerminationTask = nil; lock.unlock()
    }

    var pendingTerminationValue: Task<Void, Never>? { lock.lock(); defer { lock.unlock() }; return pendingTerminationTask }

    func markPendingRebuild() {
        lock.lock(); pendingRebuild = true; lock.unlock()
    }

    func consumePendingRebuild() -> Bool {
        lock.lock(); defer { lock.unlock() }
        let value = pendingRebuild
        pendingRebuild = false
        return value && !stopped
    }

    func endBuild(generation: Int) {
        lock.lock()
        guard buildingGeneration == generation else { lock.unlock(); return }
        building = false
        buildingGeneration = nil
        buildingToolchainValue = nil
        buildProcess = nil
        lock.unlock()
        refreshBuildSize()
    }

    func recordCompileFailure(_ diagnostics: [CompileDiagnostic]) {
        lock.lock(); errors = diagnostics; compileFailed = true; failureDetail = nil; lock.unlock()
    }

    func recordBuildSuccess(toolchain: String) {
        lock.lock(); toolchainValue = toolchain; lock.unlock()
    }

    func recordRunFailure(_ detail: String) {
        lock.lock(); failureDetail = detail; lock.unlock()
    }

    func recordRunSuccess(port: Int) {
        lock.lock(); activePortValue = port; failureDetail = nil; compileFailed = false; errors = []; lock.unlock()
    }

    func swapActiveChild(_ child: OwnedProjectProcess) -> OwnedProjectProcess? {
        lock.lock(); let previous = activeChild; activeChild = child; candidateChild = nil; activeOutputHandle = candidateOutputHandle; candidateOutputHandle = nil; lock.unlock()
        return previous
    }

    func setCandidateOutputHandle(_ handle: FileHandle) {
        lock.lock(); candidateOutputHandle = handle; lock.unlock()
    }

    func clearOutputHandle(_ handle: FileHandle) {
        lock.lock()
        if candidateOutputHandle === handle { candidateOutputHandle = nil }
        if activeOutputHandle === handle { activeOutputHandle = nil }
        lock.unlock()
    }

    func beginStop() {
        lock.lock()
        generationValue += 1
        stopped = true
        building = false
        pendingRebuild = false
        compileFailed = false
        errors = []
        failureDetail = nil
        activePortValue = nil
        lock.unlock()
    }

    func finishStop() {
        lock.lock(); activeChild = nil; candidateChild = nil; buildProcess = nil; candidateOutputHandle = nil; activeOutputHandle = nil; lock.unlock()
    }

    func isActive() -> Bool {
        lock.lock()
        let active = !stopped && (building || activeChild != nil || candidateChild != nil)
        lock.unlock()
        guard active else { return false }
        if building { return true }
        if candidateChild?.isRunningAndReapedIfExited() == true { return true }
        return activeChild?.isRunningAndReapedIfExited() == true
    }

    func refreshBuildSize() {
        let artifactDirectory = layout.compiledInstancesDirectoryURL.appendingPathComponent(projectID.rawValue.uuidString, isDirectory: true)
        var total = GoToolchainManager.directorySize(artifactDirectory)
        if storedKind == .rust, let own = RustSiteBuilder.projectBuildDirectory(at: URL(fileURLWithPath: storedPath, isDirectory: true), layout: layout) {
            total += GoToolchainManager.directorySize(own)
        }
        lock.lock(); buildSizeBytesValue = total > 0 ? total : nil; lock.unlock()
    }

    func snapshot() -> CompiledSiteSnapshot {
        lock.lock()
        let snapshotName = storedName
        let snapshotPath = storedPath
        let snapshotKind = storedKind
        let snapshotPort = storedPort
        let snapshotStopped = stopped
        let snapshotBuilding = building
        let snapshotCompileFailed = compileFailed
        let snapshotFailure = failureDetail
        let snapshotErrors = errors
        let snapshotToolchain = toolchainValue
        let snapshotActivePort = activePortValue
        let snapshotBuildSize = buildSizeBytesValue
        let child = activeChild
        lock.unlock()
        let laravelFlavor = info.isLaravel
        let running = child?.isRunningAndReapedIfExited() == true
        let state: CompiledSiteState
        if snapshotStopped {
            state = .stopped
        } else if snapshotCompileFailed {
            state = .compileFailed
        } else if running {
            state = .running
        } else if snapshotBuilding {
            state = .building
        } else if snapshotFailure != nil {
            state = .failed
        } else {
            state = .stopped
        }
        return CompiledSiteSnapshot(
            projectID: projectID,
            projectName: snapshotName,
            projectPath: snapshotPath,
            kind: snapshotKind,
            state: state,
            building: snapshotBuilding,
            port: snapshotPort,
            activePort: running ? snapshotActivePort : nil,
            processIdentifier: running ? child?.processIdentifier : nil,
            toolchain: snapshotToolchain,
            output: output.text,
            errors: snapshotErrors,
            buildSizeBytes: snapshotBuildSize,
            detail: snapshotFailure,
            isLaravel: laravelFlavor
        )
    }
}

