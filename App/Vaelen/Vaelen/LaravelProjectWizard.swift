import SwiftUI
import AppKit
import VaelenIPC
import VaelenCore

struct LaravelProjectWizard: View {
    private enum WizardFlavor: String, CaseIterable { case php = "PHP", rust = "Rust", go = "Go" }
    private enum WizardDatabase: String, CaseIterable { case postgres = "PostgreSQL", sqlite = "SQLite", none = "None" }

    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var flavor: WizardFlavor = .php
    @State private var databaseChoice: WizardDatabase = .sqlite
    @State private var databaseChoiceTouched = false
    @State private var projectName = "my-app"
    @State private var parentDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Code", isDirectory: true).path
    @State private var output = ""
    @State private var error: String?
    @State private var isBusy = false
    @State private var isPreparing = false
    @State private var isRunning = false
    @State private var process: Process?

    private var projectPath: String { URL(fileURLWithPath: parentDirectory, isDirectory: true).appendingPathComponent(projectName).standardizedFileURL.path }

    private var databaseKind: String? {
        switch databaseChoice {
        case .postgres: "postgres"
        case .sqlite: "sqlite"
        case .none: nil
        }
    }

    private var compiledBannerDetail: String {
        let base = "Vaelen will write SERVER_HOST, SERVER_PORT and APP_URL to its .env."
        return databaseChoice == .none ? base : base + " It will create a managed \(databaseChoice.rawValue) database, point DATABASE_URL at it, and run migrations."
    }

