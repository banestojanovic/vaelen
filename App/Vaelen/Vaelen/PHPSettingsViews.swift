import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC
import VaelenCore

struct PHPSettingsView: View {
    let model: AppModel
    @State private var removalVersion: String?
    @State private var stopConfirmation: PHPRuntimeVersion?
    @State private var shellStatusText: String?
    @State private var shellErrorText: String?
    @State private var shellBusy = false

    private var catalog: PHPRuntimeCatalog? { model.phpCatalog }
    private var catalogCheckError: String? { model.phpCatalogCheckError ?? catalog?.catalogCheckError }
    private var availableSectionTitle: String { "Available" }
    private var availableEmptyMessage: String {
        if catalogCheckError != nil {
            return catalog?.catalogCheckedAt == nil
                ? "No additional versions are listed in local package metadata. Retry the catalog check."
                : "No additional versions are listed in the cached catalog. Retry to refresh."
        }
        if installed.isEmpty { return "No additional PHP versions are available." }
        return "Installed PHP runtimes are up to date."
    }
    private var installed: [PHPRuntimeVersion] { (catalog?.installedVersions ?? []).sorted { phpVersionDescending($0.version, $1.version) } }

    @State private var limitDraft: PHPSettingsValues?

    private var liveLimitSettings: PHPSettingsValues {
        limitDraft ?? model.phpConfiguration?.defaultSettings ?? PHPSettingsValues(uploadLimitMB: 64, memoryLimitMB: 256, maxExecutionTimeSeconds: 30, maxInputVariables: 2000, postLimitMB: 65)
    }

    private var limitsDisabled: Bool {
        model.phpConfigurationSaving || model.phpConfigurationReadPending || model.phpRequestInFlight || !coreConnected || phpChecking || model.phpConfiguration == nil
    }

    private func saveLimits(_ settings: PHPSettingsValues) {
        limitDraft = settings
        Task { await model.savePHPConfiguration(version: nil, settings: settings) }
    }

