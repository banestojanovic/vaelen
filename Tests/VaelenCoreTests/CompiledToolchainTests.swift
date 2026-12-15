import XCTest
@testable import VaelenCore

final class CompiledToolchainTests: XCTestCase {
    func testGoVersionParsingAndComparison() {
        XCTAssertEqual(GoVersion("1.24")?.normalized, "1.24.0")
        XCTAssertEqual(GoVersion("1.24.5")?.normalized, "1.24.5")
        XCTAssertNil(GoVersion("1"))
        XCTAssertNil(GoVersion("1.x.0"))
        XCTAssertNil(GoVersion("go1.24"))
        XCTAssertEqual(GoVersion("1.25.0")?.compare(GoVersion("1.24.9")!), .orderedDescending)
        XCTAssertEqual(GoVersion("1.24.0")?.compare(GoVersion("1.24")!), .orderedSame)
    }

    func testGoRequiredSpecHonoursToolchainLine() throws {
        let root = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let project = root.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("module example.com/x\n\ngo 1.24\n\ntoolchain go1.25.1\n".utf8).write(to: project.appendingPathComponent("go.mod"))
        let go = GoToolchainManager(layout: layout)
        let spec = go.requiredSpec(at: project)
        XCTAssertEqual(spec.exact, "1.25.1")
        XCTAssertEqual(spec.minimum?.normalized, "1.25.1")
        XCTAssertEqual(go.resolvedVersion(at: project), "1.25.1")
    }

