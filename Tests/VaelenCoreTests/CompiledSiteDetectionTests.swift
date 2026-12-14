import XCTest
@testable import VaelenCore

final class CompiledSiteDetectionTests: XCTestCase {
    func testRustProjectWithBinTargetIsDetected() throws {
        let root = try makeProject(files: [
            "Cargo.toml": "[package]\nname = \"axum-demo\"\nversion = \"0.1.0\"\nedition = \"2021\"\n\n[[bin]]\nname = \"server\"\npath = \"src/main.rs\"\n",
            "src/main.rs": "fn main() {}\n"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let info = try XCTUnwrap(CompiledSiteDetector.inspect(root: root))
        XCTAssertEqual(info.kind, .rust)
        XCTAssertEqual(info.binaryName, "server")
        XCTAssertEqual(info.moduleName, "axum-demo")
        let inspection = ProjectFrameworkDetector().inspect(root: root)
        XCTAssertEqual(inspection.framework, "Rust")
        XCTAssertEqual(inspection.confidence, .high)
    }

    func testRustProjectWithoutBinUsesPackageName() throws {
        let root = try makeProject(files: [
            "Cargo.toml": "[package]\nname = \"plain-app\"\nversion = \"0.1.0\"\n"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertEqual(CompiledSiteDetector.inspect(root: root)?.binaryName, "plain-app")
    }

    func testWorkspaceOnlyCargoTomlIsNotASite() throws {
        let root = try makeProject(files: [
            "Cargo.toml": "[workspace]\nmembers = [\"crates/a\"]\n"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(CompiledSiteDetector.inspect(root: root))
    }

    func testGoProjectWithMainPackageIsDetected() throws {
        let root = try makeProject(files: [
            "go.mod": "module example.com/hello\n\ngo 1.24\n",
            "main.go": "package main\n\nfunc main() {}\n"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let info = try XCTUnwrap(CompiledSiteDetector.inspect(root: root))
        XCTAssertEqual(info.kind, .go)
        XCTAssertEqual(info.buildDirectory, ".")
        XCTAssertEqual(ProjectFrameworkDetector().inspect(root: root).framework, "Go")
    }

    func testGoProjectWithCmdMainIsDetected() throws {
        let root = try makeProject(files: [
            "go.mod": "module example.com/multi\n\ngo 1.24\n",
            "cmd/api/main.go": "package main\n\nfunc main() {}\n",
            "internal/lib/lib.go": "package lib\n"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let info = try XCTUnwrap(CompiledSiteDetector.inspect(root: root))
        XCTAssertEqual(info.buildDirectory, "cmd/api")
        XCTAssertEqual(info.binaryName, "api")
    }

    func testGoModuleWithoutMainPackageIsNotASite() throws {
        let root = try makeProject(files: [
            "go.mod": "module example.com/lib\n\ngo 1.24\n",
            "lib.go": "package lib\n"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertNil(CompiledSiteDetector.inspect(root: root))
    }

    func testRouteCompileErrorBodyRoundTripsAndLegacyJSONDecodes() throws {
        let route = Route(hostname: "app.test", target: .http(host: "127.0.0.1", port: 4321), tls: .local, compileErrorBody: "<html>broken</html>")
        let data = try JSONEncoder().encode(route)
        XCTAssertEqual(try JSONDecoder().decode(Route.self, from: data), route)
        let legacy = #"{"id":{"rawValue":"\#(RouteID().rawValue.uuidString)"},"hostname":"app.test","target":{"kind":"http","host":"127.0.0.1","port":4321},"tls":"local"}"#
        let decoded = try JSONDecoder().decode(Route.self, from: Data(legacy.utf8))
        XCTAssertNil(decoded.compileErrorBody)
        XCTAssertEqual(decoded.hostname, "app.test")
    }

    func testLaravelRustDependencyIsDetectedAndLabelled() throws {
        let root = try makeProject(files: [
            "Cargo.toml": "[package]\nname = \"laravel-rust-app\"\nversion = \"0.1.0\"\nedition = \"2024\"\n\n[dependencies]\nlaravel-rust = { version = \"0.3\", features = [\"redis\"] }\nserde = \"1\"\n",
            "src/main.rs": "fn main() {}\n"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let info = try XCTUnwrap(CompiledSiteDetector.inspect(root: root))
        XCTAssertEqual(info.kind, .rust)
        XCTAssertTrue(info.isLaravel)
        XCTAssertEqual(ProjectFrameworkDetector().inspect(root: root).framework, "Laravel Rust")
    }

    func testLaravelGoRequirementIsDetectedAndLabelled() throws {
        let root = try makeProject(files: [
            "go.mod": "module app\n\ngo 1.27\n\nrequire go.laravel.com v0.3.0\n",
            "main.go": "package main\n\nfunc main() {}\n"
        ])
        defer { try? FileManager.default.removeItem(at: root) }
        let info = try XCTUnwrap(CompiledSiteDetector.inspect(root: root))
        XCTAssertEqual(info.kind, .go)
        XCTAssertTrue(info.isLaravel)
        XCTAssertEqual(ProjectFrameworkDetector().inspect(root: root).framework, "Laravel Go")
    }

    func testPlainCompiledSitesAreNotLaravel() throws {
        let rustRoot = try makeProject(files: [
            "Cargo.toml": "[package]\nname = \"plain\"\nversion = \"0.1.0\"\n\n[dependencies]\nserde = \"1\"\n"
        ])
        defer { try? FileManager.default.removeItem(at: rustRoot) }
        XCTAssertFalse(try XCTUnwrap(CompiledSiteDetector.inspect(root: rustRoot)).isLaravel)
        let goRoot = try makeProject(files: [
            "go.mod": "module example.com/plain\n\ngo 1.24\n\nrequire github.com/example/lib v1.0.0\n",
            "main.go": "package main\n\nfunc main() {}\n"
        ])
        defer { try? FileManager.default.removeItem(at: goRoot) }
        XCTAssertFalse(try XCTUnwrap(CompiledSiteDetector.inspect(root: goRoot)).isLaravel)
    }

    private func makeProject(files: [String: String]) throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-compiled-detect-\(UUID().uuidString)", isDirectory: true)
        for (path, contents) in files {
            let url = root.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: url)
        }
        return root
    }
}
