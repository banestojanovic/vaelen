import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC
import VaelenCore

struct ProjectSelectedDetail: View {
    let project: ProjectWire
    let model: AppModel
    @State private var confirmUnlink = false
    @State private var confirmStart = false
    @State private var confirmRelease = false
    @State private var showEnvironmentFileEditor = false
    @State private var envFocusRequest = 0
    @State private var shareRoute: RouteIntent?
    @State private var sharingSheetPresented = false
    @State private var showAdoption = false
    @Environment(\.colorScheme) private var colorScheme

    private var report: ProjectEnvironmentReport? { model.projectReports.first { $0.identity.path == project.path } }
    private var routes: [RouteIntent]? { routesForProject(project, report: report, configured: model.configuredRoutes) }
    private var lifecycle: AppModel.ProjectLifecycleState { model.projectLifecycleState(for: project) }

    var body: some View {
        if showAdoption, let report, report.desired.file == .absent {
            AdoptionReviewPage(project: project, report: report, model: model)
        } else {
            detailContent
        }
    }

    private var detailContent: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .center, spacing: 10) {
                SettingsSiteTile(letter: settingsFrameworkInitial(project.detectedFramework), color: settingsFrameworkColor(project.detectedFramework), size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text(project.name).font(.system(size: 15, weight: .semibold))
                    Text(displayPath(project.path)).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Label(lifecycle.plan?.state == .satisfied ? "Running" : "Stopped", systemImage: "circle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(lifecycle.plan?.state == .satisfied ? Color.green : Color.secondary)
                    .labelStyle(.iconOnly)
                Text(lifecycle.plan?.state == .satisfied ? "Running" : "Stopped").font(.system(size: 11)).foregroundStyle(.secondary)
                Menu {
                    Button("Open Folder", systemImage: "folder") { model.openProjectFolder(project) }.disabled(!model.canOpenProjectFolder(project))
                    if isPHPProject {
                        Button("Edit .env", systemImage: "doc.text") { envFocusRequest += 1 }
                            .disabled(!model.canOpenProjectFolder(project) || project.registration != ProjectRegistrationKind.linked.rawValue)
                        Button("Tinker", systemImage: "terminal") { model.openProjectTinker(project) }.disabled(!model.canOpenProjectFolder(project))
                    }
                    if let report {
                        let action = model.tablePlusAction(report)
                        Button("Open Database", systemImage: "cylinder.split.1x2") { model.openProjectDatabaseInTablePlus(report) }.disabled(!action.isEnabled).help(action.reason)
                    }
                    Button("Copy Path", systemImage: "doc.on.doc") { model.copyProjectPath(project) }
                    Divider()
                    Button("Unlink Project…", systemImage: "link.badge.minus", role: .destructive) { confirmUnlink = true }.settingsDestructiveTint()
                        .disabled(model.relationshipMutationInFlight)
                } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 28, height: 28) }.menuStyle(.borderlessButton).tint(.secondary).accessibilityLabel("Project actions")
            }
            HStack(spacing: 10) {
                projectMetric("Runtime", projectPHPText, runtimeDetail)
                projectMetric("Site", projectRouteValue, projectRouteDetail)
                projectMetric("Database", projectDatabaseValue, projectDatabaseDetail)
            }
            if let report, report.desired.file == .absent {
                SettingsBanner(tone: .neutral, symbol: "info.circle", title: "Not adopted yet", detail: "\(project.name) has no vaelen.yml. Review the adoption plan to record vaelen.yml and claim its service bindings.") {
                    Button("Review adoption…") { showAdoption = true }
                        .buttonStyle(SettingsPrimaryButtonStyle(height: 24))
                }
            }
            if let routes, !routes.isEmpty {
                SettingsInsetCard {
                    VStack(alignment: .leading, spacing: 7) {
                        HStack(alignment: .center, spacing: 10) {
                            VStack(alignment: .leading, spacing: 2) {
                                if model.projectSiteErrorInFlight.contains(project.path) {
                                    Text("Site error").font(.system(size: 13, weight: .medium))
                                    ProgressView("Checking recent site errors…").controlSize(.small)
                                } else if let siteError = model.projectSiteErrors[project.path] ?? nil {
                                    Text("Site error").font(.system(size: 13, weight: .medium))
                                    Text("\(siteError.message)\(siteError.timestamp.map { "\nLast seen \($0) in \(siteError.source) log." } ?? "")")
                                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                } else {
                                    Text("No recent site error").font(.system(size: 13, weight: .medium))
                                    Text("No recent site error found in the project log or Caddy log.").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 12)
                            Button("Refresh") {
                                model.refreshProjectSiteError(project, hosts: Set(routes.map { $0.route.hostname }))
                            }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                            .disabled(model.projectSiteErrorInFlight.contains(project.path))
                        }
                        if !model.projectSiteErrorInFlight.contains(project.path), let error = model.projectSiteErrorMessages[project.path] {
                            Label("Could not read recent site errors: \(error)", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        }
                    }
                }
                .task(id: project.path + routes.map { $0.route.hostname }.joined(separator: ",")) {
                    model.refreshProjectSiteError(project, hosts: Set(routes.map { $0.route.hostname }))
                }
            }
            SettingsGroup("Project") {
                VStack(alignment: .leading, spacing: 10) {
                    if lifecycle.plan?.state == .satisfied {
                        SettingsRow("Stop project", detail: "\(projectRouteValue) · \(projectDatabaseValue)") {
                            Button("Stop Project") { confirmRelease = true }
                                .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                                .disabled(model.relationshipMutationInFlight || lifecycle.isMutating || lifecycle.isLoadingPlan || !coreAvailable)
                        }
                    } else {
                        SettingsRow("Start plan", detail: "Caddy, \(projectDatabaseValue) and the dev processes below will run for this project.") {
                            Button("Review Start Plan") { Task { await model.reviewProjectStart(project) } }
                                .buttonStyle(SettingsPrimaryButtonStyle(height: 24))
                                .disabled(model.relationshipMutationInFlight || lifecycle.isMutating || lifecycle.isLoadingPlan || !coreAvailable)
                        }
                    }
                    SettingsRow("Release Project Services", detail: "Frees service claims held by \(project.name). Services keep running for other projects.") {
                        Button("Release Project Services…") { confirmRelease = true }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                            .settingsDestructiveTint()
                            .disabled(model.relationshipMutationInFlight || lifecycle.isMutating || lifecycle.isLoadingPlan || !coreAvailable)
                    }
                    if confirmRelease {
                        SettingsBanner(tone: .warn, symbol: "exclamationmark.triangle", title: "Release this project’s service claims?", detail: "\(project.name) will stop claiming its bound services. Running services stay up for other projects.") {
                            Button("Release This Project’s Service Claims") {
                                confirmRelease = false
                                Task { await model.stopProject(project) }
                            }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                            .settingsDestructiveTint()
                            .disabled(lifecycle.isMutating || model.relationshipMutationInFlight)
                            Button("Cancel") { confirmRelease = false }
                                .buttonStyle(SettingsPlainButtonStyle())
                        }
                    }
                    if lifecycle.isLoadingPlan {
                        HStack(spacing: 7) { ProgressView().controlSize(.small); Text("Loading a fresh, non-mutating Core plan…").font(.caption).foregroundStyle(.secondary) }
                    }
                    if let plan = lifecycle.plan, plan.state != .satisfied {
                        VStack(alignment: .leading, spacing: 5) {
                            Text("Plan · \(plan.state.rawValue.capitalized)").font(.caption.weight(.semibold))
                            ForEach(plan.operations, id: \.id) { operation in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(operation.action.rawValue.capitalized) \(operation.resource.rawValue) · \(operation.disposition.rawValue)").font(.caption)
                                    if let reason = operation.reason, !reason.isEmpty { Text(reason).font(.caption2).foregroundStyle(.secondary) }
                                }
                            }
                            if plan.operations.isEmpty { Text("No project operations are required.").font(.caption).foregroundStyle(.secondary) }
                            if let bindings = lifecycle.reviewedSpec?.services, !bindings.isEmpty {
                                Text("Reviewed service bindings").font(.caption.weight(.semibold)).padding(.top, 3)
                                ForEach(bindings, id: \.alias.value) { binding in
                                    Text(serviceBindingDescription(binding))
                                        .font(.caption).textSelection(.enabled)
                                }
                            }
                            if plan.state == .actionable {
                                Button("Confirm and Start…", systemImage: "play.fill") { confirmStart = true }
                                    .buttonStyle(SettingsPrimaryButtonStyle(height: 24))
                                    .disabled(model.relationshipMutationInFlight || lifecycle.isMutating)
                                    .confirmationDialog("Start \(project.name)?", isPresented: $confirmStart, titleVisibility: .visible) {
                                        Button("Start Project") { Task { await model.activateProject(project) } }
                                            .disabled(lifecycle.plan?.state != .actionable || lifecycle.isMutating || model.relationshipMutationInFlight)
                                        Button("Cancel", role: .cancel) { }
                                    } message: {
                                        Text("Review the current Core plan above. Starting applies Vaelen-managed project resources described by this plan.")
                                    }
                            } else if plan.state == .blocked {
                                Label("Start is unavailable while this plan is blocked.", systemImage: "hand.raised.fill").font(.caption).foregroundStyle(.orange)
                            } else {
                                Label("The project already matches its desired state.", systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color(nsColor: .controlBackgroundColor).opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                    }
                    if lifecycle.isMutating {
                        HStack(spacing: 7) { ProgressView().controlSize(.small); Text("Executing project operation…").font(.caption).foregroundStyle(.secondary) }
                    }
                    if lifecycle.isRefreshing {
                        HStack(spacing: 7) { ProgressView().controlSize(.small); Text("Refreshing the project report from Core…").font(.caption).foregroundStyle(.secondary) }
                    }
                    if let execution = lifecycle.execution {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Execution · \(execution.state.rawValue.capitalized) · final plan \(execution.finalPlan.state.rawValue)").font(.caption.weight(.semibold))
                            ForEach(execution.operations, id: \.operationID) { operation in
                                Label("\(operation.message)\(operation.verified ? " · verified" : " · not verified")", systemImage: operation.verified ? "checkmark.circle" : "exclamationmark.triangle")
                                    .font(.caption).foregroundStyle(operation.verified ? Color.secondary : Color.orange)
                            }
                            if execution.operations.isEmpty { Text("No execution steps were returned.").font(.caption).foregroundStyle(.secondary) }
                            let operationResultsVerified = execution.operations.allSatisfy(\.verified)
                            let executionVerified = execution.state == .succeeded && operationResultsVerified && (lifecycle.stopping || execution.finalPlan.state == .satisfied)
                            if lifecycle.isRefreshing {
                                Label("Core execution returned. Waiting for the refreshed project report.", systemImage: "arrow.clockwise").font(.caption).foregroundStyle(.secondary)
                            } else if !executionVerified || lifecycle.refreshError != nil {
                                Label("The requested state is incomplete or blocked. Review the final plan and operation results.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange)
                            } else {
                                Label(lifecycle.stopping ? "Core verified the reported stop and ownership results. The final plan describes any remaining start actions." : "Core reports the requested state as satisfied and verified.", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                            }
                        }
                    }
                    if let error = lifecycle.error { VaelenStatusLabel(error, systemImage: "exclamationmark.triangle", tint: .red).font(.caption) }
                    if let error = lifecycle.refreshError { VaelenStatusLabel("Could not refresh final project state: \(error)", systemImage: "arrow.clockwise.circle", tint: .orange).font(.caption) }
                }
            }
            HStack(spacing: 8) {
                if lifecycle.plan?.state == .satisfied {
                    if let routes, routes.count == 1, let route = routes.first {
                        Button("Open Site") { model.openProjectRoute(route) }
                            .buttonStyle(SettingsPrimaryButtonStyle(height: 28))
                            .disabled(route.route.hostname.isEmpty)
                    } else if let routes, routes.count > 1 {
                        Menu {
                            ForEach(Array(routes.enumerated()), id: \.element.route.id) { _, item in
                                Button(item.route.hostname, systemImage: item.route.tls == .local ? "lock.fill" : "globe") { model.openProjectRoute(item) }
                            }
                        } label: { Label("Open Site", systemImage: "safari") }
                        .buttonStyle(SettingsPrimaryButtonStyle(height: 28))
                    } else {
                        Button("Open Site") { }.buttonStyle(SettingsPrimaryButtonStyle(height: 28)).disabled(true)
                    }
                } else {
                    Button("Start Project") { Task { await model.reviewProjectStart(project) } }
                        .buttonStyle(SettingsPrimaryButtonStyle(height: 28))
                        .disabled(model.relationshipMutationInFlight || lifecycle.isMutating || lifecycle.isLoadingPlan || !coreAvailable)
                }
                Button("Open in Editor") { model.openProjectInEditor(project) }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 28))
                    .disabled(!model.canOpenProjectFolder(project))
                Button("Open Terminal") { model.openProjectTerminal(project) }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 28))
                    .disabled(!model.canOpenProjectFolder(project))
            }
            if isPHPProject {
                ProjectEnvironmentSection(project: project, model: model, focusRequest: envFocusRequest)
                SettingsGroup("Tinker", footnote: "Run code in the project context.") {
                    SettingsRow("Tinker", detail: "Opens an interactive php artisan tinker session in your terminal for this project.") {
                        Button("Open Tinker in Terminal") { model.openProjectTinker(project) }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                            .disabled(!model.canOpenProjectFolder(project))
                    }
                }
            }
            if project.registration == ProjectRegistrationKind.linked.rawValue, report != nil {
                if project.siteKind != nil {
                    CompiledSiteControls(project: project, model: model)
                } else {
                    ProjectDevProcessControls(project: project, model: model)
                }
            }
            SettingsGroup("Runtimes") {
                if report?.observed.php.resolvedVersion != nil || report?.observed.php.overrideVersion != nil {
                    SettingsRow("PHP", detail: "\(projectPHPText) · \(projectPHPMode)", leading: AnyView(serviceTile(color: Color(red: 0.29, green: 0.37, blue: 0.65), symbol: "shippingbox"))) {
                        ProjectPHPMenu(project: project, report: report, model: model)
                    }
                    if let version = xdebugVersion {
                        SettingsRow("Xdebug", detail: xdebugEnabled(for: version) ? "Enabled for this site" : "Disabled for this site. Breakpoints need Xdebug.") {
                            Toggle("", isOn: Binding(
                                get: { xdebugEnabled(for: version) },
                                set: { enabled in Task { await model.setPHPXdebug(version: version, enabled: enabled) } }
                            ))
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .disabled(model.relationshipMutationInFlight)
                            .accessibilityLabel("Xdebug for PHP \(version)")
                        }
                    }
                }
                if model.nodeSnapshot != nil {
                    SettingsRow("Node", detail: nodeMetricDetail, leading: AnyView(serviceTile(color: Color(red: 0.35, green: 0.54, blue: 0.29), symbol: "leaf"))) {
                        ProjectNodeMenu(project: project, model: model)
                    }
                }
            }
            SettingsGroup("Service bindings") {
                if let bindings = report?.serviceBindings, !bindings.isEmpty {
                    ForEach(Array(bindings.enumerated()), id: \.element.binding.alias.value) { index, observation in
                        SettingsRow(serviceKindTitle(observation.binding.kind), detail: "\(observation.binding.instance.value) · \(project.name)", leading: AnyView(serviceTile(color: serviceKindColor(observation.binding.kind), symbol: serviceKindSymbol(observation.binding.kind)))) {
                            Text(observation.binding.alias.value)
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 7).frame(height: 20)
                                .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        }
                        .settingsTopDivider(shows: index > 0)
                    }
                } else {
                    SettingsRow("No service bindings", detail: "Bindings appear after adoption or a reviewed start plan.") { }
                }
            }
            SettingsGroup("Sharing") {
                if let routes, !routes.isEmpty {
                    ForEach(Array(routes.enumerated()), id: \.element.route.id) { index, route in
                        sharingRow(route, showsDivider: index > 0)
                    }
                } else {
                    SettingsRow("No route", detail: "A route can be shared once this project has a site.") { }
                }
            }
            if model.projectReportErrors[project.path] != nil || report == nil {
                SettingsInsetCard {
                    Label("Adoption review is unavailable until Core provides a current project report.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if let error = model.nodeError {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            }
            if let report {
                SettingsInsetCard {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("Project environment").font(.system(size: 12, weight: .semibold))
                        projectFact("Framework", project.detectedFramework ?? "Not detected")
                        projectFact("Availability", project.availability)
                        projectFact("PHP", projectPHPText)
                        projectFact("Configured database", configuredDatabaseSummary(report))
                        projectFact("MySQL requested", report.desired.mysql.map { $0 ? "Yes" : "No" } ?? "Not specified")
                        projectFact("Vaelen MySQL service", report.observed.mysql.map { "\($0.state.rawValue) · \($0.selectedVersion ?? "version unavailable")" } ?? "Status unavailable")
                        if let routeError = model.configuredRoutesError { projectFact("Routes", "Unavailable · \(routeError)") }
                        else { projectFact("Routes", routes?.map { $0.route.hostname }.joined(separator: ", ") ?? "No configured route") }
                    }
                }
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text(model.projectReportErrors[project.path] ?? "Checking project details with Core…").font(.caption).foregroundStyle(.secondary) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Selected project details for \(project.name)")
        .sheet(isPresented: $showEnvironmentFileEditor) {
            ProjectEnvironmentFileEditorSheet(project: project, model: model)
                .frame(minWidth: 900, minHeight: 650)
        }
        .onAppear { if model.settingsFixtureWorkspaceRelease { confirmRelease = true } }
        .sheet(isPresented: $sharingSheetPresented, onDismiss: { shareRoute = nil }) {
            if let shareRoute {
                CloudflareShareSheet(project: project, route: shareRoute, isStarting: model.cloudflareTunnelInFlight) { emails in
                    Task { await model.startCloudflareTunnel(project: project, route: shareRoute, allowedEmails: emails) }
                }
            }
        }
        .confirmationDialog("Unlink \(project.name)?", isPresented: $confirmUnlink, titleVisibility: .visible) {
            Button("Unlink Project", role: .destructive) { Task { await model.unlinkProject(project) } }.settingsDestructiveTint().disabled(model.relationshipMutationInFlight)
            Button("Cancel", role: .cancel) { }
        } message: { Text("This removes Vaelen’s link only. The project folder, files, databases, and services are not deleted.") }
    }

    private var coreAvailable: Bool {
        if case .running = model.state { return true }
        return false
    }

    private func serviceBindingDescription(_ binding: ProjectServiceBinding) -> String {
        let version = binding.version ?? "any version"
        return "\(binding.alias.value) · \(binding.kind.rawValue) · \(version) · instance \(binding.instance.value)"
    }

    private var projectPHPText: String {
        guard let php = report?.observed.php else { return "Checking" }
        if let version = php.resolvedVersion { return "PHP \(version)" }
        if let override = php.overrideVersion { return "PHP \(override) unavailable" }
        return "Unavailable"
    }
    private var projectPHPMode: String { report?.observed.php.overrideVersion == nil ? "Uses shared default" : "Project override" }
    private var projectDatabaseValue: String {
        guard let report else { return "Checking" }
        if let connection = report.configured.dbConnection, !connection.isEmpty { return databaseConnectionTitle(connection) }
        if report.desired.mysql == true { return "MySQL" }
        return "Not configured"
    }
    private var projectDatabaseDetail: String {
        guard let report else { return "Checking project configuration" }
        if let bindings = report.serviceBindings, bindings.contains(where: { $0.binding.kind == .mysql || $0.binding.kind == .postgresql }) { return "bound" }
        if let connection = report.configured.dbConnection, !connection.isEmpty { return "DB_CONNECTION=\(connection)" }
        if report.desired.mysql == true { return "Requested by project" }
        return report.configured.envFilePresent ? "No DB_CONNECTION" : "No project .env file"
    }
    private func configuredDatabaseSummary(_ report: ProjectEnvironmentReport) -> String {
        if let connection = report.configured.dbConnection, !connection.isEmpty {
            return "DB_CONNECTION=\(connection)\(report.configured.envFilePresent ? "" : " · .env file unavailable")"
        }
        if report.desired.mysql == true { return "MySQL requested by project · DB_CONNECTION unavailable" }
        return report.configured.envFilePresent ? "No DB_CONNECTION configured" : "No project .env file"
    }
    private func databaseConnectionTitle(_ connection: String) -> String {
        switch connection.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "mysql", "mariadb": return "MySQL"
        case "sqlite": return "SQLite"
        case "pgsql", "postgres", "postgresql": return "PostgreSQL"
        case "sqlsrv", "mssql": return "SQL Server"
        default: return connection
        }
    }
    private var projectRouteValue: String {
        guard let routes else { return model.configuredRoutesError == nil ? "Checking" : "Unavailable" }
        return routes.first?.route.hostname ?? "No route"
    }
    private var projectRouteDetail: String {
        guard let routes else { return model.configuredRoutesError == nil ? "Checking routes" : "Route state unavailable" }
        return routes.isEmpty ? "Not configured" : (lifecycle.plan?.state == .satisfied ? "Running" : "Stopped")
    }
    private var isPHPProject: Bool {
        if report?.observed.php.resolvedVersion != nil || report?.observed.php.overrideVersion != nil { return true }
        let framework = (project.detectedFramework ?? "").lowercased()
        return framework.contains("laravel") && !framework.contains("rust") && !framework.contains("go")
    }
    private var runtimeDetail: String {
        if report == nil { return "Checking with Core" }
        if model.phpCatalogReadPending { return "Checking runtime catalog" }
        if let snapshot = model.nodeSnapshot {
            let selection = project.id.flatMap { id in snapshot.selections.first { $0.projectID.rawValue == id } }
                ?? snapshot.selections.first { $0.path == project.path }
            if let pinned = selection?.pinnedVersion { return "Node \(String("\(pinned)").split(separator: ".").first.map(String.init) ?? "\(pinned)")" }
            return "Node from PATH"
        }
        return projectPHPMode
    }
    private var xdebugVersion: String? { report?.observed.php.resolvedVersion ?? report?.observed.php.overrideVersion }
    private func xdebugEnabled(for version: String) -> Bool {
        model.phpConfiguration?.versions.first { $0.version == version }?.xdebugEnabled ?? false
    }
    private var nodeMetricDetail: String { runtimeDetail }
    private func serviceTile(color: Color, symbol: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(color).frame(width: 28, height: 28)
            Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
        }
    }

    private func serviceKindColor(_ kind: ProjectServiceKind) -> Color {
        switch kind {
        case .mysql: return Color(red: 0.18, green: 0.43, blue: 0.62)
        case .postgresql: return Color(red: 0.24, green: 0.42, blue: 0.60)
        case .redis: return Color(red: 0.72, green: 0.25, blue: 0.05)
        case .valkey: return Color(red: 0.76, green: 0.27, blue: 0.23)
        case .mailpit: return Color(red: 0.85, green: 0.48, blue: 0.16)
        }
    }

    private func serviceKindSymbol(_ kind: ProjectServiceKind) -> String {
        switch kind {
        case .mysql, .postgresql: return "cylinder.split.1x2"
        case .redis, .valkey: return "bolt.fill"
        case .mailpit: return "envelope.fill"
        }
    }

    private func serviceKindTitle(_ kind: ProjectServiceKind) -> String {
        switch kind {
        case .mysql: return "MySQL"
        case .postgresql: return "PostgreSQL"
        case .redis: return "Redis"
        case .valkey: return "Valkey"
        case .mailpit: return "Mailpit"
        }
    }
    private func isSharingRoute(_ route: RouteIntent) -> Bool {
        guard let status = model.cloudflareTunnelStatus, status.state == .running,
              status.projectPath == project.path else { return false }
        let scheme = route.route.tls == .local ? "https" : "http"
        return status.originURL == "\(scheme)://\(route.route.hostname)"
    }
    private func isConnectingRoute(_ route: RouteIntent) -> Bool {
        guard let status = model.cloudflareTunnelStatus, status.state == .starting,
              status.projectPath == project.path else { return false }
        let scheme = route.route.tls == .local ? "https" : "http"
        return status.originURL == "\(scheme)://\(route.route.hostname)"
    }
    private func canShareRoute(_ route: RouteIntent) -> Bool {
        guard project.availability == PathAvailability.available.rawValue,
              let siteURL = report?.usableSiteURL else { return false }
        return siteURL.host?.caseInsensitiveCompare(route.route.hostname) == .orderedSame
    }
    @ViewBuilder
    private func sharingRow(_ route: RouteIntent, showsDivider: Bool) -> some View {
        let sharing = isSharingRoute(route)
        let connecting = isConnectingRoute(route)
        let detail: String = {
            if sharing, let status = model.cloudflareTunnelStatus {
                var text = status.publicURL ?? "Shared"
                if !status.allowedEmails.isEmpty { text += " · Email restricted to \(status.allowedEmails.joined(separator: ", "))" }
                return text
            }
            if connecting { return "Connecting to Cloudflare…" }
            return "Not shared. Anyone with the link can open this site while sharing runs."
        }()
        SettingsRow("https://\(route.route.hostname)", detail: detail) {
            if sharing {
                Button("Copy Share URL") { model.copyCloudflareTunnelURL() }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                Button("Stop Sharing") { Task { await model.stopCloudflareTunnel() } }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                    .settingsDestructiveTint()
                    .disabled(model.cloudflareTunnelInFlight)
            } else if connecting {
                ProgressView().controlSize(.small)
                Button("Stop Sharing") { Task { await model.stopCloudflareTunnel() } }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                    .settingsDestructiveTint()
                    .disabled(model.cloudflareTunnelInFlight)
            } else {
                Button("Share with Cloudflare…") { shareRoute = route; sharingSheetPresented = true }
                    .buttonStyle(SettingsPrimaryButtonStyle(height: 24))
                    .disabled(!canShareRoute(route) || model.cloudflareTunnelInFlight || model.cloudflareTunnelStatus?.state == .running)
            }
        }
        .settingsTopDivider(shows: showsDivider)
    }
    private func projectMetric(_ title: String, _ value: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 11)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
        }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
    }
    private func projectFact(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline) { Text(label).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(width: 124, alignment: .leading); Text(value).font(.caption).textSelection(.enabled); Spacer(minLength: 0) }
    }
}

