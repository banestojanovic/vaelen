import SwiftUI
import VaelenIPC
import VaelenCore

private enum WorkspaceSection: String, CaseIterable, Hashable, Identifiable {
    case projects = "Projects"
    case mail = "Mail"
    case databases = "Databases"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .projects: "folder"
        case .mail: "envelope"
        case .databases: "cylinder.split.1x2"
        }
    }
}

struct WorkspaceWindow: View {
    let model: AppModel
    @State private var selection: WorkspaceSection = .projects
    @State private var isLaravelWizardPresented = false

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(WorkspaceSection.allCases) { section in
                    Label(section.rawValue, systemImage: section.symbol).tag(section)
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("Workspace")
            .navigationSplitViewColumnWidth(min: 180, ideal: 205, max: 250)
        } detail: {
            switch selection {
            case .projects:
                projects
            case .mail:
                MailWorkspaceView(model: model)
            case .databases:
                databases
            }
        }
        .frame(minWidth: 850, minHeight: 560)
        .sheet(isPresented: $isLaravelWizardPresented) {
            LaravelProjectWizard(model: model)
        }
        .onAppear { model.startMonitoring() }
        .onDisappear { SettingsWindowActivation.restoreMenuBarOnlyActivation() }
    }

    @ViewBuilder
    private var databases: some View {
        switch model.state {
        case .connecting:
            ProgressView("Connecting to Vaelen Core…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            ContentUnavailableView("Core Unavailable", systemImage: "exclamationmark.triangle", description: Text(model.coreLaunchError ?? "Vaelen Core could not be reached."))
        case .incompatible(let reason):
            ContentUnavailableView("Core Needs Attention", systemImage: "exclamationmark.triangle", description: Text(reason))
        case .running(_, let projects, _, _, _, _, _, _, _):
            DatabaseWorkspaceView(model: model, projects: projects)
        }
    }

    @ViewBuilder
    private var projects: some View {
        switch model.state {
        case .connecting:
            ProgressView("Connecting to Vaelen Core…").frame(maxWidth: .infinity, maxHeight: .infinity)
        case .unavailable:
            ContentUnavailableView("Core Unavailable", systemImage: "exclamationmark.triangle", description: Text(model.coreLaunchError ?? "Vaelen Core could not be reached."))
        case .incompatible(let reason):
            ContentUnavailableView("Core Needs Attention", systemImage: "exclamationmark.triangle", description: Text(reason))
        case .running(_, let projects, _, _, _, _, _, _, _):
            VStack(alignment: .leading, spacing: 0) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Projects").font(.largeTitle.weight(.semibold))
                        Text("Your local PHP projects").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("New Laravel Project", systemImage: "plus") {
                        isLaravelWizardPresented = true
                    }
                    .disabled(model.relationshipMutationInFlight)
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                }.padding(22)
                ProjectsView(projects: projects, reports: model.projectReports, model: model)
            }
        }
    }
}
