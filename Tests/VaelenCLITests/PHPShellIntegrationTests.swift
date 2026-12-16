import Foundation
import XCTest
@testable import VaelenCLI

final class PHPShellIntegrationTests: XCTestCase {
    func testInactiveVaelenFallsThroughToExternalPHP() throws {
        let result = try runShell(resolverExit: 3, resolverOutput: "Vaelen Core is not running.", activity: "inactive")

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "external --version\n")
        XCTAssertEqual(result.stderr, "")
    }

    func testActiveVaelenDoesNotFallThroughWhenCoreIsUnavailable() throws {
        let result = try runShell(resolverExit: 3, resolverOutput: "Vaelen Core is not running.", activity: "active")

        XCTAssertEqual(result.status, 3)
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "Vaelen Core is not running.\n")
    }

    func testRunningCoreDoesNotFallThroughWhenResolverCannotReachIt() throws {
        let result = try runShell(resolverExit: 3, resolverOutput: "Vaelen Core is not running.", activity: "active")

        XCTAssertEqual(result.status, 3)
        XCTAssertEqual(result.stdout, "")
        XCTAssertEqual(result.stderr, "Vaelen Core is not running.\n")
    }

    func testUnknownActivityDoesNotSilentlySelectExternalPHP() throws {
        let result = try runShell(resolverExit: 3, resolverOutput: "Vaelen Core is not running.", activity: nil)
        XCTAssertEqual(result.status, 3)
        XCTAssertEqual(result.stdout, "")
        XCTAssertTrue(result.stderr.contains("Vaelen activity is unknown"))
    }

    func testManagedPHPRemainsAuthoritative() throws {
        let result = try runShell(resolverExit: 0, resolverOutput: "managed", activity: "active", createManagedPHP: true)

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "managed --version\n")
        XCTAssertEqual(result.stderr, "")
    }

    func testInstalledCLIResolvesCurrentPHPWhenResolverIsMissing() throws {
        let result = try runShell(resolverExit: 0, resolverOutput: "managed", activity: "active", createManagedPHP: true, resolverExists: false, installedCLI: true)

        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "managed --version\n")
        XCTAssertEqual(result.stderr, "")
    }

    func testManagedPHPSetsItsPerVersionPHPRC() throws {
        let result = try runShell(resolverExit: 0, resolverOutput: "managed", activity: "active", createManagedPHP: true, reportManagedConfiguration: true)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.stdout.hasPrefix("managed --version ["), result.stdout)
        XCTAssertTrue(result.stdout.contains("/Library/Application Support/Vaelen/config/php/versions/8.4.23/cli.ini]"), result.stdout)
        XCTAssertEqual(result.stderr, "")
    }

    func testManagedXdebugPHPUsesItsVersionSpecificPHPRC() throws {
        let result = try runShell(resolverExit: 0, resolverOutput: "managed", activity: "active", createManagedPHP: true, reportManagedConfiguration: true, xdebugManagedPath: true)
        XCTAssertEqual(result.status, 0)
        XCTAssertTrue(result.stdout.contains("/Library/Application Support/Vaelen/config/php/versions/8.4.23/cli.ini]"), result.stdout)
        XCTAssertEqual(result.stderr, "")
    }

    func testActiveVaelenWithMissingSelectedRuntimeDoesNotFallThrough() throws {
        let result = try runShell(resolverExit: 0, resolverOutput: "missing", activity: "active")

        XCTAssertEqual(result.status, 127)
        XCTAssertEqual(result.stdout, "")
        XCTAssertTrue(result.stderr.contains("Vaelen could not resolve an executable PHP runtime"))
    }

    func testNodePassesArgumentsAndPropagatesOutputAndExitStatus() throws {
        let result = try runShell(resolverExit: 0, resolverOutput: "", activity: "active", command: "node --trace-warnings 'argument with spaces'", helperExit: 23)

        XCTAssertEqual(result.status, 23)
        XCTAssertEqual(result.stdout, "helper <node> <exec> <--> <node> <--trace-warnings> <argument with spaces>\n")
        XCTAssertEqual(result.stderr, "helper error\n")
    }

    func testNpmPassesArgumentsAndPropagatesOutputAndExitStatus() throws {
        let result = try runShell(resolverExit: 0, resolverOutput: "", activity: "active", command: "npm install 'package with spaces'", helperExit: 24)

        XCTAssertEqual(result.status, 24)
        XCTAssertEqual(result.stdout, "helper <node> <exec> <--> <npm> <install> <package with spaces>\n")
        XCTAssertEqual(result.stderr, "helper error\n")
    }

    func testBlockKindClassifiesKnownTemplates() {
        XCTAssertEqual(PHPShellIntegration.blockKind(of: Self.outdatedBlock), .outdated)
        XCTAssertEqual(PHPShellIntegration.blockKind(of: PHPShellIntegration.shellBlock), .current)
        XCTAssertEqual(PHPShellIntegration.blockKind(of: Self.outdatedBlock + "# user note\n"), .edited)
        XCTAssertEqual(PHPShellIntegration.blockKind(of: Self.outdatedBlock.replacingOccurrences(of: "\n", with: "\r\n")), .outdated)
    }

    func testOutdatedBlockReportsOutdatedAndInstallReplacesInPlace() throws {
        let fixture = try makeShellFixture(block: Self.outdatedBlock)
        defer { fixture.cleanup() }

        XCTAssertEqual(try PHPShellIntegration.status(), "Shell integration: Outdated, run val shell install or use Settings to update")
        _ = try PHPShellIntegration.install()

        let updated = try String(contentsOf: fixture.zshrc, encoding: .utf8)
        XCTAssertTrue(updated.hasPrefix("# user head\nexport EDITOR=nano\n\n"), updated)
        XCTAssertTrue(updated.contains(PHPShellIntegration.shellBlock))
        XCTAssertTrue(updated.hasSuffix("\n# user tail\nalias ll=\"ls -la\"\n"), updated)
        XCTAssertEqual(try PHPShellIntegration.blockKind(of: PHPShellIntegration.shellBlock), .current)
        XCTAssertEqual(try PHPShellIntegration.status(), "Shell integration: Enabled (zsh)")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: fixture.resolver.path))
    }

    func testEditedBlockReportsBrokenAndInstallRefuses() throws {
        let edited = PHPShellIntegration.shellBlock.replacingOccurrences(of: "Vaelen's PHP shell helper is unavailable", with: "Vaelen's PHP helper is unavailable")
        let fixture = try makeShellFixture(block: edited)
        defer { fixture.cleanup() }
        let before = try String(contentsOf: fixture.zshrc, encoding: .utf8)

        XCTAssertEqual(try PHPShellIntegration.status(), "Shell integration: Broken (block or helper is missing, modified, or not executable)")
        XCTAssertThrowsError(try PHPShellIntegration.install()) { error in
            XCTAssertTrue(String(describing: error).contains("changed by hand"), "\(error)")
        }
        XCTAssertEqual(try String(contentsOf: fixture.zshrc, encoding: .utf8), before)
        XCTAssertFalse(FileManager.default.fileExists(atPath: fixture.resolver.path))
    }

    func testInstallFromScratchThenStatusEnabledAndIdempotent() throws {
        let fixture = try makeShellFixture(block: nil)
        defer { fixture.cleanup() }

        XCTAssertEqual(try PHPShellIntegration.status(), "Shell integration: Disabled")
        _ = try PHPShellIntegration.install()
        XCTAssertEqual(try PHPShellIntegration.status(), "Shell integration: Enabled (zsh)")
        let afterFirst = try String(contentsOf: fixture.zshrc, encoding: .utf8)
        XCTAssertTrue(afterFirst.contains(PHPShellIntegration.shellBlock))
        _ = try PHPShellIntegration.install()
        XCTAssertEqual(try String(contentsOf: fixture.zshrc, encoding: .utf8), afterFirst)
    }

    private struct ShellFixture {
        var zshrc: URL
        var resolver: URL
        var root: URL
        func cleanup() {
            PHPShellIntegration.zshrcURLOverride = nil
            PHPShellIntegration.binDirectoryOverride = nil
            PHPShellIntegration.helperSourceOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
    }

    private func makeShellFixture(block: String?) throws -> ShellFixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-shell-status-\(UUID().uuidString)")
        let bin = root.appendingPathComponent("bin", isDirectory: true)
        let zshrc = root.appendingPathComponent(".zshrc")
        let helper = root.appendingPathComponent("helper-source")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try Data("#!/bin/sh\nexit 0\n".utf8).write(to: helper)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: helper.path)
        let head = "# user head\nexport EDITOR=nano\n\n"
        let tail = "\n# user tail\nalias ll=\"ls -la\"\n"
        try Data(((block.map { head + $0 } ?? head) + tail).utf8).write(to: zshrc)
        PHPShellIntegration.zshrcURLOverride = zshrc
        PHPShellIntegration.binDirectoryOverride = bin
        PHPShellIntegration.helperSourceOverride = helper
        return ShellFixture(zshrc: zshrc, resolver: bin.appendingPathComponent("vaelen-php-resolver"), root: root)
    }

    private static let outdatedBlock = #"""
    # >>> Vaelen PHP runtime resolution >>>
    function php() {
      local _vaelen_php_path
      _vaelen_php_path="$("$HOME/Library/Application Support/Vaelen/bin/vaelen-php-resolver" php resolve --path)" || return $?
      if [[ ! -x "$_vaelen_php_path" ]]; then
        print -u2 "Vaelen could not resolve an executable PHP runtime. Check that Vaelen Core is running and a PHP version is installed."
        return 127
      fi
      "$_vaelen_php_path" "$@"
    }
    # <<< Vaelen PHP runtime resolution <<<
    """#

    func testInstalledCLIHandlesNodeWhenResolverIsMissing() throws {
        let result = try runShell(resolverExit: 0, resolverOutput: "", activity: "active", command: "node --version", helperExit: 23, resolverExists: false, installedCLI: true)

        XCTAssertEqual(result.status, 23)
        XCTAssertEqual(result.stdout, "helper <node> <exec> <--> <node> <--version>\n")
        XCTAssertEqual(result.stderr, "helper error\n")
    }

    private func runShell(
        resolverExit: Int32,
        resolverOutput: String,
        activity: String?,
        createManagedPHP: Bool = false,
        reportManagedConfiguration: Bool = false,
        xdebugManagedPath: Bool = false,
        command: String = "php --version",
        helperExit: Int32? = nil,
        resolverExists: Bool = true,
        installedCLI: Bool = false
    ) throws -> (status: Int32, stdout: String, stderr: String) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vaelen-shell-tests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let bin = root.appendingPathComponent("bin")
        let resolver = root.appendingPathComponent("Library/Application Support/Vaelen/bin/vaelen-php-resolver")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: resolver.deletingLastPathComponent(), withIntermediateDirectories: true)

        let managedPath = xdebugManagedPath ? "$HOME/Library/Application Support/Vaelen/packages/php/8.4.23/.vaelen-xdebug/php" : "$HOME/Library/Application Support/Vaelen/packages/php/8.4.23/php"
        let resolverPrint = createManagedPHP ? "printf '%s\\n' \"\(managedPath)\"" : "printf '%s\\n' '\(resolverOutput)'"
        let helper = "#!/bin/sh\n\(resolverPrint)\nexit \(resolverExit)\n"
        if resolverExists {
            try executable(helper, at: resolver)
        }
        if installedCLI {
            let cli = root.appendingPathComponent("Library/Application Support/Vaelen/bin/val")
            try executable(helper, at: cli)
        }
        try executable("#!/bin/sh\nprintf 'external'\nprintf ' %s' \"$@\"\nprintf '\\n'\n", at: bin.appendingPathComponent("php"))
        if let helperExit {
            let script = "#!/bin/sh\nprintf 'helper'; for arg in \"$@\"; do printf ' <%s>' \"$arg\"; done; printf '\\n'\nprintf 'helper error\\n' >&2\nexit \(helperExit)\n"
            let target = installedCLI && !resolverExists
                ? root.appendingPathComponent("Library/Application Support/Vaelen/bin/val")
                : resolver
            try executable(script, at: target)
        }
        let activityFile = root.appendingPathComponent("Library/Application Support/Vaelen/state/activity")
        if let activity {
            try FileManager.default.createDirectory(at: activityFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data((activity + "\n").utf8).write(to: activityFile)
        }

        if createManagedPHP {
            let managedScript = reportManagedConfiguration
                ? "#!/bin/sh\ncase \"$*\" in *PHP_VERSION*) printf '8.4.23\\n'; exit 0;; esac\nprintf 'managed'; printf ' %s' \"$@\"; printf ' [%s]\\n' \"$PHPRC\"\n"
                : "#!/bin/sh\ncase \"$*\" in *PHP_VERSION*) printf '8.4.23\\n'; exit 0;; esac\nprintf 'managed'\nprintf ' %s' \"$@\"\nprintf '\\n'\n"
            try executable(managedScript, at: root.appendingPathComponent("Library/Application Support/Vaelen/packages/php/8.4.23" + (xdebugManagedPath ? "/.vaelen-xdebug/php" : "/php")))
            let ini = root.appendingPathComponent("Library/Application Support/Vaelen/config/php/versions/8.4.23/cli.ini")
            try FileManager.default.createDirectory(at: ini.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data("memory_limit = 128M\n".utf8).write(to: ini)
        }

        let script = PHPShellIntegration.shellBlock + "\n" + command + "\n"
        let process = Process()
        let stdout = Pipe()
        let stderr = Pipe()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-c", script]
        process.environment = ["HOME": root.path, "PATH": "\(bin.path):/usr/bin:/bin"]
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        process.waitUntilExit()

        return (
            process.terminationStatus,
            String(decoding: stdout.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self),
            String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        )
    }

    private func executable(_ contents: String, at url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
    }
}