struct ColouredEnvironmentEditor: NSViewRepresentable {
    @Binding var text: String
    var example: String?
    var focused: Binding<Bool>?
    @Environment(\.colorScheme) private var colorScheme

    func makeCoordinator() -> Coordinator { Coordinator(parent: self) }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.delegate = context.coordinator
        textView.font = NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)
        textView.textContainerInset = NSSize(width: 2, height: 4)
        textView.isRichText = false
        textView.allowsUndo = true
        textView.string = text
        context.coordinator.applyColours(to: textView, example: example, dark: colorScheme == .dark)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        context.coordinator.parent = self
        if textView.string != text {
            let selection = textView.selectedRange()
            textView.string = text
            if selection.location <= (textView.string as NSString).length {
                textView.setSelectedRange(selection)
            }
        }
        context.coordinator.applyColours(to: textView, example: example, dark: colorScheme == .dark)
        if let focused, focused.wrappedValue, textView.window?.firstResponder !== textView {
            textView.window?.makeFirstResponder(textView)
        }
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: ColouredEnvironmentEditor

        init(parent: ColouredEnvironmentEditor) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            applyColours(to: textView, example: parent.example, dark: parent.colorScheme == .dark)
        }

        func textDidBeginEditing(_ notification: Notification) { parent.focused?.wrappedValue = true }

        func textDidEndEditing(_ notification: Notification) { parent.focused?.wrappedValue = false }

        func applyColours(to textView: NSTextView, example: String?, dark: Bool) {
            guard let storage = textView.textStorage else { return }
            let whole = NSRange(location: 0, length: storage.length)
            storage.removeAttribute(.foregroundColor, range: whole)
            storage.addAttribute(.foregroundColor, value: NSColor.labelColor, range: whole)
            guard let example else { return }
            let exampleLines = Set(example.components(separatedBy: "\n"))
            let changed = NSColor(red: dark ? 0.22 : 0.11, green: dark ? 0.85 : 0.60, blue: dark ? 0.47 : 0.30, alpha: 1)
            let comment = NSColor.secondaryLabelColor
            let full = textView.string as NSString
            var lineStart = 0
            while lineStart < full.length {
                let lineRange = full.lineRange(for: NSRange(location: lineStart, length: 0))
                let line = full.substring(with: lineRange).trimmingCharacters(in: .newlines)
                if line.hasPrefix("#") {
                    storage.addAttribute(.foregroundColor, value: comment, range: lineRange)
                } else if !line.isEmpty, !exampleLines.contains(line) {
                    storage.addAttribute(.foregroundColor, value: changed, range: lineRange)
                }
                lineStart = lineRange.location + lineRange.length
                if lineRange.length == 0 { break }
            }
            textView.typingAttributes = [.foregroundColor: NSColor.labelColor, .font: NSFont.monospacedSystemFont(ofSize: 11.5, weight: .regular)]
        }
    }
}