    private var versionsGroup: some View {
        SettingsGroup( "Versions", headerTrailing: { settingsHeaderDetail("Apple Silicon builds") }) {
            ForEach(Array(installed.enumerated()), id: \.element.version) { index, runtime in
                SettingsRichRow("PHP \(runtime.version)", detail: {
                    HStack(spacing: 6) {
                        if runtime.isDefault { SettingsChip(text: "Default", accent: true) }
                        Text("\(runtime.version == installed.first?.version && !runtime.isDefault ? "Installed · " : "")\(runtime.usedByProjectCount) site\(runtime.usedByProjectCount == 1 ? "" : "s")")
                            .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }) {
                    if runtime.isDefault {
                        Button("Remove…") { removalVersion = runtime.version }
                            .buttonStyle(SettingsPlainButtonStyle())
                            .disabled(model.phpRequestInFlight || !coreConnected || phpChecking)
                    } else {
                        Button("Make Default") { Task { await model.setDefaultPHP(runtime.version) } }
                            .buttonStyle(SettingsPlainButtonStyle())
                            .disabled(model.phpRequestInFlight || !coreConnected || phpChecking || runtime.running == nil)
                    }
                }
                .settingsTopDivider(shows: index > 0)
            }
            ForEach(Array(available.enumerated()), id: \.element) { index, version in
                let family = PHPVersion(version)?.family ?? version
                SettingsRow("PHP \(version)", detail: PHPPackageProvider.seriesLabels[family] ?? "\(family) series") {
                    Button("Install") { Task { await model.installPHP(version) } }
                        .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                        .disabled(model.phpRequestInFlight || !coreConnected || phpChecking)
                }
                .settingsTopDivider(shows: !installed.isEmpty || index > 0)
            }
            if installed.isEmpty && available.isEmpty {
                SettingsRow(catalog == nil ? "PHP runtimes unavailable" : "No PHP runtimes installed", detail: catalog == nil ? "Core did not provide an authoritative PHP catalog." : nil) {
                    if catalog == nil {
                        Button("Retry") { Task { await model.refresh() } }.buttonStyle(SettingsPlainButtonStyle())
                    }
                }
            }
        }
    }

    private var limitsGroup: some View {
        SettingsGroup( "Limits", footnote: "Applies to every version. A site can override these from the Workspace.") {
            SettingsRow("Memory limit") {
                SettingsPrototypeStepper(value: Binding(get: { liveLimitSettings.memoryLimitMB }, set: { _ in }), step: 64, range: 16...4096, suffix: " MB", disabled: limitsDisabled) { newValue in
                    let base = liveLimitSettings
                    saveLimits(PHPSettingsValues(uploadLimitMB: base.uploadLimitMB, memoryLimitMB: newValue, maxExecutionTimeSeconds: base.maxExecutionTimeSeconds, maxInputVariables: base.maxInputVariables, postLimitMB: base.postLimitMB, xdebugMode: base.xdebugMode, xdebugClientPort: base.xdebugClientPort))
                }
            }
            SettingsRow("Upload size") {
                SettingsPrototypeStepper(value: Binding(get: { liveLimitSettings.uploadLimitMB }, set: { _ in }), step: 16, range: 1...2048, suffix: " MB", disabled: limitsDisabled) { newValue in
                    let base = liveLimitSettings
                    saveLimits(PHPSettingsValues(uploadLimitMB: newValue, memoryLimitMB: base.memoryLimitMB, maxExecutionTimeSeconds: base.maxExecutionTimeSeconds, maxInputVariables: base.maxInputVariables, postLimitMB: max(base.postLimitMB, newValue + 1), xdebugMode: base.xdebugMode, xdebugClientPort: base.xdebugClientPort))
                }
            }
            .settingsTopDivider()
            SettingsRow("POST body") {
                SettingsPrototypeStepper(value: Binding(get: { liveLimitSettings.postLimitMB }, set: { _ in }), step: 16, range: 1...2048, suffix: " MB", disabled: limitsDisabled) { newValue in
                    let base = liveLimitSettings
                    saveLimits(PHPSettingsValues(uploadLimitMB: base.uploadLimitMB, memoryLimitMB: base.memoryLimitMB, maxExecutionTimeSeconds: base.maxExecutionTimeSeconds, maxInputVariables: base.maxInputVariables, postLimitMB: newValue, xdebugMode: base.xdebugMode, xdebugClientPort: base.xdebugClientPort))
                }
            }
            .settingsTopDivider()
            SettingsRow("Max execution time") {
                SettingsPrototypeStepper(value: Binding(get: { liveLimitSettings.maxExecutionTimeSeconds }, set: { _ in }), step: 10, range: 0...86400, suffix: " s", disabled: limitsDisabled) { newValue in
                    let base = liveLimitSettings
                    saveLimits(PHPSettingsValues(uploadLimitMB: base.uploadLimitMB, memoryLimitMB: base.memoryLimitMB, maxExecutionTimeSeconds: newValue, maxInputVariables: base.maxInputVariables, postLimitMB: base.postLimitMB, xdebugMode: base.xdebugMode, xdebugClientPort: base.xdebugClientPort))
                }
            }
            .settingsTopDivider()
        }
    }

    private var installedCLIPath: String {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vaelen/bin/val").path
    }

    private var shellButtonTitle: String {
        if shellStatusText?.contains("Outdated") == true { return "Update" }
        if shellStatusText?.contains("Enabled") == true { return "Reinstall" }
        return "Install"
    }

    private var shellGroup: some View {
        let cliAvailable = FileManager.default.isExecutableFile(atPath: installedCLIPath)
        return SettingsGroup("Shell", footnote: shellErrorText) {
            SettingsRow("Shell integration", detail: shellStatusText ?? (cliAvailable ? "Checking…" : "Vaelen CLI is not installed.")) {
                Button(shellButtonTitle) { Task { await runShellInstall() } }
                    .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                    .disabled(!cliAvailable || shellBusy)
            }
        }
    }

    private func runShellCommand(_ arguments: [String]) async -> (Int32, String) {
        let path = installedCLIPath
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                let pipe = Pipe()
                process.executableURL = URL(fileURLWithPath: path)
                process.arguments = arguments
                process.standardOutput = pipe
                process.standardError = pipe
                do {
                    try process.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    continuation.resume(returning: (process.terminationStatus, String(decoding: data, as: UTF8.self)))
                } catch {
                    continuation.resume(returning: (-1, error.localizedDescription))
                }
            }
        }
    }

    private func refreshShellStatus() async {
        guard FileManager.default.isExecutableFile(atPath: installedCLIPath) else { return }
        let (_, output) = await runShellCommand(["shell", "status"])
        let line = output.trimmingCharacters(in: .whitespacesAndNewlines)
        if !line.isEmpty { shellStatusText = line }
    }

    private func runShellInstall() async {
        shellBusy = true
        shellErrorText = nil
        defer { shellBusy = false }
        let (code, output) = await runShellCommand(["shell", "install"])
        if code != 0 {
            let message = output.trimmingCharacters(in: .whitespacesAndNewlines)
            shellErrorText = message.isEmpty ? "Shell integration update failed." : message
        }
        await refreshShellStatus()
    }

    private var defaultRuntimeVersion: String? {
        installed.first(where: { $0.isDefault })?.version
    }

    private var debuggingGroup: some View {
        let defaultVersion = defaultRuntimeVersion
        let xdebugConfig = defaultVersion.flatMap { version in model.phpConfiguration?.versions.first { $0.version == version } }
        return SettingsGroup( "Debugging") {
            SettingsRow("Xdebug", detail: "Slows every request. Turn on only while debugging.") {
                Toggle("", isOn: Binding(
                    get: { xdebugConfig?.xdebugEnabled ?? false },
                    set: { enabled in
                        if let defaultVersion { Task { await model.setPHPXdebug(version: defaultVersion, enabled: enabled) } }
                    }
                ))
                .labelsHidden()
                .toggleStyle(SettingsPrototypeToggleStyle())
                .disabled(defaultVersion == nil || xdebugConfig == nil || limitsDisabled)
                .accessibilityLabel("Xdebug")
            }
            SettingsRow("Mode") {
                SettingsPopup(value: Binding(get: { liveLimitSettings.xdebugMode }, set: { newMode in
                    let base = liveLimitSettings
                    saveLimits(PHPSettingsValues(uploadLimitMB: base.uploadLimitMB, memoryLimitMB: base.memoryLimitMB, maxExecutionTimeSeconds: base.maxExecutionTimeSeconds, maxInputVariables: base.maxInputVariables, postLimitMB: base.postLimitMB, xdebugMode: newMode, xdebugClientPort: base.xdebugClientPort))
                }), options: ["debug", "develop"]) { value in Text(value) }
            }
            .settingsTopDivider()
            SettingsRow("Client port") {
                SettingsFieldPill(minWidth: 64) {
                    TextField("Client port", value: Binding(get: { liveLimitSettings.xdebugClientPort }, set: { newPort in
                        let base = liveLimitSettings
                        saveLimits(PHPSettingsValues(uploadLimitMB: base.uploadLimitMB, memoryLimitMB: base.memoryLimitMB, maxExecutionTimeSeconds: base.maxExecutionTimeSeconds, maxInputVariables: base.maxInputVariables, postLimitMB: base.postLimitMB, xdebugMode: base.xdebugMode, xdebugClientPort: newPort))
                    }), format: PHPSettingsValues.xdebugClientPortFormat)
                        .textFieldStyle(.plain)
                        .multilineTextAlignment(.trailing)
                        .frame(width: 52)
                        .accessibilityLabel("Client port")
                }
            }
            .settingsTopDivider()
        }
    }

    private var filesGroup: some View {
        let defaultVersion = defaultRuntimeVersion
        let defaultConfig = defaultVersion.flatMap { version in model.phpConfiguration?.versions.first { $0.version == version } }
        let extensions = PHPPackageProvider.requiredExtensions
        return SettingsGroup( "Files") {
            SettingsRow("php.ini", detail: defaultConfig.map { displayPath($0.cliIniPath) } ?? "Configuration path unavailable") {
                Button("Reveal") {
                    if let defaultVersion { Task { await model.openPHPConfigurationFiles(version: defaultVersion) } }
                }
                .buttonStyle(SettingsPlainButtonStyle())
                .disabled(defaultVersion == nil || !coreConnected || phpChecking)
            }
            SettingsRow("Extensions", detail: "\(extensions.prefix(9).joined(separator: ", ")) +\(extensions.count - 9)") {
                Button("Show All") { }
                    .buttonStyle(SettingsPlainButtonStyle())
                    .disabled(true)
            }
            .settingsTopDivider()
        }
    }

    private var available: [String] {
        guard let catalog, catalog.availableVersionsKnown else { return [] }
        let installedVersions = Set(installed.map(\.version))
        let installedFamilies = Set(installed.map { $0.series ?? $0.version })
        return catalog.availableVersions
            .filter { version in
                !installedVersions.contains(version)
                    && !installedFamilies.contains(PHPVersion(version)?.family ?? version)
            }
            .sorted(by: phpVersionDescending)
    }
    private var coreConnected: Bool {
        if case .running = model.state { return model.refreshError == nil }
        return false
    }
    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("PHP", subtitle: "Choose runtimes and tune the values your projects use.")

            PHPOperationProgressView(operation: model.phpOperation)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.vertical, 8)
                .background(model.phpOperation == nil ? Color.clear : Color.accentColor.opacity(0.06))
            if model.phpOperation == nil, let completion = model.phpCompletionMessage {
                let completionSymbol = model.phpOperation?.phase == .failed ? "exclamationmark.triangle" : "checkmark.circle"
                HStack {
                    Label(completion, systemImage: completionSymbol).font(.caption).foregroundStyle(Color.secondary)
                    Spacer()
                }
                .padding(.horizontal, 18).padding(.vertical, 8)
            }
            SettingsPageScroll {
                if let update = model.phpInstallableUpdates.first {
                    SettingsBanner(tone: .accent, symbol: "info.circle", title: "PHP \(update.to) is available", detail: phpBannerDetail(update)) {
                        Button("Update") { Task { await model.updatePHP(update.to, replacing: update.from.version) } }
                            .buttonStyle(SettingsPrimaryButtonStyle())
                            .disabled(model.phpRequestInFlight || !coreConnected)
                    }
                }
                versionsGroup
                limitsGroup
                debuggingGroup
                filesGroup
                shellGroup
            }
        }
        .task {
            await model.refreshPHPConfiguration()
            await refreshShellStatus()
        }
        .confirmationDialog("Remove PHP \(removalVersion ?? "runtime")?", isPresented: Binding(get: { removalVersion != nil }, set: { if !$0 { removalVersion = nil } }), titleVisibility: .visible) {
            if let removalVersion {
                Button("Remove", role: .destructive) { Task { await model.removePHP(removalVersion) }; self.removalVersion = nil }.settingsDestructiveTint()
                Button("Cancel", role: .cancel) { self.removalVersion = nil }
            }
        } message: { Text("This removes the Vaelen-managed PHP runtime from this Mac. Project files are not changed.") }
        .confirmationDialog("Stop PHP \(stopConfirmation?.version ?? "runtime")?", isPresented: Binding(get: { stopConfirmation != nil }, set: { if !$0 { stopConfirmation = nil } }), titleVisibility: .visible) {
            if let stopConfirmation {
                Button("Stop PHP \(stopConfirmation.version)", role: .destructive) { Task { await model.stopPHPRuntime(stopConfirmation.version) }; self.stopConfirmation = nil }.settingsDestructiveTint()
                Button("Cancel", role: .cancel) { self.stopConfirmation = nil }
            }
        } message: { Text("\(stopConfirmation?.usedByProjectCount ?? 0) project(s) use this runtime. Their PHP requests will fail until it is started again. The default selection will not change.") }
    }

    private func phpBannerDetail(_ update: (from: PHPRuntimeVersion, to: String)) -> String {
        let family = PHPVersion(update.to)?.family ?? update.to
        if let release = model.phpReleaseNotices.first(where: { $0.family == family })?.upstreamRelease, release.isSecurity {
            let formatter = DateFormatter()
            formatter.locale = .current
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = TimeZone(secondsFromGMT: 0)
            formatter.dateFormat = "d MMM"
            return "Security release · \(formatter.string(from: release.releasedAt)). Sites restart on the new patch."
        }
        return "Sites restart on the new patch."
    }

    private func phpVersionDescending(_ lhs: String, _ rhs: String) -> Bool {
        guard let left = PHPVersion(lhs), let right = PHPVersion(rhs) else { return lhs > rhs }
        return left > right
    }

    private var phpChecking: Bool {
        if case .connecting = model.state { return true }
        return model.phpCatalogReadPending || model.isServiceReadPending("PHP")
    }
}

