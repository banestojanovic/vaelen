import SwiftUI
import VaelenIPC
import VaelenCore

struct DatabaseWorkspaceView: View {
    let model: AppModel
    let projects: [ProjectWire]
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
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Databases").font(.largeTitle.weight(.semibold))
                    Text("Project connections and database selection").foregroundStyle(.secondary)
                }
                Spacer()
                if let selectedProject {
                    Picker("Project", selection: $selectedPath) {
                        ForEach(linkedProjects, id: \.path) { project in Text(project.name).tag(project.path) }
                    }
                    .frame(width: 240)
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.loadProjectDatabase(selectedProject, action: .list) } }
                        .disabled(model.projectDatabaseInFlight.contains(selectedProject.path))
                }
            }
            .padding(22)
            Divider()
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
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if let error = model.projectDatabaseErrors[project.path] {
                        Label(error, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.red)
                    }
                    if let reason = snapshot?.unavailableReason {
                        ContentUnavailableView("Database Unavailable", systemImage: "externaldrive.badge.exclamationmark", description: Text(reason))
                    }
                    if let snapshot {
                        GroupBox("Connection") {
                            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 9) {
                                databaseRow("Project", snapshot.projectName)
                                databaseRow("Driver", snapshot.environment.driver?.rawValue ?? "Unknown")
                                databaseRow("Host", snapshot.environment.host ?? "—")
                                databaseRow("Port", snapshot.environment.port.map(String.init) ?? "—")
                                databaseRow("Database", snapshot.environment.database ?? "—")
                                databaseRow("User", snapshot.environment.username ?? "—")
                                databaseRow("Instance", snapshot.serviceInstanceName ?? "No matching managed instance")
                                databaseRow("Service", [snapshot.serviceVersion, snapshot.serviceHealth].compactMap { $0 }.joined(separator: " · ").isEmpty ? "Unavailable" : [snapshot.serviceVersion, snapshot.serviceHealth].compactMap { $0 }.joined(separator: " · "))
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 5)
                        }
                        HStack {
                            Button("Copy Connection URL", systemImage: "doc.on.doc") {
                                Task { await model.copyProjectDatabaseConnection(project); copied = true }
                            }
                            .disabled(!canOpenConnection)
                            if copied { Text("Connection URL copied").font(.caption).foregroundStyle(.secondary) }
                            Button("Open in Database Client", systemImage: "arrow.up.right.square") { Task { await model.openProjectDatabase(project) } }
                                .disabled(!canOpenConnection || databaseClientUnavailableReason != nil)
                                .help(databaseClientUnavailableReason ?? "Open the project connection in a compatible database client")
                        }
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
                        GroupBox("Databases in this instance") {
                            HStack {
                                Picker("Current database", selection: $selectedDatabase) {
                                    ForEach(snapshot.availableDatabases ?? [], id: \.self) { Text($0).tag($0) }
                                }
                                .frame(maxWidth: 320)
                                Button("Switch Database…") { showingSwitchConfirmation = true }
                                    .disabled(!isHealthy || selectedDatabase.isEmpty || selectedDatabase == currentDatabase || snapshot.availableDatabases?.contains(selectedDatabase) != true || snapshot.environment.revision == nil)
                                Spacer()
                                TextField("New database name", text: $createName).frame(width: 190)
                                Button("Create…") { showingCreateConfirmation = true }
                                    .disabled(!isHealthy || createName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                            }
                        }
                    }
                }
                .padding(22)
            }
        }
    }

    private func databaseRow(_ label: String, _ value: String) -> some View {
        GridRow {
            Text(label).foregroundStyle(.secondary)
            Text(value).textSelection(.enabled)
        }
    }
}