struct ProjectEnvironmentSection: View {
    let project: ProjectWire
    let model: AppModel
    let focusRequest: Int
    @State private var draft = ""
    @State private var confirmSave = false
    @FocusState private var editorFocused: Bool
    @Environment(\.colorScheme) private var colorScheme

    private var snapshot: ProjectEnvironmentFileSnapshot? { model.projectEnvironmentFile(for: project) }
    private var isDirty: Bool { snapshot != nil && draft != snapshot?.contents }
    private var diffRows: [(String, String)] {
        guard let example = snapshot?.exampleContents else { return [] }
        let exampleLines = example.components(separatedBy: "\n")
        let draftLines = draft.components(separatedBy: "\n")
        let difference = draftLines.difference(from: exampleLines)
        let removed = Set(difference.removals.compactMap { change -> Int? in
            guard case .remove(let offset, _, _) = change else { return nil }
            return offset
        })
        let inserted = Set(difference.insertions.compactMap { change -> Int? in
            guard case .insert(let offset, _, _) = change else { return nil }
            return offset
        })
        return exampleLines.enumerated().compactMap { index, line in removed.contains(index) ? ("−", line) : nil }
            + draftLines.enumerated().compactMap { index, line in inserted.contains(index) ? ("+", line) : nil }
    }

