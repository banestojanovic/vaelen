import Foundation

public struct ProjectFrameworkDetector: @unchecked Sendable {
    private let fileManager: FileManager

    public init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
    }

    public func inspect(root: URL) -> ProjectFrameworkInspection {
        if isWordPress(root) {
            return .init(
                framework: "WordPress",
                confidence: .high,
                evidence: ["wp-admin/", "wp-includes/", wordpressConfigurationMarker(root)],
                suggestedDocumentRoot: ""
            )
        }

        let composer = jsonObject(at: root.appendingPathComponent("composer.json"))
        let composerRequirements = (composer?["require"] as? [String: Any] ?? [:])
            .merging(composer?["require-dev"] as? [String: Any] ?? [:]) { current, _ in current }
        let package = jsonObject(at: root.appendingPathComponent("package.json"))
        let packageDependencies = (package?["dependencies"] as? [String: Any] ?? [:])
            .merging(package?["devDependencies"] as? [String: Any] ?? [:]) { current, _ in current }
        if composerRequirements["symfony/framework-bundle"] != nil {
            return .init(framework: "Symfony", confidence: .high, evidence: ["composer.json symfony/framework-bundle"], suggestedDocumentRoot: "public/")
        }
        if composerRequirements["drupal/core"] != nil || fileManager.fileExists(atPath: root.appendingPathComponent("core/lib/Drupal.php").path) {
            return .init(framework: "Drupal", confidence: .high, evidence: ["Drupal core marker"], suggestedDocumentRoot: "web/")
        }
        if composerRequirements["magento/product-community-edition"] != nil || composerRequirements["magento/product-enterprise-edition"] != nil {
            return .init(framework: "Magento", confidence: .high, evidence: ["composer.json Magento product package"], suggestedDocumentRoot: "pub/")
        }

        let markers = [
            "artisan": fileManager.fileExists(atPath: root.appendingPathComponent("artisan").path),
            "composer.json": fileManager.fileExists(atPath: root.appendingPathComponent("composer.json").path),
            "bootstrap/": isDirectory(root.appendingPathComponent("bootstrap", isDirectory: true)),
            "config/": isDirectory(root.appendingPathComponent("config", isDirectory: true)),
            "public/index.php": fileManager.fileExists(atPath: root.appendingPathComponent("public/index.php").path)
        ]
        let hasRootPHP = fileManager.fileExists(atPath: root.appendingPathComponent("index.php").path)
        var evidence = markers.filter(\.value).map(\.key).sorted()
        var composerPHP: String?
        if let object = jsonObject(at: root.appendingPathComponent("composer.json")),
           let requirements = object["require"] as? [String: Any] {
            if let php = requirements["php"] as? String {
                composerPHP = php
                evidence.append("composer.json require.php")
            }
            if requirements["laravel/framework"] as? String != nil {
                evidence.append("composer.json laravel/framework")
            }
        }
        let laravel = markers["artisan"] == true
            && markers["bootstrap/"] == true
            && markers["config/"] == true
            && markers["public/index.php"] == true
        if laravel {
            return .init(framework: "Laravel", confidence: .high, evidence: Array(Set(evidence)).sorted(), suggestedDocumentRoot: "public/", composerPHPRequirement: composerPHP)
        }
        if hasRootPHP {
            return .init(framework: "Generic PHP", confidence: .medium, evidence: Array(Set(evidence + ["index.php"])).sorted(), suggestedDocumentRoot: "", composerPHPRequirement: composerPHP)
        }
        if markers["public/index.php"] == true {
            return .init(framework: "Generic PHP", confidence: .medium, evidence: Array(Set(evidence)).sorted(), suggestedDocumentRoot: "public/", composerPHPRequirement: composerPHP)
        }
        if markers.values.filter({ $0 }).count >= 2 {
            return .init(framework: "Generic PHP", confidence: .medium, evidence: Array(Set(evidence)).sorted(), suggestedDocumentRoot: isDirectory(root.appendingPathComponent("public", isDirectory: true)) ? "public/" : nil, composerPHPRequirement: composerPHP)
        }

        if let compiled = CompiledSiteDetector.inspect(root: root) {
            switch compiled.kind {
            case .rust:
                return .init(framework: compiled.isLaravel ? "Laravel Rust" : "Rust", confidence: .high, evidence: compiled.evidence)
            case .go:
                return .init(framework: compiled.isLaravel ? "Laravel Go" : "Go", confidence: .high, evidence: compiled.evidence)
            }
        }
        if let node = inspectNodeWebProject(root, package: package, dependencies: packageDependencies) { return node }
        return .init(framework: "Generic/Unknown", confidence: .low, evidence: evidence, composerPHPRequirement: composerPHP)
    }

    public func isRecognizedProject(_ inspection: ProjectFrameworkInspection) -> Bool {
        inspection.confidence == .high || inspection.confidence == .medium
    }

    private func isWordPress(_ root: URL) -> Bool {
        let configured = fileManager.fileExists(atPath: root.appendingPathComponent("wp-config.php").path)
            || fileManager.fileExists(atPath: root.appendingPathComponent("wp-config-sample.php").path)
        return configured
            && isDirectory(root.appendingPathComponent("wp-admin", isDirectory: true))
            && isDirectory(root.appendingPathComponent("wp-includes", isDirectory: true))
    }

    private func wordpressConfigurationMarker(_ root: URL) -> String {
        fileManager.fileExists(atPath: root.appendingPathComponent("wp-config.php").path) ? "wp-config.php" : "wp-config-sample.php"
    }

    private func inspectNodeWebProject(_ root: URL, package: [String: Any]?, dependencies: [String: Any]) -> ProjectFrameworkInspection? {
        guard package != nil else { return nil }
        let frameworks: [(key: String, name: String)] = [
            ("expo", "Expo"), ("react-native", "React Native"), ("@angular/core", "Angular"),
            ("next", "Next.js"), ("nuxt", "Nuxt"), ("@sveltejs/kit", "SvelteKit"),
            ("astro", "Astro"), ("react", "React"), ("vue", "Vue")
        ]
        guard let match = frameworks.first(where: { dependencies[$0.key] != nil }) else { return nil }
        return .init(framework: match.name, confidence: .medium, evidence: ["package.json \(match.key)"])
    }

    private func jsonObject(at url: URL) -> [String: Any]? {
        guard let values = try? url.resourceValues(forKeys: [.fileSizeKey]), (values.fileSize ?? 0) <= 1_000_000,
              let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return object
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

public struct CompiledSiteInfo: Equatable, Sendable {
    public let kind: CompiledSiteKind
    public let binaryName: String
    public let buildDirectory: String
    public let moduleName: String
    public let evidence: [String]
    public let isLaravel: Bool

    public init(kind: CompiledSiteKind, binaryName: String, buildDirectory: String, moduleName: String, evidence: [String], isLaravel: Bool = false) {
        self.kind = kind; self.binaryName = binaryName; self.buildDirectory = buildDirectory; self.moduleName = moduleName; self.evidence = evidence; self.isLaravel = isLaravel
    }
}

public enum CompiledSiteDetector {
    public static func inspect(root: URL) -> CompiledSiteInfo? {
        if let rust = inspectRust(root: root) { return rust }
        return inspectGo(root: root)
    }

    private static func inspectRust(root: URL) -> CompiledSiteInfo? {
        guard let text = textFile(root.appendingPathComponent("Cargo.toml")) else { return nil }
        var section = ""
        var packageName: String?
        var binaryName: String?
        var isLaravel = false
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") {
                section = line
                continue
            }
            if section == "[package]", packageName == nil, let value = tomlStringValue(line, key: "name") {
                packageName = value
            }
            if section == "[[bin]]", binaryName == nil, let value = tomlStringValue(line, key: "name") {
                binaryName = value
            }
            if section.contains("dependencies"), Self.isLaravelRustDependencyLine(line) {
                isLaravel = true
            }
        }
        guard let packageName, !packageName.isEmpty else { return nil }
        let resolvedBinary = binaryName ?? packageName
        var evidence = ["Cargo.toml package \(packageName)"]
        if binaryName != nil { evidence.append("Cargo.toml [[bin]] \(resolvedBinary)") }
        if isLaravel { evidence.append("Cargo.toml laravel-rust dependency") }
        return .init(kind: .rust, binaryName: resolvedBinary, buildDirectory: ".", moduleName: packageName, evidence: evidence, isLaravel: isLaravel)
    }

    private static func isLaravelRustDependencyLine(_ line: String) -> Bool {
        for key in ["laravel-rust", "\"laravel-rust\""] where line.hasPrefix(key) {
            let rest = line.dropFirst(key.count)
            if rest.first?.isWhitespace == true || rest.hasPrefix("=") { return true }
        }
        return false
    }

    private static func inspectGo(root: URL) -> CompiledSiteInfo? {
        guard let text = textFile(root.appendingPathComponent("go.mod")) else { return nil }
        let moduleName = text.components(separatedBy: "\n")
            .first { $0.trimmingCharacters(in: .whitespaces).hasPrefix("module ") }?
            .trimmingCharacters(in: .whitespaces)
            .dropFirst("module ".count)
            .trimmingCharacters(in: .whitespaces)
        guard let moduleName, !moduleName.isEmpty else { return nil }
        let isLaravel = text.components(separatedBy: "\n").contains { line in
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            let stripped = trimmed.hasPrefix("require ") ? String(trimmed.dropFirst("require ".count)) : trimmed
            return stripped.hasPrefix("go.laravel.com ") || stripped == "go.laravel.com"
        }
        var evidence = ["go.mod module \(moduleName)"]
        if isLaravel { evidence.append("go.mod go.laravel.com requirement") }
        if hasMainPackage(at: root) {
            evidence.append("package main")
            return .init(kind: .go, binaryName: URL(fileURLWithPath: moduleName).lastPathComponent, buildDirectory: ".", moduleName: moduleName, evidence: evidence, isLaravel: isLaravel)
        }
        let cmdDirectory = root.appendingPathComponent("cmd", isDirectory: true)
        let candidates = ((try? FileManager.default.contentsOfDirectory(at: cmdDirectory, includingPropertiesForKeys: [.isDirectoryKey])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for candidate in candidates where hasMainPackage(at: candidate) {
            var cmdEvidence = evidence
            cmdEvidence.append("cmd/\(candidate.lastPathComponent) package main")
            return .init(kind: .go, binaryName: candidate.lastPathComponent, buildDirectory: "cmd/\(candidate.lastPathComponent)", moduleName: moduleName, evidence: cmdEvidence, isLaravel: isLaravel)
        }
        return nil
    }

    private static func hasMainPackage(at directory: URL) -> Bool {
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return false }
        let goFiles = files.filter { $0.pathExtension == "go" && !$0.lastPathComponent.hasSuffix("_test.go") }
        guard !goFiles.isEmpty else { return false }
        var hasMainDeclaration = false
        var hasFuncMain = false
        for file in goFiles {
            guard let text = textFile(file) else { continue }
            if text.components(separatedBy: "\n").contains(where: { $0.trimmingCharacters(in: .whitespaces).hasPrefix("package main") }) { hasMainDeclaration = true }
            if text.contains("func main(") { hasFuncMain = true }
        }
        return hasMainDeclaration && hasFuncMain
    }

    private static func textFile(_ url: URL) -> String? {
        guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true, (values.fileSize ?? Int.max) <= 1_000_000,
              let data = try? Data(contentsOf: url), let text = String(data: data, encoding: .utf8) else { return nil }
        return text
    }

    private static func tomlStringValue(_ line: String, key: String) -> String? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("\(key) =") || trimmed.hasPrefix("\(key)=")
        else { return nil }
        guard let separator = trimmed.firstIndex(of: "=") else { return nil }
        var value = trimmed[trimmed.index(after: separator)...].trimmingCharacters(in: .whitespaces)
        if let comment = value.firstIndex(of: "#") { value = String(value[..<comment]).trimmingCharacters(in: .whitespaces) }
        guard value.hasPrefix("\"") || value.hasPrefix("'") else { return nil }
        let quote = value.first!
        guard let end = value.dropFirst().firstIndex(of: quote) else { return nil }
        return String(value[value.index(after: value.startIndex)..<end])
    }
}
