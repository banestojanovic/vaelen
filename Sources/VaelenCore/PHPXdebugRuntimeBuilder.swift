import Foundation

struct PHPXdebugRuntimePaths: Sendable {
    let directory: URL
    let cli: URL
    let fpm: URL
    let module: URL
}

enum PHPXdebugRuntimeBuilder {
    enum BuildWaitError: Error, Equatable {
        case timedOut
        case didNotExit
    }

    static let buildTimeout: TimeInterval = 1800
    static let buildExitGrace: TimeInterval = 30
    static let validationTimeout: TimeInterval = 60

    static func buildToolResource(_ name: String, in bundle: Bundle) -> URL? {
        bundle.url(forResource: name, withExtension: "tar.gz", subdirectory: "PHPXdebugBuildTools")
            ?? bundle.url(forResource: name, withExtension: "tar.gz")
    }

    static func build(
        version: String,
        requiredExtensions: [String],
        packagePath: URL,
        existingModuleDirectory: URL?,
        shouldStop: @Sendable () -> Bool,
        progress: @Sendable () -> Void,
        processStarted: @Sendable (OwnedProjectProcess?) -> Void,
        logDestination: URL? = nil,
        timeout: TimeInterval = buildTimeout
    ) throws -> PHPXdebugRuntimePaths {
        guard let parsedVersion = PHPVersion(version), parsedVersion.isStable else {
            throw PHPModuleError.validationFailed("Xdebug can only be built for a stable PHP version.")
        }
        guard let available = try? URL(fileURLWithPath: NSTemporaryDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage,
              available >= 5_000_000_000 else {
            throw PHPModuleError.validationFailed("At least 5 GB of free space is needed to build Xdebug for PHP \(version).")
        }
        guard let spcResource = buildToolResource("spc", in: Bundle.module),
              let pkgconfResource = buildToolResource("pkgconf", in: Bundle.module) else {
            throw PHPModuleError.validationFailed("Vaelen's Xdebug build tools are unavailable.")
        }

        let manager = FileManager.default
        let work = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("vaelen-php-xdebug-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? manager.removeItem(at: work) }

        let tools = work.appendingPathComponent("tools", isDirectory: true)
        let output = work.appendingPathComponent("output", isDirectory: true)
        try manager.createDirectory(at: tools, withIntermediateDirectories: true)
        try manager.createDirectory(at: output, withIntermediateDirectories: true)
        let spcArchive = tools.appendingPathComponent("spc.tar.gz")
        let pkgconfArchive = tools.appendingPathComponent("pkgconf.tar.gz")
        try manager.copyItem(at: spcResource, to: spcArchive)
        try manager.copyItem(at: pkgconfResource, to: pkgconfArchive)
        try extract(spcArchive, into: tools)
        try extract(pkgconfArchive, into: tools)
        let spc = tools.appendingPathComponent("spc")
        let pkgconf = tools.appendingPathComponent("pkgconf")
        let pkgConfig = tools.appendingPathComponent("pkg-config")
        try manager.copyItem(at: pkgconf, to: pkgConfig)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: spc.path)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pkgconf.path)
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pkgConfig.path)

        let logURL = work.appendingPathComponent("build.log")
        guard manager.createFile(atPath: logURL.path, contents: nil), let log = FileHandle(forWritingAtPath: logURL.path) else {
            throw PHPModuleError.validationFailed("The Xdebug build log could not be created.")
        }
        defer { try? log.close() }
        let phpSourceURL = "https://www.php.net/distributions/php-\(version).tar.xz"
        let arguments = [
            "build:php", requiredExtensions.sorted().joined(separator: ","),
            "--build-cli", "--build-fpm", "--build-shared=xdebug",
            "--dl-with-php=\(parsedVersion.family)", "--dl-custom-url=php-src:\(phpSourceURL)",
            "--dl-prefer-binary", "--dl-parallel=8", "--dl-retry=2", "--no-interaction", "-v"
        ]
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = tools.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"
        environment["SPC_CMD_VAR_PHP_EMBED_TYPE"] = "static"
        environment["SPC_CMD_VAR_PHP_MAKE_EXTRA_LDFLAGS"] = "-Wl,-export_dynamic"