    var body: some View {
        SettingsGroup("Environment", footnote: "Comments, blank lines, and key order are kept as text. Review the comparison before saving. Environment values may include secrets.") {
            VStack(alignment: .leading, spacing: 10) {
                if model.projectEnvironmentFileInFlight.contains(project.path) && snapshot == nil {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Loading .env…").font(.caption).foregroundStyle(.secondary)
                    }
                } else if let error = model.projectEnvironmentFileErrors[project.path], snapshot == nil {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                    reloadButton
                } else if snapshot == nil {
                    Text("No .env file could be loaded for this project yet.")
                        .font(.caption).foregroundStyle(.secondary)
                    reloadButton
                } else {
                    HStack(alignment: .top, spacing: 12) {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(".env").font(.system(size: 12, weight: .semibold)).padding(.leading, 12)
                            ColouredEnvironmentEditor(text: $draft, example: snapshot?.exampleContents, focused: Binding(get: { editorFocused }, set: { editorFocused = $0 }))
                                .padding(6)
                                .frame(height: 190)
                                .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
                                .disabled(model.projectEnvironmentFileInFlight.contains(project.path))
                                .accessibilityLabel("Project environment file contents")
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Difference from .env.example").font(.system(size: 12, weight: .semibold)).padding(.leading, 12)
                            Group {
                                if snapshot?.exampleContents == nil {
                                    Text("Add an example file to compare project settings.")
                                        .font(.caption).foregroundStyle(.secondary).padding(10)
                                } else if diffRows.isEmpty {
                                    Text("The project .env matches .env.example.")
                                        .font(.caption).foregroundStyle(.secondary).padding(10)
                                } else {
                                    ScrollView {
                                        VStack(alignment: .leading, spacing: 3) {
                                            ForEach(Array(diffRows.enumerated()), id: \.offset) { _, row in
                                                Text("\(row.0) \(row.1)")
                                                    .font(.system(size: 11.5, design: .monospaced))
                                                    .foregroundStyle(row.0 == "+" ? Color.green : Color.red)
                                                    .strikethrough(row.0 == "−")
                                                    .textSelection(.enabled)
                                                    .frame(maxWidth: .infinity, alignment: .leading)
                                            }
                                        }
                                        .padding(10)
                                    }
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .frame(height: 190)
                            .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
                        }
                    }
                    if let error = model.projectEnvironmentFileErrors[project.path] {
                        Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red).textSelection(.enabled)
                    }
                    HStack(spacing: 8) {
                        Spacer()
                        Button("Done") { if let snapshot { draft = snapshot.contents } }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                            .disabled(snapshot == nil || model.projectEnvironmentFileInFlight.contains(project.path))
                        Button("Save Changes…") { confirmSave = true }
                            .buttonStyle(SettingsPrimaryButtonStyle(height: 24))
                            .disabled(snapshot == nil || !isDirty || model.projectEnvironmentFileInFlight.contains(project.path))
                    }
                }
            }
        }
        .task(id: project.path) { await reload() }
        .onChange(of: focusRequest) { _, value in if value > 0 { editorFocused = true } }
        .confirmationDialog("Save project .env changes?", isPresented: $confirmSave, titleVisibility: .visible) {
            Button("Save .env") {
                guard let snapshot else { return }
                let submitted = draft
                Task {
                    if await model.saveProjectEnvironmentFile(project, contents: submitted, expectedRevision: snapshot.revision),
                       let updated = model.projectEnvironmentFile(for: project) {
                        if draft == submitted { draft = updated.contents }
                    }
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Vaelen will replace only this project's .env after checking that it has not changed since it was loaded.")
        }
    }

    private var reloadButton: some View {
        Button("Reload", systemImage: "arrow.clockwise") { Task { await reload() } }
            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
            .disabled(model.projectEnvironmentFileInFlight.contains(project.path))
    }

    private func reload() async {
        if await model.loadProjectEnvironmentFile(project), let snapshot {
            draft = snapshot.contents
        }
    }
}

struct ProjectEnvironmentFileEditorSheet: View {
    let project: ProjectWire
    let model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var draft = ""
    @State private var confirmSave = false