    func testGoResolvedVersionPicksInstalledAtOrAboveGoLine() throws {
        let root = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let go = GoToolchainManager(layout: layout)
        for version in ["1.23.4", "1.24.5"] {
            let bin = go.goExecutableURL(version)
            try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: bin)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        }
        XCTAssertEqual(go.installedVersions(), ["1.24.5", "1.23.4"])
        let project = root.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("module example.com/x\n\ngo 1.24\n".utf8).write(to: project.appendingPathComponent("go.mod"))
        XCTAssertEqual(go.resolvedVersion(at: project), "1.24.5")
        try go.setDefault("1.23.4")
        XCTAssertEqual(go.defaultVersion(), "1.23.4")
        let other = root.appendingPathComponent("other", isDirectory: true)
        try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        XCTAssertEqual(go.resolvedVersion(at: other), "1.23.4")
        try go.remove("1.23.4")
        XCTAssertEqual(go.defaultVersion(), "1.24.5")
        XCTAssertFalse(go.isInstalled("1.23.4"))
    }

    func testGoPreferredInstalledVersionFallsBackWithoutStoredDefault() throws {
        let root = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let go = GoToolchainManager(layout: layout)
        XCTAssertNil(go.preferredInstalledVersion(at: nil))
        for version in ["1.23.4", "1.24.5"] {
            let bin = go.goExecutableURL(version)
            try FileManager.default.createDirectory(at: bin.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("#!/bin/sh\n".utf8).write(to: bin)
            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.path)
        }
        let bare = root.appendingPathComponent("bare", isDirectory: true)
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        XCTAssertNil(go.defaultVersion())
        XCTAssertEqual(go.preferredInstalledVersion(at: bare), "1.24.5")
        XCTAssertEqual(go.preferredInstalledVersion(at: nil), "1.24.5")
        let minimumProject = root.appendingPathComponent("minimum", isDirectory: true)
        try FileManager.default.createDirectory(at: minimumProject, withIntermediateDirectories: true)
        try Data("module example.com/x\n\ngo 1.24\n".utf8).write(to: minimumProject.appendingPathComponent("go.mod"))
        XCTAssertEqual(go.preferredInstalledVersion(at: minimumProject), "1.24.5")
        try go.setDefault("1.23.4")
        XCTAssertEqual(go.preferredInstalledVersion(at: bare), "1.23.4")
        let exactProject = root.appendingPathComponent("exact", isDirectory: true)
        try FileManager.default.createDirectory(at: exactProject, withIntermediateDirectories: true)
        try Data("module example.com/x\n\ngo 1.23\n\ntoolchain go1.23.4\n".utf8).write(to: exactProject.appendingPathComponent("go.mod"))
        XCTAssertEqual(go.preferredInstalledVersion(at: exactProject), "1.23.4")
    }

    func testRustRequiredChannelAndInstalledListing() throws {
        let root = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let layout = VaelenFilesystemLayout(rootURL: root)
        let rust = RustToolchainManager(layout: layout)
        let project = root.appendingPathComponent("proj", isDirectory: true)
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try Data("[toolchain]\nchannel = \"1.85.0\"\ncomponents = [\"rustfmt\"]\n".utf8).write(to: project.appendingPathComponent("rust-toolchain.toml"))
        XCTAssertEqual(rust.requiredChannel(at: project), "1.85.0")
        XCTAssertEqual(rust.resolvedToolchain(at: project), "1.85.0")

        for name in ["stable-\(RustToolchainManager.targetTriple)", "nightly-2026-01-01-\(RustToolchainManager.targetTriple)"] {
            try FileManager.default.createDirectory(at: rust.rustupHomeURL.appendingPathComponent("toolchains/\(name)", isDirectory: true), withIntermediateDirectories: true)
        }
        XCTAssertEqual(rust.installedToolchains(), ["stable", "nightly-2026-01-01"])
        try Data("default_toolchain = \"stable-\(RustToolchainManager.targetTriple)\"\n".utf8).write(to: rust.rustupHomeURL.appendingPathComponent("settings.toml"))
        XCTAssertEqual(rust.defaultToolchain(), "stable")
        XCTAssertTrue(rust.isInstalled("stable"))
        XCTAssertEqual(rust.resolvedToolchain(at: root), "stable")
    }

    func testRustToolchainNameValidation() {
        XCTAssertTrue(RustToolchainManager.isValidToolchainName("stable"))
        XCTAssertTrue(RustToolchainManager.isValidToolchainName("1.85.0"))
        XCTAssertTrue(RustToolchainManager.isValidToolchainName("nightly-2026-01-01"))
        XCTAssertFalse(RustToolchainManager.isValidToolchainName("-evil"))
        XCTAssertFalse(RustToolchainManager.isValidToolchainName("../escape"))
        XCTAssertFalse(RustToolchainManager.isValidToolchainName(""))
    }

    func testRustProjectBuildDirectoryParsing() throws {
        let root = try makeLayout()
        defer { try? FileManager.default.removeItem(at: root) }
        let cargoDir = root.appendingPathComponent(".cargo", isDirectory: true)
        try FileManager.default.createDirectory(at: cargoDir, withIntermediateDirectories: true)
        try Data("[build]\nbuild-dir = \"custom-target\"\n".utf8).write(to: cargoDir.appendingPathComponent("config.toml"))
        XCTAssertEqual(RustSiteBuilder.projectBuildDirectory(at: root, layout: VaelenFilesystemLayout(rootURL: root))?.path, root.appendingPathComponent("custom-target").path)
    }

    func testGoCompilerDiagnosticsParsing() {
        let diagnostics = GoSiteBuilder.diagnostics(fromGoOutput: "# godemo\n./main.go:20:14: syntax error: unexpected {, expected )\n./other.go:3: undefined: thing\n")
        XCTAssertEqual(diagnostics.count, 2)
        XCTAssertEqual(diagnostics[0].file, "./main.go")
        XCTAssertEqual(diagnostics[0].line, 20)
        XCTAssertEqual(diagnostics[0].column, 14)
        XCTAssertTrue(diagnostics[0].message.hasPrefix("syntax error"))
        XCTAssertEqual(diagnostics[1].line, 3)
        XCTAssertNil(diagnostics[1].column)
    }

    private func makeLayout() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-toolchain-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}
