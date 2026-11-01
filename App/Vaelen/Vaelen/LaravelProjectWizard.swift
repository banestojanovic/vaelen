import SwiftUI
import AppKit
import VaelenIPC
import VaelenCore

struct LaravelProjectWizard: View {
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var projectName = "laravel-app"
    @State private var parentDirectory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Code", isDirectory: true).path
    @State private var output = ""
    @State private var error: String?
    @State private var isBusy = false
    @State private var isPreparing = false
    @State private var isRunning = false
    @State private var process: Process?

    private var projectPath: String { URL(fileURLWithPath: parentDirectory, isDirectory: true).appendingPathComponent(projectName).standardizedFileURL.path }
    private var validName: Bool { projectName.range(of: "^[A-Za-z0-9][A-Za-z0-9_-]*$", options: .regularExpression) != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Laravel Project").font(.title2.weight(.semibold))
            Text("Create a Laravel application with Composer, then add it to Vaelen Projects.").foregroundStyle(.secondary)
            TextField("Project name", text: $projectName).textFieldStyle(.roundedBorder).disabled(isBusy)
            HStack {
                Text(parentDirectory).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                Spacer()
                Button("Choose…") { chooseParent() }.disabled(isBusy)
            }
            if !validName { Label("Use letters, numbers, hyphens, or underscores; begin with a letter or number.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            if !isRunning && FileManager.default.fileExists(atPath: projectPath) { Label("A folder already exists at \(projectPath).", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
            if let error { Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            if !output.isEmpty {
                ScrollView { Text(output).font(.system(.caption, design: .monospaced)).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    .frame(minHeight: 120, maxHeight: 220).padding(8).background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                if isBusy {
                    ProgressView().controlSize(.small)
                    Text(isPreparing ? "Preparing Composer…" : isRunning ? "Composer is creating the project…" : "Adding project to Vaelen…").foregroundStyle(.secondary)
                }
                Spacer()
                Button("Close") { dismiss() }.disabled(isBusy)
                Button("Create Project") { createProject() }.buttonStyle(.borderedProminent).disabled(isBusy || !validName || FileManager.default.fileExists(atPath: projectPath))
            }
        }
        .padding(24)
        .frame(width: 560)
        .interactiveDismissDisabled(isBusy)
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