    private var snapshot: ProjectEnvironmentFileSnapshot? { model.projectEnvironmentFile(for: project) }
    private var isDirty: Bool { draft != snapshot?.contents }
    private var diffRows: [(String, String)] {
        guard let example = snapshot?.exampleContents else { return [] }
        let exampleLines = example.components(separatedBy: "\n")
        let draftLines = draft.components(separatedBy: "\n")
        let difference = draftLines.difference(from: exampleLines)
        let removed = Set(difference.removals.compactMap { change -> Int? in
            guard case .remove(let offset, _, _) = change else { return nil }
            return offset
        })
        let inserted = Set(difference.insertions.compactMap { change -> Int? in
            guard case .insert(let offset, _, _) = change else { return nil }
            return offset
        })
        return exampleLines.enumerated().compactMap { index, line in removed.contains(index) ? ("−", line) : nil }
            + draftLines.enumerated().compactMap { index, line in inserted.contains(index) ? ("+", line) : nil }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Project .env").font(.system(size: 15, weight: .semibold))
                    Text(project.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer()
                Button("Reload", systemImage: "arrow.clockwise") { Task { await reload() } }
                    .disabled(model.projectEnvironmentFileInFlight.contains(project.path))
            }
            Text("Comments, blank lines, and key order are kept as text. Review the comparison before saving. Environment values may include secrets.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.projectEnvironmentFileInFlight.contains(project.path) && snapshot == nil {
                ProgressView("Loading .env…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let error = model.projectEnvironmentFileErrors[project.path], snapshot == nil {
                ContentUnavailableView("Could Not Load .env", systemImage: "doc.text.magnifyingglass", description: Text(error))
            } else if snapshot == nil {
                ContentUnavailableView("Project .env Unavailable", systemImage: "doc.text.magnifyingglass", description: Text("Reload to inspect the linked project's existing .env file."))
            } else {
                HStack(alignment: .top, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(".env").font(.system(size: 12, weight: .semibold))
                        ColouredEnvironmentEditor(text: $draft, example: snapshot?.exampleContents)
                            .frame(minHeight: 190).border(Color.secondary.opacity(0.25))
                            .disabled(model.projectEnvironmentFileInFlight.contains(project.path))
                            .accessibilityLabel("Project environment file contents")
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Difference from .env.example").font(.system(size: 12, weight: .semibold))
                        if snapshot?.exampleContents == nil {
                            ContentUnavailableView("No .env.example", systemImage: "doc.text", description: Text("Add an example file to compare project settings."))
                        } else if diffRows.isEmpty {
                            ContentUnavailableView("Files Match", systemImage: "checkmark.circle", description: Text("The project .env matches .env.example."))
                        } else {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 3) {
                                    ForEach(Array(diffRows.enumerated()), id: \.offset) { _, row in
                                        Text("\(row.0) \(row.1)")
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(row.0 == "+" ? Color.green : Color.red)
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                }.padding(8)
                            }.border(Color.secondary.opacity(0.25))
                        }
                    }
                    .frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
                }
                if let error = model.projectEnvironmentFileErrors[project.path] {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red).textSelection(.enabled)
                }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Save Changes…", systemImage: "square.and.arrow.down") { confirmSave = true }
                    .buttonStyle(SettingsPrimaryButtonStyle(height: 28))
                    .disabled(snapshot == nil || !isDirty || model.projectEnvironmentFileInFlight.contains(project.path))
            }
        }
        .padding(20)
        .task(id: project.path) { await reload() }
        .confirmationDialog("Save project .env changes?", isPresented: $confirmSave, titleVisibility: .visible) {
            Button("Save .env") {
                guard let snapshot else { return }
                let submitted = draft
                Task {
                    if await model.saveProjectEnvironmentFile(project, contents: submitted, expectedRevision: snapshot.revision),
                       let updated = model.projectEnvironmentFile(for: project) {
                        if draft == submitted { draft = updated.contents }
                    }
                }
            }
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Vaelen will replace only this project's .env after checking that it has not changed since it was loaded.")
        }
    }

    private func reload() async {
        if await model.loadProjectEnvironmentFile(project), let snapshot {
            draft = snapshot.contents
        }
    }
}

struct ProjectNodeMenu: View {
    let project: ProjectWire
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    private var selection: ProjectNodeSelection? {
        guard let snapshot = model.nodeSnapshot else { return nil }
        if let id = project.id { return snapshot.selections.first { $0.projectID.rawValue == id } }
        return snapshot.selections.first { $0.path == project.path }
    }

