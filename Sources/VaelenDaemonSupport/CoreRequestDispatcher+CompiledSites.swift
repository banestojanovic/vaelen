import Foundation
import OSLog
import VaelenCore
import VaelenIPC

extension CoreRequestDispatcher {
    func projectCompiledSite(_ params: ProjectCompiledSiteParams) async throws -> ProjectCompiledSiteResult {
        let project = try await resolveProject(selector: params.selector, workingDirectory: params.workingDirectory)
        guard let projectID = project.id else { throw IPCErrorPayload(code: .invalidRequest, message: "Link this project before managing its compiled site.") }
        guard let assigned = try await registry.assignCompiledSiteIfNeeded(for: project) else {
            return .init(compiledSite: nil)
        }
        guard let compiledSites else { throw IPCErrorPayload(code: .internalError, message: "Compiled site supervision is unavailable in this Core.") }
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        let isLaravel = CompiledSiteDetector.inspect(root: root)?.isLaravel == true
        switch params.compiledAction {
        case .inspect:
            let snapshot = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
            return .init(compiledSite: snapshot)
        case .start:
            if isLaravel {
                stopLaravelDevIfRunning(projectID: projectID)
                applyServerEnvironment(project: project, hostname: params.hostname ?? routeHostname(projectID: projectID), port: assigned.port)
            }
            let snapshot = await compiledSites.start(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port, rebuildOnSave: params.rebuildOnSave ?? true)
            if isLaravel {
                Task { await self.startCompiledAux(project: project, kind: assigned.kind) }
            }
            return .init(compiledSite: snapshot)
        case .stop:
            try? await stopProjectDevProcesses(projectID: projectID, projectPath: project.rootPath.string)
            if let snapshot = await compiledSites.stop(projectID: projectID) { return .init(compiledSite: snapshot) }
            return .init(compiledSite: await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port))
        case .rebuild:
            let devKey = ProjectDevProcessKey(projectID: projectID, command: .laravelDev)
            if projectDevProcesses[devKey]?.snapshot().state == .running {
                let snapshot = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
                return .init(compiledSite: snapshot, detail: "Laravel Dev is running this project. Stop Laravel Dev before rebuilding with Vaelen.")
            }
            if let snapshot = await compiledSites.rebuild(projectID: projectID, rebuildOnSave: params.rebuildOnSave) { return .init(compiledSite: snapshot) }
            return .init(compiledSite: await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port))
        case .route:
            return try await compiledSiteRoute(project: project, projectID: projectID, assigned: assigned, params: params)
        case .runCommand:
            guard let commandName = params.commandName, !commandName.isEmpty else {
                throw IPCErrorPayload(code: .invalidRequest, message: "Choose a command to run.")
            }
            let arguments = [commandName] + (params.commandArguments ?? [])
            let output = await runCompiledCommand(project: project, kind: assigned.kind, arguments: arguments)
            let snapshot = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
            return .init(compiledSite: snapshot, commandOutput: output.text, commandExitCode: output.exitCode, detail: output.exitCode == 0 ? nil : "The command exited with status \(output.exitCode).")
        case .commandList:
            let output = await runCompiledCommand(project: project, kind: assigned.kind, arguments: ["list"], timeout: 60)
            let commands = output.exitCode == 0 ? LaravelCommandList.parse(output.text) : []
            let snapshot = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
            return .init(compiledSite: snapshot, commandOutput: output.text, commandExitCode: output.exitCode, availableCommands: commands, detail: commands.isEmpty ? "Vaelen found no commands. Start the site once so it builds, then try again." : nil)
        case .configureEnvironment:
            let snapshot = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
            guard isLaravel else {
                return .init(compiledSite: snapshot, detail: "Only Laravel Rust and Go projects use Vaelen server environment values.")
            }
            let hostname = params.hostname ?? routeHostname(projectID: projectID)
            var updates = LaravelEnvironmentEditor.serverUpdates(hostname: hostname ?? "", port: assigned.port)
            if hostname == nil { updates = updates.filter { $0.key != "APP_URL" } }
            let detail = try applyEnvironmentUpdates(project: project, updates: updates)
            return .init(compiledSite: snapshot, detail: detail)
        case .useManagedDatabase:
            let detail = try await useManagedDatabase(project: project, kindString: params.databaseKind ?? "postgres")
            let snapshot = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
            return .init(compiledSite: snapshot, detail: detail)
        case .useManagedRedis:
            let detail = try await useManagedRedis(project: project)
            let snapshot = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
            return .init(compiledSite: snapshot, detail: detail)
        case .profile:
            return try await profileCompiledSite(project: project, projectID: projectID, assigned: assigned)
        case .stopProfile:
            return try await stopProfileCompiledSite(project: project, projectID: projectID, assigned: assigned)
        case .advisories:
            return try await compiledAdvisories(project: project, projectID: projectID, assigned: assigned)
        }
    }

    func routeHostname(projectID: ProjectID) -> String? {
        routeIntents.values.first(where: { $0.projectID == projectID.rawValue })?.route.hostname
    }

    func applyEnvironmentUpdates(project: Project, updates: [(key: String, value: String)], conditionalUpdates: [(key: String, value: String)] = []) throws -> String {
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        let store = ProjectEnvironmentFileStore()
        let snapshot: ProjectEnvironmentFileSnapshot
        do {
            snapshot = try store.inspect(projectRoot: root, projectName: project.name)
        } catch {
            throw IPCErrorPayload(code: .invalidRequest, message: "Vaelen could not read this project's .env file: \(error.localizedDescription)")
        }
        let existing = LaravelEnvironmentEditor.parseExisting(contents: snapshot.contents)
        var effective = updates
        for update in conditionalUpdates where existing[update.key] != nil { effective.append(update) }
        let changed = effective.filter { existing[$0.key] != $0.value }
        guard !changed.isEmpty else {
            return "\(effective.map(\.key).joined(separator: ", ")) already match in .env."
        }
        let merged = LaravelEnvironmentEditor.merged(contents: snapshot.contents, updates: changed)
        do {
            _ = try store.save(projectRoot: root, projectName: project.name, contents: merged, expectedRevision: snapshot.revision, confirmed: true)
        } catch ProjectEnvironmentFileError.changed {
            throw IPCErrorPayload(code: .invalidRequest, message: "The .env file changed while Vaelen was updating it. Try again.")
        } catch {
            throw IPCErrorPayload(code: .invalidRequest, message: "Vaelen could not update .env: \(error.localizedDescription)")
        }
        return "Wrote \(changed.map(\.key).joined(separator: ", ")) to .env."
    }

    func applyServerEnvironment(project: Project, hostname: String?, port: Int) {
        var updates = LaravelEnvironmentEditor.serverUpdates(hostname: hostname ?? "", port: port)
        if hostname == nil { updates = updates.filter { $0.key != "APP_URL" } }
        _ = try? applyEnvironmentUpdates(project: project, updates: updates)
    }

    func applyReverbEnvironment(project: Project) {
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        guard let snapshot = try? ProjectEnvironmentFileStore().inspect(projectRoot: root, projectName: project.name) else { return }
        let existing = LaravelEnvironmentEditor.parseExisting(contents: snapshot.contents)
        _ = try? applyEnvironmentUpdates(project: project, updates: LaravelEnvironmentEditor.reverbUpdates(existing: existing))
    }

    func useManagedDatabase(project: Project, kindString: String) throws -> String {
        let database = LaravelEnvironmentEditor.databaseName(forProjectName: project.name)
        switch kindString {
        case "postgres":
            guard let postgresql, let repository = serviceInstances else {
                throw IPCErrorPayload(code: .invalidRequest, message: "Managed PostgreSQL is unavailable in this Core.")
            }
            let records = (try? repository.instances().filter { $0.id.kind == .postgresql }) ?? []
            for record in records where (try? postgresql.status(id: record.id).health) == "healthy" {
                let port = record.endpoint.portNumbers.first
                if ((try? postgresql.databaseNames(id: record.id)) ?? []).contains(database) == false {
                    try postgresql.createDatabase(id: record.id, named: database)
                }
                let url = LaravelEnvironmentEditor.postgresURL(port: port, database: database)
                let summary = try applyEnvironmentUpdates(project: project, updates: [("DATABASE_URL", url)], conditionalUpdates: [("DB_CONNECTION", "postgres")])
                return "\(summary) It points at managed PostgreSQL \(record.id.name.value), database \(database)."
            }
            throw IPCErrorPayload(code: .invalidRequest, message: "No managed PostgreSQL instance is running. Start one in Settings, then try again.")
        case "mysql":
            guard let mysql else {
                throw IPCErrorPayload(code: .invalidRequest, message: "Managed MySQL is unavailable in this Core.")
            }
            let status = mysql.status()
            guard status.state == .running, status.health == "healthy", status.port > 0 else {
                throw IPCErrorPayload(code: .invalidRequest, message: "Managed MySQL is not running. Start it in Settings, then try again.")
            }
            if ((try? mysql.databaseNamesForProject()) ?? []).contains(database) == false {
                try mysql.createProjectDatabase(named: database)
            }
            let url = LaravelEnvironmentEditor.mysqlURL(port: status.port, database: database)
            let summary = try applyEnvironmentUpdates(project: project, updates: [("DATABASE_URL", url)], conditionalUpdates: [("DB_CONNECTION", "mysql")])
            return "\(summary) It points at managed MySQL, database \(database)."
        case "sqlite":
            let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
            let directory = root.appendingPathComponent("database", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let file = directory.appendingPathComponent("database.sqlite")
            let url = LaravelEnvironmentEditor.sqliteURL(absolutePath: file.path)
            let summary = try applyEnvironmentUpdates(project: project, updates: [("DATABASE_URL", url)], conditionalUpdates: [("DB_CONNECTION", "sqlite")])
            return "\(summary) It points at this project's SQLite database file."
        default:
            throw IPCErrorPayload(code: .invalidRequest, message: "Choose postgres, mysql, or sqlite.")
        }
    }

    func useManagedRedis(project: Project) throws -> String {
        guard let valkey, let repository = serviceInstances else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Managed Valkey is unavailable in this Core.")
        }
        let records = (try? repository.instances().filter { $0.id.kind == .valkey }) ?? []
        for record in records where (try? valkey.status(id: record.id).health) == "healthy" {
            let port = record.endpoint.portNumbers.first
            let url = LaravelEnvironmentEditor.redisURL(port: port)
            let summary = try applyEnvironmentUpdates(project: project, updates: [("REDIS_URL", url)])
            return "\(summary) It points at managed Valkey \(record.id.name.value)."
        }
        throw IPCErrorPayload(code: .invalidRequest, message: "No managed Valkey instance is running. Start one in Settings, then try again.")
    }

    func compiledToolchainEnvironment(kind: CompiledSiteKind, projectRoot: URL) -> [String: String] {
        switch kind {
        case .rust:
            guard let rust else { return ProcessInfo.processInfo.environment }
            var environment = rust.environment()
            environment["PATH"] = "\(rust.cargoHomeURL.appendingPathComponent("bin").path):\(environment["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")"
            return environment
        case .go:
            guard let go else { return ProcessInfo.processInfo.environment }
            return go.environment(for: go.resolvedVersion(at: projectRoot) ?? go.defaultVersion() ?? "")
        }
    }

    func runCompiledCommand(project: Project, kind: CompiledSiteKind, arguments: [String], timeout: TimeInterval = 180) async -> (text: String, exitCode: Int32) {
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        guard let compiledSites, let projectID = project.id else {
            return ("Compiled site supervision is unavailable in this Core.", -1)
        }
        let artifact = await compiledSites.compiledArtifactURL(projectID: projectID)
        let executable: URL
        let finalArguments: [String]
        let environment: [String: String]
        if FileManager.default.isExecutableFile(atPath: artifact.path) {
            executable = artifact
            finalArguments = arguments
            environment = compiledToolchainEnvironment(kind: kind, projectRoot: root)
        } else if kind == .rust, let rust {
            executable = rust.cargoExecutableURL
            finalArguments = ["run", "--quiet", "--"] + arguments
            environment = compiledToolchainEnvironment(kind: kind, projectRoot: root)
        } else if kind == .go, let go {
            let version = go.resolvedVersion(at: root) ?? go.defaultVersion() ?? ""
            executable = go.goExecutableURL(version)
            finalArguments = ["run", "."] + arguments
            environment = go.environment(for: version)
        } else {
            return ("Vaelen's \(kind.rawValue) toolchain is unavailable in this Core.", -1)
        }
        do {
            let (child, outputHandle) = try OwnedProjectProcess.launch(executable: executable, arguments: finalArguments, workingDirectory: root, environment: environment, label: "\(project.name) command")
            final class Box: @unchecked Sendable {
                var data = Data()
                let lock = NSLock()
                func snapshotText() -> String {
                    lock.lock()
                    defer { lock.unlock() }
                    return String(decoding: data, as: UTF8.self)
                }
            }
            let box = Box()
            outputHandle.readabilityHandler = { source in
                let chunk = source.availableData
                guard !chunk.isEmpty else { source.readabilityHandler = nil; return }
                box.lock.lock()
                box.data.append(chunk)
                if box.data.count > 512 * 1024 { box.data.removeFirst(box.data.count - 512 * 1024) }
                box.lock.unlock()
            }
            let deadline = Date().addingTimeInterval(timeout)
            while child.isRunningAndReapedIfExited() {
                if Date() > deadline {
                    _ = child.terminateAndWait(timeout: 3, signal: SIGTERM)
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            outputHandle.readabilityHandler = nil
            return (box.snapshotText(), child.terminationStatus ?? -1)
        } catch {
            return (error.localizedDescription, -1)
        }
    }

    func compiledCommandList(project: Project, kind: CompiledSiteKind) async -> [String] {
        let result = await runCompiledCommand(project: project, kind: kind, arguments: ["list"], timeout: 60)
        guard result.exitCode == 0 else { return [] }
        return LaravelCommandList.parse(result.text)
    }

    func captureToolOutput(executable: URL, arguments: [String], environment: [String: String], workingDirectory: URL, timeout: TimeInterval = 600) async -> (text: String, exitCode: Int32) {
        do {
            let (child, outputHandle) = try OwnedProjectProcess.launch(executable: executable, arguments: arguments, workingDirectory: workingDirectory, environment: environment, label: executable.lastPathComponent)
            final class Box: @unchecked Sendable {
                var data = Data()
                let lock = NSLock()
                func snapshotText() -> String {
                    lock.lock()
                    defer { lock.unlock() }
                    return String(decoding: data, as: UTF8.self)
                }
            }
            let box = Box()
            outputHandle.readabilityHandler = { source in
                let chunk = source.availableData
                guard !chunk.isEmpty else { source.readabilityHandler = nil; return }
                box.lock.lock()
                box.data.append(chunk)
                if box.data.count > 2 * 1024 * 1024 { box.data.removeFirst(box.data.count - 2 * 1024 * 1024) }
                box.lock.unlock()
            }
            let deadline = Date().addingTimeInterval(timeout)
            while child.isRunningAndReapedIfExited() {
                if Date() > deadline {
                    _ = child.terminateAndWait(timeout: 3, signal: SIGTERM)
                    break
                }
                try? await Task.sleep(for: .milliseconds(100))
            }
            outputHandle.readabilityHandler = nil
            return (box.snapshotText(), child.terminationStatus ?? -1)
        } catch {
            return (error.localizedDescription, -1)
        }
    }

    func ensureSamply() async throws -> URL {
        guard let rust else { throw IPCErrorPayload(code: .internalError, message: "Vaelen's Rust toolchain is unavailable in this Core.") }
        let samply = rust.samplyExecutableURL
        if FileManager.default.isExecutableFile(atPath: samply.path) { return samply }
        guard FileManager.default.isExecutableFile(atPath: rust.cargoExecutableURL.path) else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Install the Rust toolchain in Settings › Rust, then retry.")
        }
        let home = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path)
        let install = await captureToolOutput(executable: rust.cargoExecutableURL, arguments: ["install", "samply"], environment: compiledToolchainEnvironment(kind: .rust, projectRoot: home), workingDirectory: home, timeout: 900)
        guard install.exitCode == 0, FileManager.default.isExecutableFile(atPath: samply.path) else {
            throw IPCErrorPayload(code: .internalError, message: "Vaelen could not install samply into its Rust toolchain folder: \(install.text.suffix(400))")
        }
        _ = await captureToolOutput(executable: samply, arguments: ["setup"], environment: compiledToolchainEnvironment(kind: .rust, projectRoot: home), workingDirectory: home, timeout: 120)
        return samply
    }

    func ensureCargoAudit() async throws -> URL {
        guard let rust else { throw IPCErrorPayload(code: .internalError, message: "Vaelen's Rust toolchain is unavailable in this Core.") }
        let audit = rust.cargoAuditExecutableURL
        if FileManager.default.isExecutableFile(atPath: audit.path) { return audit }
        guard FileManager.default.isExecutableFile(atPath: rust.cargoExecutableURL.path) else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Install the Rust toolchain in Settings › Rust, then retry.")
        }
        let home = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path)
        let install = await captureToolOutput(executable: rust.cargoExecutableURL, arguments: ["install", "cargo-audit"], environment: compiledToolchainEnvironment(kind: .rust, projectRoot: home), workingDirectory: home, timeout: 900)
        guard install.exitCode == 0, FileManager.default.isExecutableFile(atPath: audit.path) else {
            throw IPCErrorPayload(code: .internalError, message: "Vaelen could not install cargo-audit into its Rust toolchain folder: \(install.text.suffix(400))")
        }
        return audit
    }

    func ensureGovulncheck() async throws -> URL {
        guard let go else { throw IPCErrorPayload(code: .internalError, message: "Vaelen's Go toolchain is unavailable in this Core.") }
        let checker = go.govulncheckExecutableURL
        if FileManager.default.isExecutableFile(atPath: checker.path) { return checker }
        guard let goVersion = go.defaultVersion(), FileManager.default.isExecutableFile(atPath: go.goExecutableURL(goVersion).path) else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Install the Go toolchain in Settings › Go, then retry.")
        }
        let version = goVersion
        let home = URL(fileURLWithPath: FileManager.default.homeDirectoryForCurrentUser.path)
        let install = await captureToolOutput(executable: go.goExecutableURL(version), arguments: ["install", "golang.org/x/vuln/cmd/govulncheck@latest"], environment: go.environment(for: version), workingDirectory: home, timeout: 600)
        guard install.exitCode == 0, FileManager.default.isExecutableFile(atPath: checker.path) else {
            throw IPCErrorPayload(code: .internalError, message: "Vaelen could not install govulncheck into its Go folder: \(install.text.suffix(400))")
        }
        return checker
    }

    func freeLocalPort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return Int.random(in: 20000...40000) }
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketPointer in
                bind(fd, socketPointer, length)
            }
        }
        guard bound == 0 else { return Int.random(in: 20000...40000) }
        var boundAddress = sockaddr_in()
        let named = withUnsafeMutablePointer(to: &boundAddress) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { socketPointer in
                getsockname(fd, socketPointer, &length)
            }
        }
        guard named == 0 else { return Int.random(in: 20000...40000) }
        return Int(UInt16(bigEndian: boundAddress.sin_port))
    }

    func profileCompiledSite(project: Project, projectID: ProjectID, assigned: (kind: CompiledSiteKind, port: Int)) async throws -> ProjectCompiledSiteResult {
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        let snapshot = await compiledSites?.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
        guard let info = CompiledSiteDetector.inspect(root: root) else {
            throw IPCErrorPayload(code: .invalidRequest, message: "Vaelen could not detect a compiled site in this project.")
        }
        let buildDirectory = root.appendingPathComponent(info.buildDirectory, isDirectory: true)
        let binary: URL
        switch assigned.kind {
        case .rust:
            guard let rust else { throw IPCErrorPayload(code: .internalError, message: "Vaelen's Rust toolchain is unavailable in this Core.") }
            var environment = compiledToolchainEnvironment(kind: .rust, projectRoot: root)
            environment["CARGO_PROFILE_RELEASE_DEBUG"] = "2"
            let build = await captureToolOutput(executable: rust.cargoExecutableURL, arguments: ["build", "--release", "--quiet"], environment: environment, workingDirectory: buildDirectory, timeout: 1200)
            guard build.exitCode == 0 else {
                throw IPCErrorPayload(code: .internalError, message: "The release build failed: \(build.text.suffix(600))")
            }
            binary = buildDirectory.appendingPathComponent("target/release/\(info.binaryName)")
        case .go:
            guard let go else { throw IPCErrorPayload(code: .internalError, message: "Vaelen's Go toolchain is unavailable in this Core.") }
            let version = go.resolvedVersion(at: root) ?? go.defaultVersion() ?? ""
            let directory = VaelenFilesystemLayout().cacheDirectoryURL.appendingPathComponent("profile/\(projectID.rawValue.uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let output = directory.appendingPathComponent("profile-app")
            let build = await captureToolOutput(executable: go.goExecutableURL(version), arguments: ["build", "-o", output.path, "."], environment: go.environment(for: version), workingDirectory: buildDirectory, timeout: 600)
            guard build.exitCode == 0 else {
                throw IPCErrorPayload(code: .internalError, message: "The Go build failed: \(build.text.suffix(600))")
            }
            binary = output
        }
        guard FileManager.default.isExecutableFile(atPath: binary.path) else {
            throw IPCErrorPayload(code: .internalError, message: "The profile build did not produce \(binary.lastPathComponent).")
        }
        if profileRecordings[projectID] != nil {
            return .init(compiledSite: snapshot, detail: "Recording — use your site now. It stops automatically after 30 seconds.", profileRecording: true)
        }
        guard let compiledSites else {
            throw IPCErrorPayload(code: .internalError, message: "Compiled site supervision is unavailable in this Core.")
        }
        let samply = try await ensureSamply()
        if let previous = profileProcesses.removeValue(forKey: projectID), previous.isRunning {
            previous.terminate()
        }
        profileURLs.removeValue(forKey: projectID)
        profileDurations.removeValue(forKey: projectID)
        let directory = VaelenFilesystemLayout().cacheDirectoryURL.appendingPathComponent("profile/\(projectID.rawValue.uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let logURL = directory.appendingPathComponent("samply.log")
        FileManager.default.createFile(atPath: logURL.path, contents: nil)
        guard let logHandle = try? FileHandle(forWritingTo: logURL) else {
            throw IPCErrorPayload(code: .internalError, message: "Vaelen could not prepare the profile log.")
        }
        var environment = compiledToolchainEnvironment(kind: assigned.kind, projectRoot: root)
        if let envURL = try? ProjectEnvironmentFileStore().inspect(projectRoot: root, projectName: project.name) {
            for (key, value) in LaravelEnvironmentEditor.parseExisting(contents: envURL.contents) {
                environment[key] = value
            }
        }
        var appPort = freeLocalPort()
        while appPort == assigned.port || appPort == snapshot?.activePort {
            appPort = freeLocalPort()
        }
        environment["SERVER_HOST"] = "127.0.0.1"
        environment["SERVER_PORT"] = String(appPort)
        environment["APP_URL"] = "http://127.0.0.1:\(appPort)"
        var profilerPort = freeLocalPort()
        while profilerPort == appPort || profilerPort == assigned.port || profilerPort == snapshot?.activePort {
            profilerPort = freeLocalPort()
        }
        let process = Process()
        process.executableURL = samply
        process.arguments = ["record", "--port", String(profilerPort), "--no-open", "--", binary.path]
        process.environment = environment
        process.currentDirectoryURL = root
        process.standardOutput = logHandle
        process.standardError = logHandle
        do {
            try process.run()
        } catch {
            throw IPCErrorPayload(code: .internalError, message: "Vaelen could not start samply: \(error.localizedDescription)")
        }
        func stopLaunchedInstance() async {
            let children = await captureToolOutput(executable: URL(fileURLWithPath: "/usr/bin/pgrep"), arguments: ["-P", String(process.processIdentifier)], environment: ProcessInfo.processInfo.environment, workingDirectory: root, timeout: 10)
            for line in children.text.split(separator: "\n") {
                if let childPID = Int32(line.trimmingCharacters(in: .whitespaces)) {
                    kill(childPID, SIGINT)
                }
            }
            if process.isRunning { process.terminate() }
        }
        guard await compiledSites.routeToProfilePort(projectID: projectID, port: appPort) else {
            await stopLaunchedInstance()
            let log = (try? String(contentsOf: logURL, encoding: .utf8)) ?? ""
            throw IPCErrorPayload(code: .internalError, message: "The profile instance did not start serving, so the site route was left unchanged. \(log.suffix(300))")
        }
        profileRecordings[projectID] = ProfileRecording(process: process, appPort: appPort, profilerPort: profilerPort, logURL: logURL, root: root, startedAt: Date())
        let stopTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            _ = try? await self?.finishProfileRecording(projectID: projectID)
        }
        profileStopTasks[projectID] = stopTask
        return .init(compiledSite: snapshot, detail: "Recording — use your site now. It stops automatically after 30 seconds.", profileRecording: true)
    }

    func finishProfileRecording(projectID: ProjectID) async throws -> String {
        guard let recording = profileRecordings.removeValue(forKey: projectID) else {
            if let url = profileURLs[projectID] { return url }
            throw IPCErrorPayload(code: .invalidRequest, message: "No profile recording is in progress for this project.")
        }
        profileFinishing.insert(projectID)
        defer { profileFinishing.remove(projectID) }
        profileDurations[projectID] = max(1, Int(Date().timeIntervalSince(recording.startedAt).rounded()))
        profileStopTasks.removeValue(forKey: projectID)?.cancel()
        guard let compiledSites else {
            throw IPCErrorPayload(code: .internalError, message: "Compiled site supervision is unavailable in this Core.")
        }
        guard await compiledSites.restoreSupervisedRoute(projectID: projectID) else {
            profileRecordings[projectID] = recording
            throw IPCErrorPayload(code: .internalError, message: "Vaelen could not switch the site route back to the supervised build, so the recording was left running. Try Stop again.")
        }
        let process = recording.process
        profileProcesses[projectID] = process
        let children = await captureToolOutput(executable: URL(fileURLWithPath: "/usr/bin/pgrep"), arguments: ["-P", String(process.processIdentifier)], environment: ProcessInfo.processInfo.environment, workingDirectory: recording.root, timeout: 10)
        for line in children.text.split(separator: "\n") {
            if let childPID = Int32(line.trimmingCharacters(in: .whitespaces)) {
                kill(childPID, SIGINT)
            }
        }
        let profilerURL = "http://127.0.0.1:\(recording.profilerPort)"
        profileURLs[projectID] = profilerURL
        let deadline = Date().addingTimeInterval(90)
        while Date() < deadline {
            if !process.isRunning {
                profileURLs.removeValue(forKey: projectID)
                let log = (try? String(contentsOf: recording.logURL, encoding: .utf8)) ?? ""
                throw IPCErrorPayload(code: .internalError, message: "samply stopped before serving the profiler: \(log.suffix(400))")
            }
            var request = URLRequest(url: URL(string: profilerURL + "/")!, timeoutInterval: 3)
            request.httpMethod = "GET"
            if let (_, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 {
                profileURLs[projectID] = profilerURL
                return profilerURL
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        throw IPCErrorPayload(code: .internalError, message: "samply did not start serving the profiler within 90 seconds.")
    }

    func stopProfileCompiledSite(project: Project, projectID: ProjectID, assigned: (kind: CompiledSiteKind, port: Int)) async throws -> ProjectCompiledSiteResult {
        let snapshot = await compiledSites?.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
        let url: String
        if profileRecordings[projectID] != nil {
            url = try await finishProfileRecording(projectID: projectID)
        } else if let existing = profileURLs[projectID] {
            url = existing
        } else if profileFinishing.contains(projectID) {
            let deadline = Date().addingTimeInterval(95)
            var found: String?
            while Date() < deadline {
                if let existing = profileURLs[projectID] { found = existing; break }
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard let found else {
                throw IPCErrorPayload(code: .internalError, message: "The profile recording stopped but samply did not serve the profiler in time.")
            }
            url = found
        } else {
            return .init(compiledSite: snapshot, detail: "No profile recording is in progress.", profileRecording: false)
        }
        let seconds = profileDurations[projectID] ?? 0
        let detail = "Recorded for \(seconds) seconds. The profile data stayed on this Mac; the profiler view loads from profiler.firefox.com."
        return .init(compiledSite: snapshot, detail: detail, profileURL: url, profileRecording: false)
    }

    func compiledAdvisories(project: Project, projectID: ProjectID, assigned: (kind: CompiledSiteKind, port: Int)) async throws -> ProjectCompiledSiteResult {
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        let snapshot = await compiledSites?.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
        switch assigned.kind {
        case .rust:
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent("Cargo.lock").path) else {
                return .init(compiledSite: snapshot, detail: "No Cargo.lock to check.", advisories: [])
            }
            let audit = try await ensureCargoAudit()
            let result = await captureToolOutput(executable: audit, arguments: ["audit", "--json"], environment: compiledToolchainEnvironment(kind: .rust, projectRoot: root), workingDirectory: root, timeout: 600)
            guard result.exitCode == 0 || result.exitCode == 1 else {
                throw IPCErrorPayload(code: .internalError, message: "cargo audit failed: \(result.text.suffix(600))")
            }
            let findings = CompiledAdvisories.parseCargoAuditJSON(Data(result.text.utf8))
            let detail = findings.isEmpty ? "No known advisories in Cargo.lock." : "Found \(findings.count) known \(findings.count == 1 ? "advisory" : "advisories") in Cargo.lock."
            return .init(compiledSite: snapshot, detail: detail, advisories: findings)
        case .go:
            guard let go else { throw IPCErrorPayload(code: .internalError, message: "Vaelen's Go toolchain is unavailable in this Core.") }
            guard FileManager.default.fileExists(atPath: root.appendingPathComponent("go.mod").path) else {
                return .init(compiledSite: snapshot, detail: "No go.mod to check.", advisories: [])
            }
            let checker = try await ensureGovulncheck()
            let version = go.resolvedVersion(at: root) ?? go.defaultVersion() ?? ""
            let result = await captureToolOutput(executable: checker, arguments: ["-json", "./..."], environment: go.environment(for: version), workingDirectory: root, timeout: 600)
            guard result.exitCode == 0 || result.exitCode == 3 else {
                throw IPCErrorPayload(code: .internalError, message: "govulncheck failed: \(result.text.suffix(600))")
            }
            let findings = CompiledAdvisories.parseGovulncheckJSON(Data(result.text.utf8))
            let detail = findings.isEmpty ? "No known vulnerabilities found by govulncheck." : "Found \(findings.count) known \(findings.count == 1 ? "vulnerability" : "vulnerabilities") by govulncheck."
            return .init(compiledSite: snapshot, detail: detail, advisories: findings)
        }
    }

    func startCompiledAux(project: Project, kind: CompiledSiteKind) async {
        guard let projectID = project.id, let compiledSites else { return }
        let root = URL(fileURLWithPath: project.rootPath.string, isDirectory: true)
        let packageFile = root.appendingPathComponent("package.json")
        if let data = try? Data(contentsOf: packageFile),
           let package = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let scripts = package["scripts"] as? [String: Any], scripts["dev:vite"] is String {
            _ = try? await projectDevProcess(.init(selector: projectID.rawValue.uuidString, workingDirectory: project.rootPath.string, command: .vite, action: .start))
        }
        let artifact = await compiledSites.compiledArtifactURL(projectID: projectID)
        var waits = 0
        while !FileManager.default.isExecutableFile(atPath: artifact.path), waits < 480 {
            try? await Task.sleep(for: .milliseconds(500))
            waits += 1
        }
        guard FileManager.default.isExecutableFile(atPath: artifact.path) else { return }
        let assignedPort = (try? await registry.compiledSite(for: projectID))?.port ?? 0
        let snapshot = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: kind, port: assignedPort)
        guard snapshot.state != .stopped else { return }
        let commands = await compiledCommandList(project: project, kind: kind)
        if commands.contains("queue:work") {
            _ = try? await projectDevProcess(.init(selector: projectID.rawValue.uuidString, workingDirectory: project.rootPath.string, command: .queueWorker, action: .start))
        }
    }

    func stopLaravelDevIfRunning(projectID: ProjectID) {
        let key = ProjectDevProcessKey(projectID: projectID, command: .laravelDev)
        if let session = projectDevProcesses[key] { _ = session.stop() }
    }

    func restartCompiledAuxAfterSwitch(projectID: ProjectID, port: Int) async {
        guard lastAuxRestartPort[projectID] != port else { return }
        lastAuxRestartPort[projectID] = port
        guard let project = try? await registry.linkedProject(id: projectID),
              CompiledSiteDetector.inspect(root: project.rootPath.url)?.isLaravel == true else { return }
        for command in [ProjectDevProcessCommand.queueWorker, .scheduleWorker] {
            let key = ProjectDevProcessKey(projectID: projectID, command: command)
            guard let session = projectDevProcesses[key], session.snapshot().state == .running else { continue }
            _ = session.stop()
            _ = try? await projectDevProcess(.init(selector: projectID.rawValue.uuidString, workingDirectory: project.rootPath.string, command: command, action: .start))
        }
    }

    func compiledSiteRoute(project: Project, projectID: ProjectID, assigned: (kind: CompiledSiteKind, port: Int), params: ProjectCompiledSiteParams) async throws -> ProjectCompiledSiteResult {
        let snapshot = await compiledSites?.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port)
        if let existing = routeIntents.values.first(where: { $0.projectID == projectID.rawValue }) {
            return .init(compiledSite: snapshot, route: existing.route)
        }
        guard let repository = routeRepository else { throw IPCErrorPayload(code: .internalError, message: "Route persistence is unavailable.") }
        let hostname = try Self.compiledHostname(params.hostname ?? project.name)
        if let conflict = routeIntents.values.first(where: { $0.route.hostname == hostname }) {
            throw IPCErrorPayload(code: .invalidRequest, message: "Hostname \(hostname) is already owned by route \(conflict.route.id); no route was changed.")
        }
        let activePort = snapshot?.activePort ?? assigned.port
        let route = try Route(hostname: hostname, target: .http(host: "127.0.0.1", port: activePort), tls: params.secure == true ? .local : .disabled).validated()
        let intent = RouteIntent(route: route, projectID: projectID.rawValue, projectPath: project.rootPath.string)
        try repository.upsert(intent)
        routeIntents[route.id] = intent
        if (await router.status()).state == .running {
            try await router.reconcile(routes: routeIntents.values.map(\.route))
        }
        if let compiledSites, let refreshed = await compiledSites.snapshot(projectID: projectID, name: project.name, path: project.rootPath.string, kind: assigned.kind, port: assigned.port).activePort, refreshed != activePort,
           case .http(let host, _) = route.target, let corrected = try? Route(id: route.id, hostname: route.hostname, target: .http(host: host, port: refreshed), tls: route.tls, compileErrorBody: route.compileErrorBody).validated() {
            let correctedIntent = RouteIntent(route: corrected, projectID: projectID.rawValue, projectPath: project.rootPath.string)
            try repository.upsert(correctedIntent)
            routeIntents[corrected.id] = correctedIntent
            if (await router.status()).state == .running {
                try? await router.reconcile(routes: routeIntents.values.map(\.route))
            }
            return .init(compiledSite: snapshot, route: corrected)
        }
        return .init(compiledSite: snapshot, route: route)
    }

    static func compiledHostname(_ raw: String) throws -> String {
        var slug = ""
        var previousWasDash = true
        for character in raw.lowercased() {
            if character.isLetter || character.isNumber {
                slug.append(character)
                previousWasDash = false
            } else if !previousWasDash {
                slug.append("-")
                previousWasDash = true
            }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty { slug = "app" }
        let hostname = "\(slug).test"
        _ = try Route(hostname: hostname, target: .http(host: "127.0.0.1", port: 8080)).validated()
        return hostname
    }
}
