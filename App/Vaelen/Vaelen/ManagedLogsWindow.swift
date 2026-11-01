import SwiftUI
import AppKit
import UniformTypeIdentifiers
import VaelenCore
import VaelenIPC

struct ManagedLogsWindow: View {
    let model: ManagedLogViewerModel
    @State private var projectSourceError: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.selectedLog?.title ?? "Service Logs").font(.headline)
                    Text(model.selectedLog?.service ?? "Vaelen-managed services").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Picker("Project", selection: projectSelection) {
                    Text("All Projects").tag(Optional<String>.none)
                    ForEach(model.projects.filter { $0.availability == "available" }, id: \.path) { project in
                        Text(project.name).tag(Optional(project.path))
                    }
                }
                .frame(minWidth: 150).accessibilityLabel("Project log sources")
                Picker("Log", selection: selection) {
                    Text("Select a log").tag(Optional<String>.none)
                    ForEach(model.catalog, id: \.id) { entry in Text(entry.title).tag(Optional(entry.id)) }
                }
                .labelsHidden().frame(minWidth: 220).accessibilityLabel("Log source")
                Button("Add Log File", systemImage: "plus") { chooseProjectLogFile() }
                    .controlSize(.small).disabled(model.selectedProject == nil)
                }
                HStack(spacing: 10) {
                Picker("Recent lines", selection: lineSelection) {
                    ForEach(ManagedLogViewerModel.lineChoices, id: \.self) { Text("\($0) lines").tag($0) }
                }
                .frame(width: 125).accessibilityLabel("Number of recent log lines")
                TextField("Search logs", text: searchSelection)
                    .textFieldStyle(.roundedBorder).frame(width: 180).accessibilityLabel("Search log text")
                Spacer()
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                    .controlSize(.small).accessibilityLabel("Refresh selected service log")
                    .disabled(model.catalogState == .loading)
                Button("Copy", systemImage: "doc.on.doc") { copyDisplayedText() }
                    .controlSize(.small).accessibilityLabel("Copy displayed service log text")
                    .disabled(model.filteredText?.isEmpty != false)
                Button(model.isFollowing ? "Pause" : "Follow", systemImage: model.isFollowing ? "pause.fill" : "play.fill") {
                    model.setFollowing(!model.isFollowing)
                }.controlSize(.small)
                Button("Reveal in Finder", systemImage: "folder") { revealSelectedLog() }
                    .controlSize(.small).disabled(model.selectedLog?.filePath == nil)
                }
            }
            .padding(14)
            Divider()
            VStack(spacing: 8) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                if let projectSourceError {
                    Label(projectSourceError, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
            }.padding(16)
        }
        .frame(minWidth: 620, minHeight: 360)
        .task { await model.refresh() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard model.isFollowing else { continue }
                await model.followTick()
            }
        }
        .onDisappear { model.invalidatePendingReads() }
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
                        LazyVStack(alignment: .leading, spacing: 10) {
                            if model.visibleEvents.isEmpty {
                                Text("No log entries match this search.").foregroundStyle(.secondary).padding(12)
                            }
                            ForEach(model.visibleEvents) { event in projectEvent(event) }
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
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
                HStack(spacing: 8) {
                    if let timestamp = event.timestamp { Text(timestamp).foregroundStyle(.secondary) }
                    if let level = event.level {
                        Text(level).font(.caption.weight(.semibold))
                            .foregroundStyle(level == "ERROR" || level == "CRITICAL" || level == "EMERGENCY" ? .red : .secondary)
                    }
                    Spacer()
                    Button("Copy Trace", systemImage: "doc.on.doc") { copyToClipboard(event.stackTrace ?? event.raw) }
                        .labelStyle(.iconOnly).help("Copy this log entry and trace")
                }
                Text(event.message).font(.system(.body, design: .monospaced)).textSelection(.enabled)
                if let stackTrace = event.stackTrace {
                    DisclosureGroup("Stack Trace") {
                        Text(stackTrace).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 5)
                    }
                }
            } else {
                Text(event.raw).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .textBackgroundColor).opacity(0.55), in: RoundedRectangle(cornerRadius: 7))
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