    var body: some View {
        Menu {
            Button("Use invocation PATH", systemImage: "arrow.triangle.branch") {
                Task { await model.setProjectNode(project, version: nil) }
            }
            Divider()
            ForEach(model.nodeSnapshot?.releases ?? NodeRelease.reviewed, id: \.version.description) { release in
                let installed = model.nodeSnapshot?.installedPackages.contains { $0.version == release.version } ?? false
                let version = release.version.description
                Button(installed ? "Node \(version) · Select" : "Node \(version) · Install and Select",
                       systemImage: installed ? "checkmark.circle" : "arrow.down.circle") {
                    Task { await model.setProjectNode(project, version: release.version) }
                }
            }
        } label: {
            Text(nodeTitle)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(selection?.pinnedVersion != nil && selection?.runtimeAvailable == false ? Color.orange : Color.secondary)
                .padding(.horizontal, 7).frame(height: 20)
                .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .tint(.secondary)
        .accessibilityLabel("Node runtime for \(project.name)")
        .accessibilityValue(Text("\(nodeTitle). \(nodeDetail)"))
        .disabled(model.relationshipMutationInFlight || model.nodeSnapshot == nil)
    }

    private var nodeTitle: String {
        guard let selection else { return "Node state unavailable" }
        guard let pinned = selection.pinnedVersion else { return "Inherits invocation PATH" }
        return "Node \(pinned)"
    }

    private var nodeDetail: String {
        guard let selection else { return model.nodeError == nil ? "Checking with Core" : "Unavailable" }
        guard let pinned = selection.pinnedVersion else { return "No project pin" }
        guard selection.runtimeAvailable else { return "Pinned runtime unavailable" }
        return "Project pin · \(pinned)"
    }
}

private struct AdoptionReviewPage: View {
    let project: ProjectWire
    let report: ProjectEnvironmentReport
    let model: AppModel

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .center, spacing: 10) {
                SettingsSiteTile(letter: settingsFrameworkInitial(project.detectedFramework), color: settingsFrameworkColor(project.detectedFramework), size: 36)
                VStack(alignment: .leading, spacing: 3) {
                    Text("Adopt existing project").font(.system(size: 15, weight: .semibold))
                    Text("Review the plan below, then Vaelen writes vaelen.yml into \(displayPath(project.path)) and claims the bindings.")
                        .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                Spacer(minLength: 0)
            }
            SettingsBanner(tone: .neutral, symbol: "lock", title: "Secrets stay out", detail: "Secrets are never displayed or imported. Environment facts never select an instance.")
            ProjectAdoptionControls(project: project, report: report, model: model)
        }
        .task {
            if model.projectAdoptionReview(for: project).preview == nil {
                await model.reviewProjectAdoption(project)
            }
        }
    }
}