struct PHPOperationProgressView: View {
    let operation: PHPOperationState?

    private var determinate: (transferred: Double, total: Double)? {
        guard let bytes = operation?.bytesTransferred, let total = operation?.totalBytes, total > 0 else { return nil }
        return (Double(bytes), Double(total))
    }

    private var percentage: Int {
        guard let determinate, determinate.total > 0 else { return 0 }
        return min(100, max(0, Int((determinate.transferred / determinate.total * 100).rounded())))
    }

    private var downloadComplete: Bool {
        guard let determinate else { return false }
        return determinate.total > 0 && determinate.transferred >= determinate.total
    }

    private func isActive(_ operation: PHPOperationState) -> Bool {
        switch operation.phase {
        case .starting, .downloading, .verifying, .installing, .buildingXdebug, .startingRuntime, .converging, .removing:
            return true
        case .ready, .removed, .failed:
            return false
        }
    }

    var body: some View {
        if let operation {
            VStack(alignment: .leading, spacing: 5) {

                HStack(spacing: 6) {
                    if isActive(operation) {
                        ProgressView().controlSize(.small).frame(width: 14)
                    } else {
                        Image(systemName: symbol(operation)).frame(width: 14)
                    }
                    Text(description(operation))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel(accessibilityText(operation))
                switch operation.phase {
                case .downloading:
                    if let determinate {

                        ProgressView(value: determinate.transferred, total: determinate.total)
                            .progressViewStyle(.linear)
                            .frame(maxWidth: 260)
                        Text(detail(operation, determinate: determinate))
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    } else {

                        Text("\(ByteCountFormatter.string(fromByteCount: operation.bytesTransferred ?? 0, countStyle: .file)) transferred · total size unknown\(archiveSuffix(operation))")
                            .font(.caption2).foregroundStyle(.secondary).monospacedDigit()
                    }
                case .verifying, .installing, .buildingXdebug, .startingRuntime, .converging, .removing:

                    if downloadComplete, let determinate {
                        Text("Download complete · \(ByteCountFormatter.string(fromByteCount: Int64(determinate.total), countStyle: .file)) received")
                            .font(.caption2).foregroundStyle(.tertiary).monospacedDigit()
                    }
                default:
                    EmptyView()
                }
            }
        }
    }

    private func accessibilityText(_ operation: PHPOperationState) -> String {
        if case .downloading = operation.phase, determinate != nil {
            return "\(description(operation)) \(percentage) percent"
        }
        return description(operation)
    }

    private func archiveSuffix(_ operation: PHPOperationState) -> String {
        guard let name = operation.artifactName else { return "" }
        if let index = operation.artifactIndex, let count = operation.artifactCount, count > 1 {
            return " · \(name) (\(index) of \(count))"
        }
        return " · \(name)"
    }

    private func detail(_ operation: PHPOperationState, determinate: (transferred: Double, total: Double)) -> String {
        let transferred = ByteCountFormatter.string(fromByteCount: Int64(determinate.transferred), countStyle: .file)
        let total = ByteCountFormatter.string(fromByteCount: Int64(determinate.total), countStyle: .file)

        if operation.usingVerifiedCachedDownloads == true {
            return "Using verified cached downloads · \(transferred) verified"
        }
        switch operation.phase {
        case .downloading:
            return "\(percentage)% · \(transferred) of \(total)\(archiveSuffix(operation))"
        case .verifying:
            return "Transfer complete · verifying \(transferred)\(archiveSuffix(operation))"
        case .installing:
            return "Verified · installing and validating PHP \(operation.targetVersion)"
        default:
            return "\(transferred) of \(total)"
        }
    }

    private func symbol(_ operation: PHPOperationState) -> String {
        switch operation.phase {
        case .failed: "exclamationmark.triangle"
        case .ready: "checkmark.circle"
        case .verifying: "checkmark.shield"
        case .installing: "shippingbox"
        case .buildingXdebug: "ladybug"
        case .startingRuntime: "play.circle"
        case .converging: "arrow.triangle.2.circlepath"
        default: "arrow.triangle.2.circlepath"
        }
    }

    private func description(_ operation: PHPOperationState) -> String {
        let target = operation.targetVersion
        switch operation.phase {
        case .starting: return "Preparing PHP \(target)…"
        case .downloading: return "Downloading PHP \(target)…"
        case .verifying:
            return operation.usingVerifiedCachedDownloads == true
                ? "Using verified cached downloads"
                : "Verifying package…"
        case .installing: return "Installing PHP \(target)…"
        case .buildingXdebug: return operation.message ?? "Building Xdebug for PHP \(target)…"
        case .startingRuntime: return "Starting PHP \(target)…"
        case .converging: return "Updating project routing…"
        case .removing:

            return operation.kind == .update ? "Removing replaced runtime…" : "Removing PHP \(target)…"
        case .removed: return "PHP \(target) removed."
        case .ready: return readyDescription(operation)
        case .failed: return operation.message ?? "PHP \(target) operation failed."
        }
    }

    private func readyDescription(_ operation: PHPOperationState) -> String {
        let target = operation.targetVersion
        switch operation.kind {
        case .install: return "PHP \(target) installed."
        case .update: return "PHP \(target) updated."
        case .remove: return "PHP \(target) removed."
        case .defaultSelection: return "PHP \(target) is now the default."
        case .configurationUpdate: return "PHP \(target) settings saved."
        case .xdebugUpdate: return "Xdebug for PHP \(target) updated."
        case .start: return "PHP \(target) started."
        case .stop: return "PHP \(target) stopped."
        }
    }
}

private struct SettingsContent<Content: View>: View {
    let title: String
    let subtitle: String
    let content: Content

    init(title: String, subtitle: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
                Text(title).font(.title2.weight(.semibold)).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 32)
            .padding(24)
        }
    }
}

private struct WorkspaceFolderRow: View {
    let folder: ParkedPathWire
    let discoveredCount: Int
    let model: AppModel

    var body: some View {
        HStack(spacing: VaelenUI.spacing8) {
            Image(systemName: "folder").foregroundStyle(.secondary).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(displayPath(folder.path)).lineLimit(1)
                Text(folderDetail(folder, discoveredCount: discoveredCount))
                    .font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Button("Remove Workspace Folder", systemImage: "minus.circle", role: .destructive) { Task { await model.removeParkedFolder(folder) } }
                    .settingsDestructiveTint().disabled(model.relationshipMutationInFlight)
            } label: {
                Image(systemName: "ellipsis").frame(width: 24, height: 24)
            }
            .menuStyle(.borderlessButton)
            .accessibilityLabel("Actions for workspace folder \(displayPath(folder.path))")
        }
        .padding(.vertical, VaelenUI.spacing6)
        .overlay(alignment: .bottom) { Divider().opacity(0.45) }
    }
}
