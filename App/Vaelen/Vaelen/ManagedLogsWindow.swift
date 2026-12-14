import SwiftUI
import AppKit
import UniformTypeIdentifiers
import VaelenCore
import VaelenIPC

struct ManagedLogsWindow: View {
    let model: ManagedLogViewerModel
    var showsCompactHeader = false
    @Environment(\.colorScheme) private var colorScheme
    @State private var projectSourceError: String?
    @State private var expandedEvents: Set<Int> = []

    var body: some View {
        VStack(spacing: 0) {
            if showsCompactHeader {
                compactHeader
            } else {
                classicHeader
            }
            VStack(spacing: 8) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let projectSourceError {
                    Label(projectSourceError, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }
            .padding(.horizontal, showsCompactHeader ? 20 : 16)
            .padding(.bottom, showsCompactHeader ? 16 : 16)
            .padding(.top, showsCompactHeader ? 2 : 16)
        }
        .frame(minWidth: 620, minHeight: 360)
        .task {
            await model.refresh()
            if model.selectedID == nil, let path = model.fixturePreselectProjectPath {
                await model.selectProject(path: path)
                if let entry = model.catalog.first(where: { $0.projectPath == path }) {
                    await model.select(id: entry.id)
                }
            }
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard model.isFollowing else { continue }
                await model.followTick()
            }
        }
        .onDisappear { model.invalidatePendingReads() }
        .onChange(of: model.visibleEvents.map(\.id)) { _, ids in
            if model.initiallyExpandedFirstEvent, expandedEvents.isEmpty, let first = ids.first {
                expandedEvents.insert(first)
            }
        }
    }