        let child = try OwnedProjectProcess.launch(executable: spc, arguments: arguments, workingDirectory: work, environment: environment, label: "Xdebug build for PHP \(version)", output: log)
        processStarted(child)
        let terminationStatus: Int32
        do {
            terminationStatus = try waitForBuildChild(child, timeout: timeout, exitGrace: buildExitGrace, shouldStop: shouldStop, progress: progress)
        } catch {
            processStarted(nil)
            copyBuildLog(from: logURL, to: logDestination)
            let details = buildLogDetails(logURL)
            let tail = details.isEmpty ? "" : " Build output: \(details)"
            switch error as? BuildWaitError {
            case .timedOut:
                throw PHPModuleError.processFailed("Xdebug build for PHP \(version) timed out after \(Int(timeout)) seconds and was stopped.\(tail)")
            case .didNotExit:
                throw PHPModuleError.processFailed("Xdebug build for PHP \(version) did not exit and was stopped.\(tail)")
            case nil:
                throw error
            }
        }
        processStarted(nil)
        copyBuildLog(from: logURL, to: logDestination)
        guard !shouldStop() else { throw PHPModuleError.processFailed("The Xdebug build was stopped because Vaelen is shutting down.") }
        guard terminationStatus == 0 else {
            let details = buildLogDetails(logURL)
            throw PHPModuleError.processFailed("Xdebug could not be built for PHP \(version).\(details.isEmpty ? "" : " Build output: \(details)")")
        }

        let buildRoot = work.appendingPathComponent("buildroot", isDirectory: true)
        let builtModules = buildRoot.appendingPathComponent("modules", isDirectory: true)
        let stagedModules = output.appendingPathComponent("modules", isDirectory: true)
        try manager.createDirectory(at: stagedModules, withIntermediateDirectories: true)
        let builtCLI = buildRoot.appendingPathComponent("bin/php")
        let builtFPM = buildRoot.appendingPathComponent("bin/php-fpm")
        let builtXdebug = builtModules.appendingPathComponent("xdebug.so")
        guard manager.isExecutableFile(atPath: builtCLI.path), manager.isExecutableFile(atPath: builtFPM.path), manager.isReadableFile(atPath: builtXdebug.path) else {
            throw PHPModuleError.validationFailed("The Xdebug build completed without a usable PHP CLI, PHP-FPM, or extension module.")
        }
        guard !shouldStop() else { throw PHPModuleError.processFailed("The Xdebug build was stopped because Vaelen is shutting down.") }
        try manager.copyItem(at: builtCLI, to: output.appendingPathComponent("php"))
        try manager.copyItem(at: builtFPM, to: output.appendingPathComponent("php-fpm"))
        try manager.copyItem(at: builtXdebug, to: stagedModules.appendingPathComponent("xdebug.so"))
        if let existingModuleDirectory, manager.fileExists(atPath: existingModuleDirectory.path) {
            for item in try manager.contentsOfDirectory(at: existingModuleDirectory, includingPropertiesForKeys: nil) where item.pathExtension == "so" && item.lastPathComponent != "xdebug.so" {
                let destination = stagedModules.appendingPathComponent(item.lastPathComponent)
                if !manager.fileExists(atPath: destination.path) { try manager.copyItem(at: item, to: destination) }
            }
        }