private struct ProjectAdoptionControls: View {
    let project: ProjectWire
    let report: ProjectEnvironmentReport
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var php = ""
    @State private var node = ""
    @State private var routeID: String?
    @State private var existingRouteRoot = ""
    @State private var existingTLSConfirmed = false
    @State private var noWeb = false
    @State private var createRoute = false
    @State private var host = ""
    @State private var root = ""
    @State private var secure: Bool?
    @State private var confirmedRoute = false
    @State private var bindings: [ProjectServiceBinding] = []
    @State private var kind: ProjectServiceKind?
    @State private var alias = ""
    @State private var instanceName: String?
    @State private var confirmApply = false
    private var state: AppModel.ProjectAdoptionReview { model.projectAdoptionReview(for: project) }
    private var preview: ProjectAdoptionPreview? { state.preview?.preview }
    private var blocked: Bool {
        guard let p = preview, state.inventory != nil else { return true }
        return p.manifestState != .absent || p.herdYMLPresent || p.hasRouteOwnershipConflicts ||
            p.php.state == .conflict || p.node.state == .conflict || p.discoveryIssues?.isEmpty != true
    }
    private var ready: Bool {
        guard !state.confirmationConsumed, let p = preview, state.inventory != nil, !blocked, serviceAliasError == nil else { return false }
        let webChoices = (noWeb ? 1 : 0) + (createRoute ? 1 : 0) + (routeID == nil ? 0 : 1)
        return (p.php.state == .notDetected || validPHP) &&
            (p.node.state == .notDetected || validNode) &&
            webChoices == 1 &&
            (createRoute ? (p.liveRoutesAvailable && validNewRoute) : (noWeb || (p.liveRoutesAvailable && selectedRouteWeb != nil && existingTLSConfirmed)))
    }
    private var validNewRoute: Bool {
        guard let secure, !root.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        return (try? ProjectWebRequirement(host: host, documentRoot: root, secure: secure, createRoute: true)) != nil && confirmedRoute
    }
    private var selectedRouteWeb: ProjectWebRequirement? {
        guard let p = preview, let routeID,
              let route = p.routes.first(where: { $0.id.rawValue.uuidString == routeID }),
              route.targetKind != .http else { return nil }
        guard let routeRoot = route.documentRoot ?? (existingRouteRoot.isEmpty ? nil : existingRouteRoot) else { return nil }
        let relativeRoot: String
        if routeRoot.hasPrefix("/") {
            let projectRoot = URL(fileURLWithPath: p.identity.path, isDirectory: true).standardizedFileURL.path
            let absoluteRoot = URL(fileURLWithPath: routeRoot, isDirectory: true).standardizedFileURL.path
            guard absoluteRoot == projectRoot || absoluteRoot.hasPrefix(projectRoot.hasSuffix("/") ? projectRoot : projectRoot + "/") else { return nil }
            relativeRoot = absoluteRoot == projectRoot ? "." : String(absoluteRoot.dropFirst(projectRoot.count + (projectRoot.hasSuffix("/") ? 0 : 1)))
        } else { relativeRoot = routeRoot }
        return try? ProjectWebRequirement(host: route.hostname, documentRoot: relativeRoot, secure: route.tls != .disabled)
    }
    private var validPHP: Bool { (try? PHPRequirement(value: php)) != nil }
    private var validNode: Bool { (try? NodeRequirement(value: node)) != nil }
    private var routeIDs: [RouteID] {
        guard let p = preview, !createRoute, !noWeb, let routeID else { return [] }
        return p.routes.filter { $0.id.rawValue.uuidString == routeID }.map(\.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 17) {
            HStack(alignment: .center, spacing: 10) {
                Spacer(minLength: 12)
                Button("Review adoption", systemImage: "arrow.clockwise") { Task { await model.reviewProjectAdoption(project) } }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                    .disabled(model.relationshipMutationInFlight || state.isLoading || !coreAvailable)
            }
            if state.isLoading { ProgressView("Preparing your site…").controlSize(.small) }
            if !coreAvailable && !model.isSettingsFixture {
                Label("Core is unavailable. Adoption review is disabled until project state can be checked.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let error = state.error { Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
            if let p = preview {
                requirement("PHP", p.php, selection: $php)
                requirement("Node", p.node, selection: $node)
                SettingsGroup("Site route — choose exactly one", footnote: "Route and TLS are written to vaelen.yml exactly as reviewed.") {
                    routeChoice(p)
                }
                VStack(alignment: .leading, spacing: 3) {
                    endpoint("Database", p.database)
                    endpoint("Mail", p.mail)
                    if let cache = p.cache { endpoint("Cache", cache) }
                }
                if let inventory = state.inventory {
                    eligibleInstances(inventory)
                    bindingsEditor(inventory)
                } else {
                    Label("Service inventory is unavailable. Apply is disabled until Core can provide it.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                }
                if p.herdYMLPresent { Label("herd.yml is unsupported and requires manual review.", systemImage: "hand.raised.fill").font(.caption).foregroundStyle(.orange) }
                if p.hasRouteOwnershipConflicts { Label("Route ownership conflicts block adoption.", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                if let issues = p.discoveryIssues {
                    ForEach(issues, id: \.self) { Label($0, systemImage: "exclamationmark.triangle").font(.caption2).foregroundStyle(.orange) }
                } else {
                    Label("Core did not provide typed discovery completeness. Apply is disabled.", systemImage: "hand.raised.fill").font(.caption).foregroundStyle(.orange)
                }
                ForEach(p.unresolvedDecisions, id: \.self) { Text($0).font(.caption2).foregroundStyle(.secondary) }
                fact("Core safety boundary", p.safetyBoundary)
                if blocked { Label("Unsupported or incomplete preview. Apply is disabled.", systemImage: "hand.raised.fill").font(.caption).foregroundStyle(.orange) }
                if let result = state.result {
                    Label("Created vaelen.yml with \(result.claimedServices.count) claims. Run up later to apply reviewed route intent.", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                }
                SettingsGroup("Review", footnote: "Apply writes the file and claims the bindings above. Nothing is linked until you apply.") {
                    SettingsRow("Plan summary", detail: planSummary) {
                        Button("Review and apply…") { confirmApply = true }
                            .buttonStyle(SettingsPrimaryButtonStyle(height: 24))
                            .disabled(!ready || model.relationshipMutationInFlight || state.isApplying)
                            .confirmationDialog("Apply this project adoption?", isPresented: $confirmApply, titleVisibility: .visible) {
                                Button("Apply Reviewed Adoption") { Task { await apply() } }.disabled(!ready || model.relationshipMutationInFlight)
                                Button("Cancel", role: .cancel) { }
                            } message: {
                                Text("Core creates only V2 vaelen.yml and exact service claims. It does not write .env, change route ownership, start or stop services, or import credentials. Run up later to apply route intent.")
                            }
                    }
                }
                if state.confirmationConsumed {
                    Label("Apply was attempted or a fresh review is loading. Review adoption again before applying.", systemImage: "arrow.clockwise")
                        .font(.caption2).foregroundStyle(.secondary)
                }
            }
        }
        .onAppear { preselectFixtureRoute() }
    }

    private func preselectFixtureRoute() {
        guard model.isSettingsFixture, routeID == nil, !noWeb, !createRoute,
              let route = preview?.routes.first(where: { $0.targetKind != .http }) else { return }
        routeID = route.id.rawValue.uuidString
        existingTLSConfirmed = true
    }

    private func requirement(_ title: String, _ req: ProjectAdoptionRequirement, selection: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("\(title) · \(req.state.rawValue)").font(.caption.weight(.semibold))
            ForEach(req.sources, id: \.source) { Text("\($0.source): \($0.rawValue)").font(.caption2).foregroundStyle(.secondary) }
            if req.state == .readyForReview || req.state == .needsChoice {
                TextField("Explicit \(title) selector", text: selection)
                if let candidate = req.exactSelectorCandidate { Text("Exact candidate: \(candidate). Select explicitly if appropriate.").font(.caption2).foregroundStyle(.secondary) }
            }
            if req.state == .conflict { Text("Conflicting evidence blocks apply.").font(.caption2).foregroundStyle(.orange) }
        }
    }
    private var coreAvailable: Bool {
        if case .running = model.state { return true }
        return false
    }

    private func endpoint(_ name: String, _ e: ProjectAdoptionEndpoint) -> some View {
        fact(name, "connection \(e.connection ?? "unknown") · \(e.host ?? "host unknown"):\(e.port ?? "port unknown") · secret \(e.secretAvailability.rawValue)")
    }
    private var selectedRouteSummary: String {
        guard let p = preview, let routeID, let route = p.routes.first(where: { $0.id.rawValue.uuidString == routeID }) else { return "unavailable" }
        return "\(route.hostname) → \(route.documentRoot ?? existingRouteRoot) · TLS \(route.tls.rawValue)"
    }
    private var bindingSummary: String {
        bindings.isEmpty ? "none" : bindings.map { "\(serviceKindLabel($0.kind)) \($0.alias.value) → \($0.instance.value) (\($0.version ?? "unversioned"))" }.joined(separator: "; ")
    }
    private func fact(_ label: String, _ value: String) -> some View { Text("\(label) · \(value)").font(.caption2).textSelection(.enabled) }
    private func serviceKindLabel(_ kind: ProjectServiceKind) -> String {
        kind == .valkey ? "Redis (Valkey)" : kind.rawValue.capitalized
    }

    @ViewBuilder private func routeChoice(_ p: ProjectAdoptionPreview) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            radioRow(selected: !noWeb && !createRoute, title: "Use an existing route", detail: p.liveRoutesAvailable ? "Choose one observed route below." : (p.liveRoutesUnavailableReason ?? "Live route observation unavailable.")) {
                noWeb = false
                createRoute = false
            }
            if !noWeb && !createRoute, p.liveRoutesAvailable {
                ForEach(p.routes, id: \.id) { r in
                    radioRow(selected: routeID == r.id.rawValue.uuidString, title: "\(r.tls == .disabled ? "http" : "https")://\(r.hostname) — \(r.tls == .disabled ? "plain HTTP" : "local TLS")", detail: "Document root \(r.documentRoot ?? "not recorded") · TLS \(r.tls.rawValue)", disabled: r.targetKind == .http) {
                        routeID = r.id.rawValue.uuidString
                        existingTLSConfirmed = false
                        existingRouteRoot = ""
                    }
                    .padding(.leading, 25)
                    if r.targetKind == .http {
                        Label("HTTP routes cannot be adopted because the project declaration cannot represent their target.", systemImage: "hand.raised.fill")
                            .font(.caption2).foregroundStyle(.orange)
                            .padding(.leading, 37)
                    }
                }
                if let routeID, let route = p.routes.first(where: { $0.id.rawValue.uuidString == routeID }), route.documentRoot == nil {
                    TextField("Explicit in-project relative document root", text: $existingRouteRoot)
                        .padding(.leading, 25)
                }
                if let routeID, let route = p.routes.first(where: { $0.id.rawValue.uuidString == routeID }) {
                    Toggle("Confirm reviewed TLS mode: \(route.tls.rawValue)", isOn: $existingTLSConfirmed)
                        .font(.caption)
                        .padding(.leading, 25)
                }
            }
            radioRow(selected: createRoute, title: "Declare a new route", detail: "Write a new route declaration for a later start.") {
                createRoute = true
                noWeb = false
            }
            if createRoute {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Hostname", text: $host)
                    TextField("In-project relative document root", text: $root)
                    if root.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("Enter a document root explicitly. Use . for the project root.")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    SettingsPopup(value: Binding(get: { secure.map(String.init) ?? "" }, set: { secure = $0.isEmpty ? nil : $0 == "true" }), options: ["", "true", "false"]) { value in
                        Text(value == "true" ? "Secure" : value == "false" ? "Insecure" : "Choose TLS")
                    }
                    .accessibilityLabel("TLS mode")
                    Toggle("Confirm creating the route declaration", isOn: $confirmedRoute)
                        .font(.caption)
                }
                .padding(.leading, 25)
            }
            radioRow(selected: noWeb, title: "No web route", detail: "Record no site route for this project.") {
                noWeb = true
                createRoute = false
            }
        }
    }

    private func radioRow(selected: Bool, title: String, detail: String, disabled: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 9) {
                ZStack {
                    Circle()
                        .stroke(selected ? settingsAccentTint(for: colorScheme) : Color.secondary.opacity(0.55), lineWidth: 1.2)
                        .frame(width: 16, height: 16)
                    if selected {
                        Circle().fill(settingsAccentTint(for: colorScheme)).frame(width: 8, height: 8)
                    }
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.system(size: 13)).foregroundStyle(disabled ? Color.secondary : Color.primary)
                    Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 7)
            .padding(.horizontal, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private var planSummary: String {
        let web = noWeb ? "no web route" : createRoute ? "new \(host) → \(root), TLS \(secure.map(String.init) ?? "unset")" : "route \(selectedRouteSummary)"
        return "PHP \(php.isEmpty ? "absent" : php) · Node \(node.isEmpty ? "absent" : node) · \(web) · services \(bindingSummary) · writes vaelen.yml to \(displayPath(project.path))"
    }

    @ViewBuilder private func eligibleInstances(_ inventory: ServiceInstanceInventoryResult) -> some View {
        let eligibleEntries = inventory.entries.filter { $0.eligibleForProjectBinding == true }
        SettingsGroup("Eligible instances") {
            if eligibleEntries.isEmpty {
                SettingsRow("No eligible instances", detail: "No local service instance can be bound to this project yet.") { }
            } else {
                ForEach(Array(eligibleEntries.enumerated()), id: \.element.identity) { index, e in
                    SettingsRow(eligibleTitle(e), detail: eligibleDetail(e), leading: AnyView(kindTile(e.instance.kind))) {
                        Text("Eligible")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(Color.green)
                            .padding(.horizontal, 7).frame(height: 20)
                            .background(Color.green.opacity(0.14), in: Capsule())
                    }
                    .settingsTopDivider(shows: index > 0)
                }
            }
        }
    }

    @ViewBuilder private func bindingsEditor(_ inventory: ServiceInstanceInventoryResult) -> some View {
        let eligibleEntries = inventory.entries.filter { $0.eligibleForProjectBinding == true }
        let eligibleKinds = Set(eligibleEntries.map(\.instance.kind)).sorted { $0.rawValue < $1.rawValue }
        SettingsGroup("Service bindings") {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("Kind").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Text("Instance").font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
                    Text("Alias").font(.caption).foregroundStyle(.secondary).frame(width: 110, alignment: .leading)
                    Spacer().frame(width: 76)
                }
                HStack(spacing: 8) {
                    SettingsPopup(value: $kind, options: [nil] + eligibleKinds.map { Optional($0) }) { selected in
                        Text(selected.map(serviceKindLabel) ?? "Kind")
                    }
                    .accessibilityLabel("Kind")
                    .onChange(of: kind) { _, selectedKind in
                        instanceName = eligibleEntries.first(where: { $0.instance.kind == selectedKind })?.instance.name.value
                    }
                    SettingsPopup(value: $instanceName, options: [nil] + eligibleEntries.filter { $0.instance.kind == kind }.map { Optional($0.instance.name.value) }) { name in
                        Text(name ?? "Instance")
                    }
                    .accessibilityLabel("Instance")
                    TextField("Explicit alias", text: $alias)
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 8)
                        .frame(width: 110, height: 24)
                        .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    Button("Add binding") { addBinding(inventory) }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                        .disabled(kind == nil || instanceName == nil || alias.isEmpty || serviceAliasError != nil)
                }
                if let serviceAliasError { Text(serviceAliasError).font(.caption2).foregroundStyle(.orange) }
                ForEach(bindings, id: \.alias.value) { binding in
                    HStack(spacing: 8) {
                        Text("\(serviceKindLabel(binding.kind)) · \(binding.instance.value) → \(binding.alias.value)")
                            .font(.caption).textSelection(.enabled)
                        Spacer(minLength: 12)
                        Button { bindings.removeAll { $0.alias.value == binding.alias.value } } label: {
                            Image(systemName: "minus.circle").font(.system(size: 13))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(binding.alias.value) binding")
                    }
                }
            }
        }
    }

    private func eligibleTitle(_ entry: ServiceInstanceInventoryEntryWire) -> String {
        let kindTitle: String
        switch entry.instance.kind {
        case .mysql: kindTitle = "MySQL"
        case .postgresql: kindTitle = "PostgreSQL"
        case .redis: kindTitle = "Redis"
        case .valkey: kindTitle = "Valkey"
        case .mailpit: kindTitle = "Mailpit"
        }
        let version = entry.instance.packageIdentifier.split(separator: "-").last.map(String.init) ?? entry.instance.packageIdentifier
        return "\(kindTitle) \(version)"
    }

    private func eligibleDetail(_ entry: ServiceInstanceInventoryEntryWire) -> String {
        var detail = "\(entry.instance.name.value) · \(entry.instance.endpoint.displayEndpoints.joined(separator: ", "))"
        if !entry.owners.isEmpty { detail += " · owners \(owners(entry.owners))" }
        return detail
    }

    private func kindTile(_ kind: ProjectServiceKind) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(kindColor(kind)).frame(width: 28, height: 28)
            Image(systemName: kindSymbol(kind)).font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
        }
    }