    private var classicHeader: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.selectedLog?.title ?? "Service Logs").font(.system(size: 15, weight: .semibold))
                        Text(model.selectedLog?.service ?? "Vaelen-managed services").font(VaelenUI.detailText).foregroundStyle(.secondary)
                    }
                    Spacer()
                    SettingsPopup(value: projectSelection, options: [nil] + model.projects.filter { $0.availability == "available" }.map { Optional($0.path) }) { path in
                        Text(path.flatMap { selected in model.projects.first { $0.path == selected }?.name } ?? "All Projects")
                    }
                    .accessibilityLabel("Project log sources")
                    SettingsPopup(value: selection, options: [nil] + model.catalog.map { Optional($0.id) }) { id in
                        Text(id.flatMap { selected in model.catalog.first { $0.id == selected }?.title } ?? "Select a log")
                    }
                    .accessibilityLabel("Log source")
                    Button("Add Log File", systemImage: "plus") { chooseProjectLogFile() }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                        .disabled(model.selectedProject == nil)
                }
                HStack(spacing: 10) {
                    SettingsPopup(value: lineSelection, options: ManagedLogViewerModel.lineChoices) { Text("\($0) lines") }
                        .accessibilityLabel("Number of recent log lines")
                    TextField("Search logs", text: searchSelection)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 8)
                        .frame(width: 180, height: 24)
                        .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .accessibilityLabel("Search log text")
                    Spacer()
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                        .accessibilityLabel("Refresh selected service log")
                        .disabled(model.catalogState == .loading)
                    Button { copyDisplayedText() } label: {
                        HStack(spacing: 6) { SettingsCopyGlyph(size: 14); Text("Copy") }
                    }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                    .accessibilityLabel("Copy displayed service log text")
                    .disabled(model.filteredText?.isEmpty != false)
                    if model.isFollowing {
                        Button("Following", systemImage: "pause.fill") { model.setFollowing(false) }
                            .buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                    } else {
                        Button("Follow", systemImage: "play.fill") { model.setFollowing(true) }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                    }
                    Button("Reveal", systemImage: "folder") { revealSelectedLog() }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                        .disabled(model.selectedLog?.filePath == nil)
                }
            }
            .padding(14)
            Divider()
        }
    }

    private var compactHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Logs").font(.system(size: 15, weight: .semibold))
            HStack(spacing: 10) {
                SettingsPopup(value: projectSelection, options: [nil] + model.projects.filter { $0.availability == "available" }.map { Optional($0.path) }) { path in
                    Text(path.flatMap { selected in model.projects.first { $0.path == selected }?.name } ?? "All Projects")
                }
                .accessibilityLabel("Project log sources")
                SettingsPopup(value: selection, options: [nil] + model.catalog.map { Optional($0.id) }) { id in
                    Text(id.flatMap { selected in model.catalog.first { $0.id == selected }?.title } ?? "Select a log")
                }
                .accessibilityLabel("Log source")
                SettingsPopup(value: lineSelection, options: ManagedLogViewerModel.lineChoices) { Text("Recent \($0) lines") }
                    .accessibilityLabel("Number of recent log lines")
                TextField("Search logs", text: searchSelection)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .accessibilityLabel("Search log text")
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                    .accessibilityLabel("Refresh selected service log")
                    .disabled(model.catalogState == .loading)
                Button { copyDisplayedText() } label: {
                    HStack(spacing: 6) { SettingsCopyGlyph(size: 14); Text("Copy") }
                }
                .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                .accessibilityLabel("Copy displayed service log text")
                .disabled(model.filteredText?.isEmpty != false)
                if model.isFollowing {
                    Button("Following") { model.setFollowing(false) }
                        .buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                } else {
                    Button("Follow") { model.setFollowing(true) }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                }
                Button("Reveal") { revealSelectedLog() }
                    .font(.system(size: 12.5))
                    .buttonStyle(SettingsPlainButtonStyle())
                    .disabled(model.selectedLog?.filePath == nil)
                Menu {
                    Button("Add Log File…") { chooseProjectLogFile() }
                        .disabled(model.selectedProject == nil)
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
                }
                .menuStyle(.borderlessButton)
                .tint(.secondary)
                .accessibilityLabel("Log actions")
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 12)
    }

    @ViewBuilder private var content: some View {
        switch model.content {
        case .idle:
            if case .loading = model.catalogState { ProgressView("Loading managed logs…") }
            else { stateMessage("Select a managed service log to view recent entries.", symbol: "doc.text") }
        case .loading:
            VStack(spacing: 8) { ProgressView(); Text("Loading log…").font(.caption).foregroundStyle(.secondary) }
        case .empty: stateMessage("This log is empty.", symbol: "text.alignleft")
        case .text(_, let truncated, let linesReturned):
            VStack(alignment: .leading, spacing: 8) {
                if truncated {
                    Label("Showing the last \(linesReturned) lines. Earlier content was omitted.", systemImage: "arrow.down.to.line")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                ScrollView([.vertical, .horizontal]) {
                    if model.selectedLog?.projectPath != nil {
                        VStack(alignment: .leading, spacing: 10) {
                            if showsCompactHeader {
                                Text("Log").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary).padding(.leading, 12)
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                if model.visibleEvents.isEmpty {
                                    Text("No log entries match this search.").foregroundStyle(.secondary).padding(12)
                                }
                                ForEach(Array(model.visibleEvents.enumerated()), id: \.element.id) { index, event in
                                    projectEvent(event)
                                        .settingsTopDivider(shows: index > 0)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
                            if showsCompactHeader {
                                Text("Grouped traces keep one entry per error. Copy Trace copies the full stack trace.")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(2)
                    } else {
                        Text((model.filteredText ?? "").isEmpty ? " " : (model.filteredText ?? "")).font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding(12)
                    }
                }
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.quaternary))
            }
        case .missing: stateMessage("This log source is missing. Refresh to check again.", symbol: "doc.questionmark")
        case .unreadable: stateMessage("Core could not read this log source.", symbol: "lock.slash")
        case .unsafePath: stateMessage("Core declined to read this log because its path is outside the approved source directory.", symbol: "exclamationmark.shield")
        case .disconnected: stateMessage("Vaelen Core is disconnected. Reconnect and refresh to read managed service logs.", symbol: "cable.connector.slash")
        case .failed(let message): stateMessage("Could not read this log: \(message)", symbol: "exclamationmark.triangle")
        case .removedFromCatalog(let id): stateMessage("\(id) is no longer listed by Core. It may have been removed or is no longer installed.", symbol: "minus.circle")
        }
        if case .disconnected = model.catalogState {
            Text("The managed log catalog is unavailable because Vaelen Core is disconnected.")
                .font(.caption).foregroundStyle(.orange).padding(.top, 7)
        } else if case .failed(let error) = model.catalogState {
            Text("Could not load the managed log catalog: \(error)").font(.caption).foregroundStyle(.orange).padding(.top, 7)
        }
    }

    private var selection: Binding<String?> {
        Binding(get: { model.selectedID }, set: { value in Task { await model.select(id: value) } })
    }
    private var lineSelection: Binding<Int> {
        Binding(get: { model.lineCount }, set: { value in Task { await model.selectLineCount(value) } })
    }
    private var projectSelection: Binding<String?> {
        Binding(get: { model.selectedProjectPath }, set: { value in Task { await model.selectProject(path: value) } })
    }
    private var searchSelection: Binding<String> {
        Binding(get: { model.searchText }, set: { model.searchText = $0 })
    }
    private func stateMessage(_ message: String, symbol: String) -> some View {
        Label(message, systemImage: symbol).font(.body).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: 540)
    }
    private func copyDisplayedText() {
        guard let text = model.filteredText else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private func revealSelectedLog() {
        guard let path = model.selectedLog?.filePath else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }
    @ViewBuilder private func projectEvent(_ event: ManagedLogEvent) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if event.isParsed {
                let isError = ["ERROR", "CRITICAL", "EMERGENCY", "ALERT"].contains(event.level ?? "")
                let isWarning = event.level == "WARNING"
                let expanded = expandedEvents.contains(event.id)
                HStack(spacing: 8) {
                    Circle()
                        .fill(isError ? Color.red : isWarning ? Color.orange : event.level == "INFO" || event.level == "NOTICE" ? Color.green : Color.secondary)
                        .frame(width: 7, height: 7)
                    Text(event.message).font(.system(size: 12.5, design: .monospaced)).textSelection(.enabled)
                    if let timestamp = event.timestamp {
                        Text(timestamp).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if event.stackTrace != nil {
                        if !expanded {
                            let frames = event.stackTrace!.components(separatedBy: "\n").filter { $0.hasPrefix("#") }.count
                            if frames > 0 {
                                Text("Trace ×\(frames)")
                                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 7).frame(height: 20)
                                    .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                        }
                        Button(expanded ? "Collapse" : "Expand") {
                            if expanded { expandedEvents.remove(event.id) } else { expandedEvents.insert(event.id) }
                        }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                    } else {
                        Button { copyToClipboard(event.raw) } label: {
                            SettingsCopyGlyph(size: 16)
                        }
                        .buttonStyle(.plain).help("Copy this log entry")
                    }
                }
                if let stackTrace = event.stackTrace, expanded {
                    Text(stackTrace)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    HStack {
                        Spacer()
                        Button("Copy Trace") { copyToClipboard(stackTrace) }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                    }
                }
            } else {
                Text(event.raw).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    private func copyToClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private func chooseProjectLogFile() {
        guard let project = model.selectedProject else { return }
        let root = URL(fileURLWithPath: project.path, isDirectory: true).standardizedFileURL
        let logsDirectory = root.appendingPathComponent("storage/logs", isDirectory: true)
        let panel = NSOpenPanel()
        panel.title = "Choose a Project Log"
        panel.prompt = "Add Log"
        panel.directoryURL = FileManager.default.fileExists(atPath: logsDirectory.path) ? logsDirectory : root
        panel.allowedContentTypes = [.plainText]
        panel.allowsOtherFileTypes = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let selected = panel.url?.standardizedFileURL else { return }
        let rootPath = root.path.hasSuffix("/") ? root.path : root.path + "/"
        guard selected.path.hasPrefix(rootPath) else {
            projectSourceError = "Choose a log file inside the selected project."
            return
        }
        let relativePath = String(selected.path.dropFirst(rootPath.count))
        Task {
            do {
                try await model.addProjectSource(relativePath: relativePath)
                projectSourceError = nil
            } catch {
                projectSourceError = error.localizedDescription
            }
        }
    }
}