        let staged = PHPXdebugRuntimePaths(directory: output, cli: output.appendingPathComponent("php"), fpm: output.appendingPathComponent("php-fpm"), module: stagedModules.appendingPathComponent("xdebug.so"))
        try validate(staged, version: version)
        let final = packagePath.appendingPathComponent(".vaelen-xdebug", isDirectory: true)
        guard !manager.fileExists(atPath: final.path) else {
            throw PHPModuleError.validationFailed("A PHP \(version) Xdebug runtime directory already exists but could not be verified. Vaelen left it unchanged.")
        }
        guard !shouldStop() else { throw PHPModuleError.processFailed("The Xdebug build was stopped because Vaelen is shutting down.") }
        let cliLink = packagePath.appendingPathComponent("php-xdebug")
        guard !manager.fileExists(atPath: cliLink.path), (try? manager.destinationOfSymbolicLink(atPath: cliLink.path)) == nil else {
            throw PHPModuleError.validationFailed("The PHP package already contains a path reserved for its Xdebug runtime. Vaelen left it unchanged.")
        }
        try manager.moveItem(at: output, to: final)
        do {
            try manager.createSymbolicLink(atPath: cliLink.path, withDestinationPath: ".vaelen-xdebug/php")
        } catch {
            try? manager.removeItem(at: cliLink)
            try? manager.moveItem(at: final, to: output)
            throw error
        }
        return PHPXdebugRuntimePaths(directory: final, cli: cliLink, fpm: final.appendingPathComponent("php-fpm"), module: final.appendingPathComponent("modules/xdebug.so"))
    }

    static func waitForBuildChild(
        _ child: OwnedProjectProcess,
        timeout: TimeInterval,
        exitGrace: TimeInterval,
        shouldStop: @Sendable () -> Bool,
        progress: @Sendable () -> Void
    ) throws -> Int32 {
        let deadline = Date().addingTimeInterval(timeout)
        var timedOut = false
        while child.isRunningAndReapedIfExited() {
            if shouldStop() { break }
            if Date() >= deadline {
                timedOut = true
                break
            }
            progress()
            Thread.sleep(forTimeInterval: 0.1)
        }
        if timedOut {
            terminateBuildChild(child)
            throw BuildWaitError.timedOut
        }
        if shouldStop() {
            terminateBuildChild(child)
        }
        let graceDeadline = Date().addingTimeInterval(exitGrace)
        while Date() < graceDeadline {
            if let status = child.terminationStatus, !child.hasLiveOwnedDescendants { return status }
            Thread.sleep(forTimeInterval: 0.1)
        }
        terminateBuildChild(child)
        let finalDeadline = Date().addingTimeInterval(10)
        while Date() < finalDeadline {
            if let status = child.terminationStatus, !child.hasLiveOwnedDescendants { return status }
            Thread.sleep(forTimeInterval: 0.1)
        }
        if let status = child.terminationStatus { return status }
        throw BuildWaitError.didNotExit
    }

    private static func terminateBuildChild(_ child: OwnedProjectProcess) {
        if !child.terminateAndWait(timeout: 5, signal: SIGTERM) {
            _ = child.terminateAndWait(timeout: 5, signal: SIGKILL)
        }
    }

    private static func copyBuildLog(from source: URL, to destination: URL?) {
        guard let destination else { return }
        let manager = FileManager.default
        try? manager.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? manager.removeItem(at: destination)
        try? manager.copyItem(at: source, to: destination)
    }

    private static func buildLogDetails(_ logURL: URL) -> String {
        (try? String(contentsOf: logURL, encoding: .utf8))?.split(separator: "\n").suffix(12).joined(separator: "\n") ?? ""
    }

    static func paths(packagePath: URL) -> PHPXdebugRuntimePaths {
        let directory = packagePath.appendingPathComponent(".vaelen-xdebug", isDirectory: true)
        return PHPXdebugRuntimePaths(directory: directory, cli: packagePath.appendingPathComponent("php-xdebug"), fpm: directory.appendingPathComponent("php-fpm"), module: directory.appendingPathComponent("modules/xdebug.so"))
    }

    private static func extract(_ archive: URL, into directory: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/tar")
        process.arguments = ["-xzf", archive.path, "-C", directory.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PHPModuleError.validationFailed("Vaelen could not prepare the Xdebug build tools.") }
    }

    static func isAvailable(_ paths: PHPXdebugRuntimePaths, manager: FileManager = .default) -> Bool {
        manager.isExecutableFile(atPath: paths.cli.path) && manager.isExecutableFile(atPath: paths.fpm.path) && manager.isReadableFile(atPath: paths.module.path)
    }

    static func validate(_ paths: PHPXdebugRuntimePaths, version: String, timeout: TimeInterval = validationTimeout) throws {
        let cli = try run(paths.cli, arguments: ["-n", "-d", "extension_dir=\(paths.module.deletingLastPathComponent().path)", "-d", "zend_extension=\(paths.module.path)", "--ri", "xdebug"], timeout: timeout)
        let versionOutput = try run(paths.cli, arguments: ["-n", "-v"], timeout: timeout)
        guard cli.status == 0, cli.output.contains("Xdebug"), versionOutput.status == 0, versionOutput.output.contains("PHP \(version)") else {
            throw PHPModuleError.validationFailed("The rebuilt PHP CLI could not load Xdebug for PHP \(version).")
        }
        let fpm = try run(paths.fpm, arguments: ["-n", "-d", "extension_dir=\(paths.module.deletingLastPathComponent().path)", "-d", "zend_extension=\(paths.module.path)", "-m"], timeout: timeout)
        guard fpm.status == 0, fpm.output.split(whereSeparator: \.isNewline).contains(where: { $0.lowercased() == "xdebug" }) else {
            throw PHPModuleError.validationFailed("The rebuilt PHP-FPM could not load Xdebug for PHP \(version).")
        }
    }

    private static func run(_ executable: URL, arguments: [String], timeout: TimeInterval) throws -> (status: Int32, output: String) {
        let process = Process()
        let output = Pipe()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["PHP_INI_SCAN_DIR": ""]) { _, value in value }
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning {
            if Date() >= deadline {
                process.terminate()
                let terminateDeadline = Date().addingTimeInterval(5)
                while process.isRunning && Date() < terminateDeadline {
                    Thread.sleep(forTimeInterval: 0.05)
                }
                if process.isRunning {
                    Darwin.kill(process.processIdentifier, SIGKILL)
                    let killDeadline = Date().addingTimeInterval(5)
                    while process.isRunning && Date() < killDeadline {
                        Thread.sleep(forTimeInterval: 0.05)
                    }
                }
                throw PHPModuleError.validationFailed("Validating the Xdebug build timed out after \(Int(timeout)) seconds.")
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        return (process.terminationStatus, String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? "")
    }
}