    private func applyDefaultDatabaseChoice() {
        guard !databaseChoiceTouched else { return }
        databaseChoice = model.postgresqlPackageInstalled ? .postgres : .sqlite
    }
    private var validName: Bool { projectName.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("New Laravel Project").font(.system(size: 15, weight: .semibold))
            Text(flavor == .php ? "Create a Laravel application with Composer, then add it to Vaelen Projects." : "Create a Laravel application with the Laravel CLI and Vaelen’s \(flavor.rawValue) toolchain, then add it to Vaelen Projects.").font(.system(size: 12)).foregroundStyle(.secondary)
            Picker("Project type", selection: $flavor) {
                ForEach(WizardFlavor.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .disabled(isBusy)
            .accessibilityLabel("Project type")
            VStack(alignment: .leading, spacing: 6) {
                Text("Project name").font(.system(size: 12, weight: .semibold))
                TextField("Project name", text: $projectName)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8).frame(height: 28)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.secondary.opacity(0.35), lineWidth: 0.5))
                    .disabled(isBusy)
                    .accessibilityLabel("Project name")
            }
            VStack(alignment: .leading, spacing: 6) {
                Text("Parent folder").font(.system(size: 12, weight: .semibold))
                HStack(spacing: 8) {
                    TextField("Parent folder", text: Binding(get: { displayPath(parentDirectory) }, set: { parentDirectory = ($0 as NSString).expandingTildeInPath }))
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 8).frame(height: 28)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.secondary.opacity(0.35), lineWidth: 0.5))
                        .disabled(isBusy)
                        .accessibilityLabel("Parent folder")
                    Button("Choose…") { chooseParent() }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                        .disabled(isBusy)
                }
            }
            if flavor != .php {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Database").font(.system(size: 12, weight: .semibold))
                    Picker("Database", selection: Binding(get: { databaseChoice }, set: { databaseChoice = $0; databaseChoiceTouched = true })) {
                        ForEach(WizardDatabase.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .disabled(isBusy)
                    .accessibilityLabel("Database")
                }
            }
            if !isBusy && output.isEmpty && validName && !FileManager.default.fileExists(atPath: projectPath) {
                flavor == .php
                    ? SettingsBanner(tone: .neutral, symbol: "info.circle", title: "\u{201c}\(projectName)\u{201d} will be created at \(displayPath(projectPath)) and linked as a Vaelen project.", detail: "")
                    : SettingsBanner(tone: .neutral, symbol: "info.circle", title: "\u{201c}\(projectName)\u{201d} will be created at \(displayPath(projectPath)) with the Laravel CLI and Vaelen\u{2019}s \(flavor.rawValue) toolchain, then linked as a Vaelen project.", detail: compiledBannerDetail)
            }
            if !validName { Label("Use letters, numbers, hyphens, or underscores; begin with a letter or number.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            if !isRunning && FileManager.default.fileExists(atPath: projectPath) { Label("A folder already exists at \(projectPath).", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if !output.isEmpty {
                ScrollView { Text(output).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(minHeight: 120, maxHeight: 220).padding(10).background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            HStack {
                if isBusy {
                    ProgressView().controlSize(.small)
                    Text(isPreparing ? (flavor == .php ? "Preparing Composer…" : "Preparing toolchain…") : isRunning ? (flavor == .php ? "Composer is creating the project…" : "Laravel CLI is creating the project…") : "Adding project to Vaelen…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                    .keyboardShortcut(.cancelAction)
                    .disabled(isBusy)
                Button(isBusy ? "Creating…" : "Create Project") { createProject() }
                    .buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                    .disabled(isBusy || !validName || FileManager.default.fileExists(atPath: projectPath))
            }
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(isBusy)
        .onAppear { applyDefaultDatabaseChoice() }
    }

    private func chooseParent() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Choose Folder"
        if panel.runModal() == .OK, let url = panel.url { parentDirectory = url.standardizedFileURL.path }
    }

    private func createProject() {
        error = nil
        output = ""
        guard model.beginLaravelProjectCreation() else {
            error = "Vaelen is already creating a Laravel project or is shutting down."
            return
        }
        switch flavor {
        case .php: break
        case .rust: createCompiledProject(kind: .rust); return
        case .go: createCompiledProject(kind: .go); return
        }
        let parentDirectory = URL(fileURLWithPath: self.parentDirectory, isDirectory: true).standardizedFileURL
        let destination = parentDirectory.appendingPathComponent(projectName, isDirectory: true).standardizedFileURL.path
        isBusy = true
        isPreparing = true
        Task {
            do {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: parentDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw WizardError.parentMissing }
                let php = try await model.resolvePHPForNewProject(in: parentDirectory.path)
                guard let composer = composerScript() else { throw WizardError.composerMissing }
                var arguments: [String] = []
                if let ini = php.cliIniPath { arguments += ["-c", ini] }
                arguments += [composer, "create-project", "laravel/laravel", destination, "--prefer-dist"]
                let child = Process()
                child.executableURL = URL(fileURLWithPath: php.cliPath)
                child.arguments = arguments
                child.currentDirectoryURL = parentDirectory
                let pipe = Pipe()
                child.standardOutput = pipe
                child.standardError = pipe
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                    Task { @MainActor in output = String((output + chunk).suffix(20_000)) }
                }
                child.terminationHandler = { finished in
                    finished.terminationHandler = nil
                    pipe.fileHandleForReading.readabilityHandler = nil
                    let remainder = pipe.fileHandleForReading.readDataToEndOfFile()
                    let tail = String(data: remainder, encoding: .utf8) ?? ""
                    Task { @MainActor in
                        if !tail.isEmpty { output = String((output + tail).suffix(20_000)) }
                        process = nil
                        isRunning = false
                        if finished.terminationStatus == 0, FileManager.default.fileExists(atPath: destination + "/artisan") {
                            let linked = await model.linkLaravelProject(at: destination)
                            if linked {
                                dismiss()
                            } else {
                                error = "Laravel was created, but Vaelen could not add it to Projects: \(model.relationshipError ?? "another project change is in progress")"
                            }
                        } else {
                            error = "Composer exited with status \(finished.terminationStatus). Review its output and try again."
                            model.finishLaravelProjectCreation()
                        }
                        isPreparing = false
                        isBusy = false
                    }
                }
                isRunning = true
                isPreparing = false
                process = child
                try child.run()
            } catch {
                isPreparing = false
                isRunning = false
                isBusy = false
                process = nil
                model.finishLaravelProjectCreation(error: error)
                self.error = error.localizedDescription
            }
        }
    }

    private func createCompiledProject(kind: CompiledSiteKind) {
        let parentDirectory = URL(fileURLWithPath: self.parentDirectory, isDirectory: true).standardizedFileURL
        let destination = parentDirectory.appendingPathComponent(projectName, isDirectory: true).standardizedFileURL.path
        isBusy = true
        isPreparing = true
        Task {
            do {
                var isDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: parentDirectory.path, isDirectory: &isDirectory), isDirectory.boolValue else { throw WizardError.parentMissing }
                output = "Installing the Laravel CLI…\n"
                let cliPath = try await model.ensureLaravelCLIExecutable()
                output += "Preparing the \(kind.rawValue) toolchain…\n"
                try await model.ensureCompiledToolchain(for: kind)
                output += "Creating the project with the Laravel CLI…\n"
                let child = Process()
                child.executableURL = URL(fileURLWithPath: cliPath)
                child.arguments = ["new", projectName, kind == .rust ? "--rust" : "--go"]
                child.currentDirectoryURL = parentDirectory
                child.environment = model.laravelNewEnvironment(for: kind)
                let pipe = Pipe()
                child.standardOutput = pipe
                child.standardError = pipe
                pipe.fileHandleForReading.readabilityHandler = { handle in
                    let data = handle.availableData
                    guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                    Task { @MainActor in output = String((output + chunk).suffix(20_000)) }
                }
                child.terminationHandler = { finished in
                    finished.terminationHandler = nil
                    pipe.fileHandleForReading.readabilityHandler = nil
                    let remainder = pipe.fileHandleForReading.readDataToEndOfFile()
                    let tail = String(data: remainder, encoding: .utf8) ?? ""
                    Task { @MainActor in
                        if !tail.isEmpty { output = String((output + tail).suffix(20_000)) }
                        process = nil
                        isRunning = false
                        let marker = kind == .rust ? destination + "/Cargo.toml" : destination + "/go.mod"
                        if finished.terminationStatus == 0, FileManager.default.fileExists(atPath: marker) {
                            if let failure = await model.finishCompiledWizardProject(at: destination, databaseKind: databaseKind, progress: { text in
                                output = String((output + text).suffix(20_000))
                            }) {
                                error = failure
                            } else {
                                dismiss()
                            }
                        } else {
                            error = "The Laravel CLI exited with status \(finished.terminationStatus). Review its output and try again."
                            model.finishLaravelProjectCreation()
                        }
                        isPreparing = false
                        isBusy = false
                    }
                }
                isRunning = true
                isPreparing = false
                process = child
                try child.run()
            } catch {
                isPreparing = false
                isRunning = false
                isBusy = false
                process = nil
                model.finishLaravelProjectCreation(error: error)
                self.error = error.localizedDescription
            }
        }
    }

    private func composerScript() -> String? {
        let environment = ProcessInfo.processInfo.environment
        let directories = (environment["PATH"] ?? "").split(separator: ":").map(String.init) + ["/opt/homebrew/bin", "/usr/local/bin"]
        for directory in directories {
            for name in ["composer", "composer.phar"] {
                let candidate = URL(fileURLWithPath: directory, isDirectory: true).appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate.path }
                if FileManager.default.isReadableFile(atPath: candidate.path) { return candidate.path }
            }
        }
        return nil
    }

    private enum WizardError: LocalizedError {
        case parentMissing
        case composerMissing
        var errorDescription: String? {
            switch self {
            case .parentMissing: "Choose an existing parent folder for the project."
            case .composerMissing: "Composer was not found on PATH or in the standard Homebrew locations. Install Composer, then reopen Vaelen."
            }
        }
    }
}
