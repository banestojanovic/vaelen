import SwiftUI
import AppKit
import VaelenIPC
import VaelenCore

struct DatabaseWorkspaceView: View {
    let model: AppModel
    let projects: [ProjectWire]
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedPath = ""
    @State private var selectedDatabase = ""
    @State private var createName = ""
    @State private var showingCreateConfirmation = false
    @State private var showingSwitchConfirmation = false
    @State private var copied = false

    private var linkedProjects: [ProjectWire] {
        projects.filter { $0.registration == ProjectRegistrationKind.linked.rawValue && $0.availability == PathAvailability.available.rawValue }
    }

    private var selectedProject: ProjectWire? { linkedProjects.first { $0.path == selectedPath } }
    private var result: ProjectDatabaseResult? { selectedProject.flatMap(model.projectDatabaseResult(for:)) }
    private var snapshot: ProjectDatabaseSnapshot? { result?.snapshot }
    private var isHealthy: Bool { snapshot?.serviceHealth == "healthy" }
    private var currentDatabase: String { snapshot?.environment.database ?? "" }
    private var canOpenConnection: Bool { isHealthy && snapshot?.availableDatabases?.contains(currentDatabase) == true }
    private var databaseClientUnavailableReason: String? { model.databaseClientUnavailableReason(for: snapshot?.environment.driver) }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Text("Databases").font(.system(size: 15, weight: .semibold))
                Spacer()
                if let selectedProject {
                    SettingsPopup(value: $selectedPath, options: linkedProjects.map(\.path)) { path in
                        Text(linkedProjects.first { $0.path == path }?.name ?? path)
                    }
                    .accessibilityLabel("Project")
                    Menu {
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.loadProjectDatabase(selectedProject, action: .list) } }
                            .disabled(model.projectDatabaseInFlight.contains(selectedProject.path))
                        Button("Open in Database Client", systemImage: "arrow.up.right.square") { Task { await model.openProjectDatabase(selectedProject) } }
                            .disabled(!canOpenConnection || databaseClientUnavailableReason != nil)
                        Divider()
                        Button("Switch to \(selectedDatabase.isEmpty ? "…" : selectedDatabase)…") { showingSwitchConfirmation = true }
                            .disabled(!isHealthy || selectedDatabase.isEmpty || selectedDatabase == currentDatabase || snapshot?.availableDatabases?.contains(selectedDatabase) != true || snapshot?.environment.revision == nil)
                        Button("New Database…") { promptNewDatabase() }
                            .disabled(!isHealthy)
                    } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 28, height: 28) }
                    .menuStyle(.borderlessButton)
                    .tint(.secondary)
                    .accessibilityLabel("Database actions")
                }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            if linkedProjects.isEmpty {
                ContentUnavailableView("No Linked Projects", systemImage: "folder", description: Text("Link an available project folder before managing its database."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let selectedProject {
                databaseDetails(selectedProject)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .task(id: selectedProject.path) { await model.loadProjectDatabase(selectedProject) }
            }
        }
        .onAppear { if selectedPath.isEmpty { selectedPath = linkedProjects.first?.path ?? "" } }
        .onChange(of: selectedPath) { _, path in
            selectedDatabase = ""
            copied = false
        }
        .onChange(of: snapshot?.environment.revision) { _, _ in
            if selectedDatabase.isEmpty { selectedDatabase = currentDatabase }
        }
        .confirmationDialog("Create database \(createName)?", isPresented: $showingCreateConfirmation, titleVisibility: .visible) {
            Button("Create Database") {
                guard let selectedProject else { return }
                let databaseName = createName.trimmingCharacters(in: .whitespacesAndNewlines)
                Task { await model.loadProjectDatabase(selectedProject, action: .create, databaseName: databaseName, confirmed: true) }
                createName = ""
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This creates a database in the matching Vaelen-managed \(snapshot?.environment.driver?.rawValue ?? "") instance. It does not change the project .env file.")
        }
        .confirmationDialog("Switch \(selectedProject?.name ?? "project") to \(selectedDatabase)?", isPresented: $showingSwitchConfirmation, titleVisibility: .visible) {
            Button("Update .env", role: .destructive) {
                guard let selectedProject, let revision = snapshot?.environment.revision else { return }
                Task { await model.loadProjectDatabase(selectedProject, action: .switchDatabase, databaseName: selectedDatabase, confirmed: true, expectedRevision: revision) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Vaelen will update only DB_DATABASE in this project's .env file. Review the change before confirming.")
        }
    }

    @ViewBuilder
    private func databaseDetails(_ project: ProjectWire) -> some View {
        if model.projectDatabaseInFlight.contains(project.path) && snapshot == nil {
            ProgressView("Reading project database settings…").frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            SettingsPageScroll {
                if let error = model.projectDatabaseErrors[project.path] {
                    Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                }
                if let reason = snapshot?.unavailableReason {
                    ContentUnavailableView("Database Unavailable", systemImage: "externaldrive.badge.exclamationmark", description: Text(reason))
                }
                if let snapshot, snapshot.environment.driver == .sqlite, snapshot.environment.unavailableReason == nil {
                    sqliteGroup(project, snapshot)
                } else if let snapshot {
                    SettingsGroup("Connection — \(snapshot.serviceInstanceName ?? snapshot.environment.driver?.rawValue ?? "instance")") {
                        connectionRow("Name", snapshot.serviceInstanceName ?? snapshot.environment.driver?.rawValue ?? "—", showsDivider: false)
                        connectionRow("Host", snapshot.environment.host ?? "—", showsDivider: true)
                        connectionRow("Port", snapshot.environment.port.map(String.init) ?? "—", showsDivider: true)
                        connectionRow("Database", snapshot.environment.database ?? "—", showsDivider: true)
                        connectionRow("Username", snapshot.environment.username ?? "—", showsDivider: true)
                        SettingsRow("Password", detail: snapshot.environment.passwordConfigured ? "••••••••" : "Not configured") { }
                            .settingsTopDivider(shows: true)
                        SettingsRow("Connection string", detail: connectionString(snapshot)) {
                            Button("Copy Connection") {
                                Task { await model.copyProjectDatabaseConnection(project); copied = true }
                            }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24, cornerRadius: VaelenUI.controlRadius))
                            .disabled(!canOpenConnection)
                        }
                        .settingsTopDivider(shows: true)
                    }
                    if copied { Text("Connection copied").font(.caption).foregroundStyle(.secondary) }
                    if let databaseClientUnavailableReason {
                        Text(databaseClientUnavailableReason).font(.caption).foregroundStyle(.secondary)
                    }
                    if let reason = snapshot.serviceUnavailableReason {
                        Label(reason, systemImage: "exclamationmark.triangle").font(.callout).foregroundStyle(.secondary)
                    } else if snapshot.serviceHealth == nil && snapshot.unavailableReason == nil {
                        Label("No matching managed database instance is registered for this project port.", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    } else if snapshot.serviceHealth == "stopped" {
                        Label("Start this database instance from Services before listing or opening databases.", systemImage: "info.circle").font(.callout).foregroundStyle(.secondary)
                    }
                    SettingsGroup("Databases on this instance", footnote: "Databases belong to instances. Each project binds to one database.") {
                        if let databases = snapshot.availableDatabases, !databases.isEmpty {
                            ForEach(Array(databases.enumerated()), id: \.element) { index, name in
                                SettingsRow(name, detail: name == currentDatabase ? "Used by \(project.name)" : nil, leading: AnyView(
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(red: 0.18, green: 0.43, blue: 0.62))
                                        Image(systemName: "cylinder.split.1x2").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                                    }.frame(width: 28, height: 28)
                                )) {
                                    HStack(spacing: 10) {
                                        if name == currentDatabase {
                                            Text("Bound")
                                                .font(.system(size: 11, weight: .medium)).foregroundStyle(.green)
                                                .padding(.horizontal, 7).frame(height: 20)
                                                .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                        }
                                        Button("Open") { selectedDatabase = name }
                                            .buttonStyle(SettingsPlainButtonStyle())
                                            .disabled(name == currentDatabase)
                                    }
                                }
                                .settingsTopDivider(shows: index > 0)
                            }
                        } else {
                            SettingsRow("No databases", detail: "No databases are available on this instance.") { }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func sqliteGroup(_ project: ProjectWire, _ snapshot: ProjectDatabaseSnapshot) -> some View {
        let filePath = snapshot.environment.database ?? "database/database.sqlite"
        let fileURL = filePath.hasPrefix("/") ? URL(fileURLWithPath: filePath) : URL(fileURLWithPath: project.path).appendingPathComponent(filePath)
        let exists = FileManager.default.fileExists(atPath: fileURL.path)
        SettingsGroup("SQLite", footnote: "Used by \(project.name). SQLite files live inside the project folder.") {
            SettingsRow("File", detail: "\(displayPath(fileURL.path)) · \(exists ? "file exists" : "file does not exist")") {
                HStack(spacing: 8) {
                    Button("Open in Database Client") { model.openSQLiteFileInDatabaseClient(fileURL) }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 24, cornerRadius: VaelenUI.controlRadius))
                        .disabled(!exists || databaseClientUnavailableReason != nil)
                        .help(databaseClientUnavailableReason ?? "Open the SQLite file in a compatible database client")
                    Button("Reveal in Finder") { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }
                        .buttonStyle(SettingsPlainButtonStyle())
                        .disabled(!exists)
                }
            }
            if !exists {
                SettingsRow("Create Database File", detail: "Laravel creates this file on first use, or create an empty database file now.") {
                    Button("Create…") { createSQLiteFile(at: fileURL, for: project) }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 24, cornerRadius: VaelenUI.controlRadius))
                }
                .settingsTopDivider(shows: true)
            }
        }
        if let databaseClientUnavailableReason {
            Text(databaseClientUnavailableReason).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func createSQLiteFile(at url: URL, for project: ProjectWire) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            _ = FileManager.default.createFile(atPath: url.path, contents: Data())
        } catch {
            return
        }
        Task { await model.loadProjectDatabase(project) }
    }

    private func connectionRow(_ label: String, _ value: String, showsDivider: Bool) -> some View {
        SettingsRow(label, detail: value) {
            Button { copyDatabaseValue(value) } label: { SettingsCopyGlyph(size: 14) }
                .buttonStyle(.plain)
                .accessibilityLabel("Copy \(label)")
                .disabled(value == "—")
        }
        .settingsTopDivider(shows: showsDivider)
    }

    private func promptNewDatabase() {
        let alert = NSAlert()
        alert.messageText = "New Database"
        alert.informativeText = "Enter the name for the new database in \(snapshot?.serviceInstanceName ?? "this instance")."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        alert.accessoryView = field
        alert.addButton(withTitle: "Create")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn {
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { return }
            createName = name
            showingCreateConfirmation = true
        }
    }

    private func copyDatabaseValue(_ value: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    private func connectionString(_ snapshot: ProjectDatabaseSnapshot) -> String {
        let driver = snapshot.environment.driver?.rawValue ?? "db"
        let user = snapshot.environment.username ?? "—"
        let host = snapshot.environment.host ?? "—"
        let port = snapshot.environment.port.map(String.init) ?? "—"
        let database = snapshot.environment.database ?? "—"
        return "\(driver)://\(user)@\(host):\(port)/\(database)"
    }
}