    private func kindColor(_ kind: ProjectServiceKind) -> Color {
        switch kind {
        case .mysql: return Color(red: 0.18, green: 0.43, blue: 0.62)
        case .postgresql: return Color(red: 0.24, green: 0.42, blue: 0.60)
        case .redis: return Color(red: 0.72, green: 0.25, blue: 0.05)
        case .valkey: return Color(red: 0.76, green: 0.27, blue: 0.23)
        case .mailpit: return Color(red: 0.85, green: 0.48, blue: 0.16)
        }
    }

    private func kindSymbol(_ kind: ProjectServiceKind) -> String {
        switch kind {
        case .mysql, .postgresql: return "cylinder.split.1x2"
        case .redis, .valkey: return "bolt.fill"
        case .mailpit: return "envelope.fill"
        }
    }

    private func addBinding(_ inventory: ServiceInstanceInventoryResult) {
        guard let kind, let instanceName,
              let name = inventory.entries.first(where: { $0.instance.kind == kind && $0.instance.name.value == instanceName })?.instance.name,
              let package = inventory.entries.first(where: { $0.instance.kind == kind && $0.instance.name.value == instanceName })?.instance.packageIdentifier,
              let binding = try? ProjectServiceBinding(alias: ProjectBindingAlias(alias), kind: kind, instance: name, version: package) else { return }
        bindings.append(binding)
        alias = ""
        self.instanceName = nil
    }

    private var serviceAliasError: String? {
        guard !alias.isEmpty else { return nil }
        guard (try? ProjectBindingAlias(alias)) != nil else { return "Use a lowercase alias with letters, digits, or hyphens." }
        return bindings.contains(where: { $0.alias.value == alias }) ? "This alias is already selected. Choose a unique alias." : nil
    }

    private func owners(_ claims: [ServiceInstanceClaimWire]) -> String {
        guard !claims.isEmpty else { return "none" }
        return claims.map { claim in
            switch claim {
            case .manual: return "manual"
            case .project(let id, let alias, let version):
                return "project \(id.rawValue.uuidString) alias \(alias.value)\(version.map { " v\($0)" } ?? "")"
            }
        }.joined(separator: "; ")
    }

    private func apply() async {
        guard let p = preview else { return }
        let web: ProjectWebRequirement?
        if createRoute {
            guard let secure else { return }
            web = try? ProjectWebRequirement(host: host, documentRoot: root, secure: secure, createRoute: true)
        } else if noWeb { web = nil }
        else { web = selectedRouteWeb }
        guard noWeb || web != nil else { return }
        let spec = try? ProjectEnvironmentSpec(version: 2,
            php: p.php.state == .notDetected ? nil : (try? PHPRequirement(value: php)),
            node: p.node.state == .notDetected ? nil : (try? NodeRequirement(value: node)),
            web: web, services: bindings)
        guard let spec else { return }
        await model.applyProjectAdoption(project, spec: spec, routeIDs: routeIDs, createRoute: createRoute, webChoiceConfirmed: true)
    }
}

struct ProjectPHPMenu: View {
    let project: ProjectWire
    let report: ProjectEnvironmentReport?
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Menu {
            Button("Use Default · PHP \(report?.observed.php.defaultVersion ?? "none")") {
                Task { await model.setProjectPHP(project, version: nil, useDefault: true) }
            }
            if let installed = model.phpCatalog?.installedVersions.map(\.version) {
                ForEach(installed, id: \.self) { version in
                    if version != report?.observed.php.defaultVersion {
                        Button("PHP \(version) · Project Override") { Task { await model.setProjectPHP(project, version: version) } }
                    }
                }
            }
        } label: {
            Text(report?.observed.php.resolvedVersion.map { "PHP \($0)" } ?? "PHP unavailable")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, 7).frame(height: 20)
                .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .tint(.secondary)
        .accessibilityLabel("PHP runtime for \(project.name)")
        .disabled(model.relationshipMutationInFlight || report == nil)
    }

    private var projectPHPMode: String {
        guard let report else { return "Unavailable" }
        if report.observed.php.resolvedVersion == nil { return "Unavailable" }
        return report.observed.php.overrideVersion == nil ? "Uses Default" : "Project Override"
    }
}

private func discoveredCount(in folder: ParkedPathWire, from projects: [ProjectWire] = []) -> Int {
    projects.filter { project in
        project.registration == "discovered" && (project.path == folder.path || project.path.hasPrefix(folder.path + "/"))
    }.count
}

func folderDetail(_ folder: ParkedPathWire, discoveredCount: Int) -> String {
    let projects = "\(discoveredCount) discovered project\(discoveredCount == 1 ? "" : "s")"
    return folder.availability == PathAvailability.available.rawValue ? projects : "\(projects) · \(folder.availability)"
}

@MainActor
func chooseDirectory(title: String, prompt: String) -> String? {
    let panel = NSOpenPanel()
    panel.title = title
    panel.prompt = prompt
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.canCreateDirectories = false
    return panel.runModal() == .OK ? panel.url?.path : nil
}

func displayPath(_ path: String) -> String {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return path == home ? "~" : path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
}
