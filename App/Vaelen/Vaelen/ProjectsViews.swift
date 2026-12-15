import SwiftUI
import AppKit
import VaelenIPC
import VaelenCore

struct ProjectsView: View {
    let projects: [ProjectWire]
    let reports: [ProjectEnvironmentReport]
    let model: AppModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedProjectPaths = Set<String>()

    var body: some View {
        if projects.isEmpty {
            VStack(spacing: VaelenUI.spacing12) {
                VaelenEmptyState(title: "No Projects", systemImage: "folder", message: "Link a project folder to see its site and services here.")
                Button("Link Project…", systemImage: "link") {
                    guard !model.relationshipMutationInFlight,
                          let path = chooseDirectory(title: "Choose a Project to Link", prompt: "Link Project") else { return }
                    Task { await model.linkProject(at: path) }
                }
                .buttonStyle(SettingsPrimaryButtonStyle(height: 28))
                .disabled(model.relationshipMutationInFlight)
                if let operation = model.relationshipOperation {
                    HStack(spacing: 7) {
                        ProgressView().controlSize(.small)
                        Text(operation).font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let error = model.relationshipError {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.center)
                }
            }
            .frame(minHeight: 180)
            .frame(maxWidth: .infinity)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(ProjectFrameworkGroup.allCases, id: \.self) { group in
                        let groupedProjects = projects.filter { ProjectFrameworkGroup(project: $0) == group }
                        if !groupedProjects.isEmpty {
                            let firstGroup = ProjectFrameworkGroup.allCases.first {
                                candidate in projects.contains { ProjectFrameworkGroup(project: $0) == candidate }
                            }
                            VStack(alignment: .leading, spacing: 0) {
                                PopoverSectionHeading(title: group.title)
                                    .padding(.horizontal, 9)
                                    .padding(.top, group == firstGroup ? 14 : 20)
                                    .padding(.bottom, 3)
                                ForEach(Array(groupedProjects.enumerated()), id: \.element.path) { index, project in
                                    let report = reports.first { $0.identity.path == project.path }
                                    let routes = routesForProject(project, report: report, configured: model.configuredRoutes)
                                    ProjectCard(
                                        project: project,
                                        report: report,
                                        reportError: model.projectReportErrors[project.path],
                                        routes: routes,
                                        model: model,
                                        isExpanded: expandedProjectPaths.contains(project.path),
                                        toggleExpansion: { toggleExpansion(for: project) }
                                    )
                                    Divider()
                                        .opacity(0.3)
                                        .padding(.horizontal, 9)
                                }
                            }
                        }
                    }
                }
            }
            .frame(maxHeight: .infinity)
            .task(id: projects.map(\.path).joined(separator: "\u{0}")) {
                await model.refreshProjectDevProcesses(projects, includeStopped: true)
                while !Task.isCancelled {
                    if model.hasActiveProjectDevProcesses(in: projects) {
                        await model.refreshProjectDevProcesses(projects)
                    }
                    if model.cloudflareTunnelStatus?.state == .running || model.cloudflareTunnelStatus?.state == .starting {
                        await model.refreshCloudflareTunnelStatus()
                    }
                    try? await Task.sleep(for: .seconds(1))
                }
            }
        }
    }

    private func toggleExpansion(for project: ProjectWire) {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
            if expandedProjectPaths.contains(project.path) {
                expandedProjectPaths.remove(project.path)
            } else {
                expandedProjectPaths.insert(project.path)
            }
        }
    }
}

struct PopoverSitesView: View {
    let projects: [ProjectWire]
    let reports: [ProjectEnvironmentReport]
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @State private var focusedProjectPath: String?
    @State private var hoveredProjectPath: String?

    private var orderedProjects: [ProjectWire] {
        ProjectWire.sortedByRecency(projects, lastOpened: model.siteLastOpened)
    }

    private var focusedProject: ProjectWire? {
        orderedProjects.first(where: { $0.path == focusedProjectPath })
            ?? orderedProjects.first(where: { report(for: $0)?.usableSiteURL != nil }) ?? orderedProjects.first
    }

    var body: some View {
        if let focusedProject {
            VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
                focusCard(focusedProject)
                if projects.count > 1 {
                    VStack(alignment: .leading, spacing: VaelenUI.spacing6) {
                        Text("Recent")
                            .font(VaelenUI.sectionTitle)
                            .foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme))
                            .padding(.horizontal, VaelenUI.spacing12)
                        ScrollView(.vertical) {
                            VStack(spacing: 0) {
                                ForEach(orderedProjects.filter { $0.path != focusedProject.path }, id: \.path) { project in
                                    recentRow(project)
                                    if project.path != orderedProjects.filter({ $0.path != focusedProject.path }).last?.path {
                                        Rectangle()
                                            .fill(VaelenUI.separator(for: colorScheme))
                                            .frame(height: 0.5)
                                            .padding(.leading, 44)
                                    }
                                }
                            }
                        }
                        .frame(maxHeight: 9 * 48 + 8 * 0.5)
                        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
                        .clipShape(RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .top)
            .accessibilityIdentifier("popover-sites")
        } else {
            EmptyView()
        }
    }

    private func focusCard(_ project: ProjectWire) -> some View {
        let report = report(for: project)
        let siteURL = report?.usableSiteURL
        let route = routes(for: project, report: report).first
        let status = siteURL != nil ? "Running" : route == nil ? "Unavailable" : "Stopped"
        let host = siteURL?.host ?? route?.route.hostname
        let processCommands = ProjectDevProcessCommand.allCases.filter {
            model.projectDevProcess($0, for: project)?.state == .running
        }
        let framework = report?.derived.framework.framework ?? project.detectedFramework ?? "Project"
        let runtime = report?.observed.php.resolvedVersion.map { version in
            let parts = version.split(separator: ".")
            return "PHP \(parts.prefix(2).joined(separator: "."))"
        }
        let nodeRuntime = model.nodeSnapshot?.selections.first(where: { $0.path == project.path })?.pinnedVersion.map { version in
            "Node \(version.description.split(separator: ".").first ?? "")"
        }
        let database = report?.configured.dbConnection

        return VStack(alignment: .leading, spacing: VaelenUI.spacing10) {
            HStack(spacing: VaelenUI.spacing12) {
                frameworkTile(framework, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name)
                        .font(VaelenUI.focusTitle)
                        .lineLimit(1)
                    Text(host.map { "https://\($0)" } ?? "No site route")
                        .font(VaelenUI.detailText)
                        .foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                HStack(spacing: VaelenUI.spacing4) {
                    Circle().fill(siteURL == nil ? VaelenUI.tertiaryLabel(for: colorScheme) : VaelenUI.running).frame(width: 7, height: 7)
                    Text(siteURL == nil ? (route == nil ? "Unavailable" : "Stopped") : "Running")
                        .font(VaelenUI.detailText)
                        .foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme))
                }
                .accessibilityElement(children: .combine)
            }

            PopoverChipFlow(spacing: VaelenUI.spacing4) {
                infoChip(framework)
                if let runtime { infoChip(runtime) }
                if let nodeRuntime { infoChip(nodeRuntime) }
                if let database, !database.isEmpty { infoChip(database) }
                if !processCommands.isEmpty {
                    infoChip(processCommands.map { $0 == .queueWorker ? "Queue" : $0.title }.joined(separator: " · "), accent: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: VaelenUI.spacing6) {
                if let siteURL, let report {
                    let ink = (VaelenAccent(rawValue: UserDefaults.standard.string(forKey: "dev.vaelen.settings.accent") ?? "daybreak") ?? .daybreak).ink
                    Button {
                        model.openProjectSite(report)
                    } label: {
                        HStack(spacing: 6) {
                            ProtoGlyph(kind: .ext, size: 15, strokeWidth: 1.5, color: ink)
                            Text("Open \(siteURL.host ?? "Site")")
                        }
                    }
                    .buttonStyle(DaybreakPrimaryButtonStyle(fillsWidth: true))
                    .frame(maxWidth: .infinity)
                } else {
                    let ink = (VaelenAccent(rawValue: UserDefaults.standard.string(forKey: "dev.vaelen.settings.accent") ?? "daybreak") ?? .daybreak).ink
                    Button {} label: {
                        HStack(spacing: 6) {
                            ProtoGlyph(kind: .power, size: 15, strokeWidth: 1.5, color: ink)
                            Text("Start \(project.name)")
                        }
                    }
                        .buttonStyle(DaybreakPrimaryButtonStyle(fillsWidth: true))
                        .frame(maxWidth: .infinity)
                        .disabled(true)
                        .help("This site has no current live route to open.")
                }
                compactAction(project, glyph: .editor, label: "Open in editor", requiresAvailableProject: true) { model.openProjectInEditor(project) }
                compactAction(project, glyph: .terminal, label: "Open Terminal", requiresAvailableProject: true) { model.openProjectTerminal(project) }
                compactAction(project, glyph: .dots, label: "Open Workspace") {
                    SettingsWindowActivation.openWorkspace { openWindow(id: "workspace") }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(VaelenUI.spacing12)
        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(project.name), \(status.lowercased()), \(siteURL?.absoluteString ?? "site route unavailable")")
    }

    private func recentRow(_ project: ProjectWire) -> some View {
        let report = report(for: project)
        let route = routes(for: project, report: report).first
        let siteURL = report?.usableSiteURL
        let status = siteURL != nil ? "Running" : route == nil ? "Unavailable" : "Stopped"
        let framework = report?.derived.framework.framework ?? project.detectedFramework ?? "Project"
        return Button {
            focusedProjectPath = project.path
        } label: {
            HStack(spacing: VaelenUI.spacing12) {
                frameworkTile(framework, size: 20)
                VStack(alignment: .leading, spacing: 2) {
                    Text(project.name).font(VaelenUI.bodyText).lineLimit(1)
                    Text("\(siteURL?.host ?? route?.route.hostname ?? "Site unavailable") · \(framework)")
                        .font(VaelenUI.detailText)
                        .foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                Circle().fill(siteURL == nil ? VaelenUI.tertiaryLabel(for: colorScheme) : VaelenUI.running).frame(width: 7, height: 7)
                ProtoGlyph(kind: .ext, size: 14, strokeWidth: 1.5, color: VaelenUI.secondaryLabel(for: colorScheme))
                    .frame(width: 20, height: 20)
                    .opacity(hoveredProjectPath == project.path ? 1 : 0)
            }
            .padding(.horizontal, VaelenUI.spacing12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .contentShape(Rectangle())
            .background(hoveredProjectPath == project.path ? VaelenUI.subtleFill(for: colorScheme) : .clear)
        }
        .buttonStyle(.plain)
        .onHover { hoveredProjectPath = $0 ? project.path : nil }
        .accessibilityLabel("\(project.name), \(status.lowercased())")
        .accessibilityHint("Show this site")
    }

    private func report(for project: ProjectWire) -> ProjectEnvironmentReport? {
        reports.first { $0.identity.path == project.path }
    }

    private func routes(for project: ProjectWire, report: ProjectEnvironmentReport?) -> [RouteIntent] {
        routesForProject(project, report: report, configured: model.configuredRoutes) ?? []
    }

    private func infoChip(_ title: String, accent: Bool = false) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .medium))
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(accent ? VaelenUI.primaryLabel(for: colorScheme) : VaelenUI.secondaryLabel(for: colorScheme))
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(accent ? VaelenUI.daybreakTint(for: colorScheme).opacity(0.4) : VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .accessibilityLabel(title)
    }

    private func compactAction(_ project: ProjectWire, glyph: ProtoGlyph.Kind, label: String, requiresAvailableProject: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ProtoGlyph(kind: glyph, size: 17, strokeWidth: 1.5, color: VaelenUI.secondaryLabel(for: colorScheme))
                .frame(width: 32, height: 32)
                .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous))
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
        .disabled(requiresAvailableProject && !model.canOpenProjectFolder(project))
    }

    private func frameworkTile(_ framework: String, size: CGFloat) -> some View {
        Text(frameworkInitial(framework))
            .font(.system(size: size == 44 ? 17 : 9, weight: .semibold, design: .rounded))
            .foregroundStyle(.white)
        .frame(width: size, height: size)
        .background(frameworkColor(framework), in: RoundedRectangle(cornerRadius: size == 44 ? 11 : 5, style: .continuous))
        .accessibilityHidden(true)
    }

    private func frameworkColor(_ framework: String) -> Color {
        let value = framework.lowercased()
        if value.contains("statamic") { return Color(hex: 0x7A5AF0) }
        if value.contains("laravel rust") || value.contains("rust") { return Color(hex: 0xC4572A) }
        if value.contains("laravel go") || value == "go" { return Color(hex: 0x2A9CC4) }
        if value.contains("laravel") { return Color(hex: 0xE9533C) }
        if value.contains("next") { return .black }
        if value.contains("react") { return Color(hex: 0x1682A4) }
        if value.contains("wordpress") { return Color(hex: 0x21759B) }
        if value.contains("vue") { return Color(hex: 0x42A27A) }
        return Color(hex: 0x777982)
    }

    private func frameworkInitial(_ framework: String) -> String {
        let value = framework.lowercased()
        if value.contains("laravel rust") || value.contains("rust") { return "R" }
        if value.contains("laravel go") || value == "go" { return "G" }
        if value.contains("laravel") { return "L" }
        return String(framework.first ?? "?").uppercased()
    }
}

private struct PopoverChipFlow: Layout {
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let availableWidth = proposal.width ?? .infinity
        var rowWidth: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if rowWidth > 0, rowWidth + spacing + size.width > availableWidth {
                maxRowWidth = max(maxRowWidth, rowWidth - spacing)
                totalHeight += rowHeight + spacing
                rowWidth = 0
                rowHeight = 0
            }
            rowWidth += size.width + (rowWidth > 0 ? spacing : 0)
            rowHeight = max(rowHeight, size.height)
        }

        maxRowWidth = max(maxRowWidth, rowWidth - (rowWidth > 0 ? spacing : 0))
        totalHeight += rowHeight
        return CGSize(width: proposal.width ?? maxRowWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var originX = bounds.minX
        var originY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if originX > bounds.minX, originX + size.width > bounds.maxX {
                originX = bounds.minX
                originY += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: originX, y: originY), proposal: ProposedViewSize(size))
            originX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}

private enum ProjectFrameworkGroup: CaseIterable {
    case expo, laravel, wordpress, other

    init(project: ProjectWire) {
        let framework = project.detectedFramework?.lowercased() ?? ""
        if framework.contains("expo") { self = .expo }
        else if framework.contains("laravel") { self = .laravel }
        else if framework.contains("wordpress") { self = .wordpress }
        else { self = .other }
    }

    var title: String {
        switch self {
        case .expo: "Expo"
        case .laravel: "Laravel"
        case .wordpress: "WordPress"
        case .other: "Other"
        }
    }
}

func routesForProject(_ project: ProjectWire, report: ProjectEnvironmentReport?, configured: [RouteIntent]?) -> [RouteIntent]? {
    guard let configured else { return nil }
    let verifiedDocumentRoot = report?.derived.framework.suggestedDocumentRoot.map {
        URL(fileURLWithPath: project.path).appendingPathComponent($0).standardizedFileURL.resolvingSymlinksInPath().path
    }
    return ProjectRouteAttribution.routes(for: project.id, verifiedDocumentRoot: verifiedDocumentRoot, from: configured)
}

struct ProjectCard: View {
    let project: ProjectWire
    let report: ProjectEnvironmentReport?
    let reportError: String?
    let routes: [RouteIntent]?
    let model: AppModel
    let isExpanded: Bool
    let toggleExpansion: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    private enum FocusedControl: Hashable { case site, database, expansion }
    @FocusState private var focusedControl: FocusedControl?
    @State private var hoveredControl: FocusedControl?
    @State private var rowHovered = false
    @State private var shareRoute: RouteIntent?
    @State private var sharingSheetPresented = false
    @State private var showEnvironmentFileEditor = false
    @State private var proxyUpstreamURL = ""

    private var warnings: [ProjectDiagnostic] {
        guard let report, report.identity.registration == .linked else { return [] }
        return report.diagnostics.filter { $0.severity == .warning || $0.severity == .error }
    }

    private var headerAlertMessages: [String] {
        var messages = warnings.map(\.message)
        if project.availability != PathAvailability.available.rawValue {
            messages.append("Folder missing")
        }
        if let routeError = model.configuredRoutesError {
            messages.append(routeError)
        }
        return messages
    }

    private var databaseAction: ProjectDatabaseViewerAction? {
        guard let report else { return nil }
        return ProjectDatabaseViewerAction.tablePlus(report: report, tablePlusInstalled: model.isTablePlusInstalled)
    }

    private var canOpenDatabase: Bool { databaseAction?.isEnabled == true }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 7) {
                FrameworkMark(framework: project.detectedFramework)
                    .frame(width: 18, height: 18)
                    .accessibilityHidden(true)
                Text(project.name)
                    .font(.system(.headline, weight: .regular))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .help(project.name)
                Spacer(minLength: 3)
                HStack(spacing: 1) {
                    Group {
                        if let warning = warnings.first {
                            Image(systemName: warning.severity == .error ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                                .foregroundStyle(warning.severity == .error ? Color.red : Color.orange)
                        } else if !headerAlertMessages.isEmpty {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                    .frame(width: 25, height: 25)
                    .help(headerAlertMessages.joined(separator: "\n"))
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(headerAlertMessages.joined(separator: ". "))
                    Group {
                        if let route = routes?.first, routes?.count == 1 {
                            Button { model.openProjectRoute(route) } label: {
                                Image(systemName: "safari")
                                    .frame(width: 25, height: 25)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focused($focusedControl, equals: .site)
                            .onHover { hoveredControl = $0 ? .site : nil }
                            .background { actionBackground(for: .site) }
                            .overlay {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(focusedControl == .site ? Color.accentColor.opacity(0.85) : .clear, lineWidth: 1.5)
                            }
                            .help("Open \(route.route.hostname)")
                            .accessibilityLabel("Open site \(route.route.hostname)")
                        } else if let routes, routes.count > 1 {
                            Menu {
                                ForEach(Array(routes.enumerated()), id: \.element.route.id) { _, route in
                                    Button(route.route.hostname, systemImage: route.route.tls == .local ? "lock.fill" : "globe") { model.openProjectRoute(route) }
                                }
                            } label: {
                                Image(systemName: "safari").frame(width: 25, height: 25).contentShape(Rectangle())
                            }
                            .menuStyle(.borderlessButton)
                            .focused($focusedControl, equals: .site)
                            .onHover { hoveredControl = $0 ? .site : nil }
                            .background { actionBackground(for: .site) }
                            .overlay {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(focusedControl == .site ? Color.accentColor.opacity(0.85) : .clear, lineWidth: 1.5)
                            }
                            .help("Open a project site")
                            .accessibilityLabel("Open site; \(routes.count) hosts available")
                        }
                    }
                    .frame(width: 25, height: 25)
                    Group {
                        if canOpenDatabase {
                            Button { model.openProjectDatabaseInTablePlus(report!) } label: {
                                Image(systemName: "cylinder.split.1x2")
                                    .frame(width: 25, height: 25)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .focused($focusedControl, equals: .database)
                            .onHover { hoveredControl = $0 ? .database : nil }
                            .background { actionBackground(for: .database) }
                            .overlay {
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .strokeBorder(focusedControl == .database ? Color.accentColor.opacity(0.85) : .clear, lineWidth: 1.5)
                            }
                            .help(databaseAction?.reason ?? "Open project database in TablePlus")
                            .accessibilityLabel("Open project database in TablePlus")
                        }
                    }
                    .frame(width: 25, height: 25)
                    Button(action: toggleExpansion) {
                        Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 25, height: 25)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .focused($focusedControl, equals: .expansion)
                    .onHover { hoveredControl = $0 ? .expansion : nil }
                    .background { actionBackground(for: .expansion) }
                    .overlay {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .strokeBorder(focusedControl == .expansion ? Color.accentColor.opacity(0.85) : .clear, lineWidth: 1.5)
                    }
                    .frame(width: 25, height: 25)
                    .help(isExpanded ? "Collapse project details" : "Expand project details")
                    .accessibilityLabel(isExpanded ? "Collapse \(project.name)" : "Expand \(project.name)")
                    .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
                }
                .font(.system(size: 11, weight: .medium))
            }

            runtimeSummary
            if isExpanded { expandedDetails }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .background {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowHovered || focusedControl != nil
                      ? Color.primary.opacity(colorScheme == .light ? 0.045 : 0.10)
                      : .clear)
        }
        .onHover { rowHovered = $0 }
        .sheet(isPresented: $sharingSheetPresented, onDismiss: { shareRoute = nil }) {
            if let shareRoute {
                CloudflareShareSheet(project: project, route: shareRoute, isStarting: model.cloudflareTunnelInFlight) { emails in
                    Task { await model.startCloudflareTunnel(project: project, route: shareRoute, allowedEmails: emails) }
                }
            }
        }
        .sheet(isPresented: $showEnvironmentFileEditor) {
            ProjectEnvironmentFileEditorSheet(project: project, model: model)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Project \(project.name)")
    }

    private func actionBackground(for control: FocusedControl) -> some View {
        RoundedRectangle(cornerRadius: 5, style: .continuous)
            .fill(hoveredControl == control || focusedControl == control
                  ? Color.primary.opacity(colorScheme == .light ? 0.075 : 0.16)
                  : .clear)
    }

    @ViewBuilder private var runtimeSummary: some View {
        if let report {
            HStack(spacing: 7) {
                if let version = report.observed.php.resolvedVersion {
                    runtimeBadge("PHP", version: version, state: report.observed.php.fpmHealth)
                }
                if report.desired.mysql == true, let mysql = report.observed.mysql {
                    runtimeBadge("MySQL", version: mysql.selectedVersion ?? mysql.installedVersion, state: "\(mysql.state.rawValue) \(mysql.health)")
                }
                if report.desired.mailpit == true, let mailpit = report.observed.mailpit {
                    runtimeBadge("Mailpit", version: mailpit.installedVersion, state: "\(mailpit.state.rawValue) \(mailpit.health)")
                }
            }
            .padding(.leading, 25)
        } else if let reportError {
            Label(reportError, systemImage: "exclamationmark.triangle")
                .font(.caption2)
                .foregroundStyle(.orange)
                .padding(.leading, 25)
        } else {
            HStack(spacing: 5) {
                VaelenLoadingIndicator()
                Text("Loading project details…").font(.caption2).foregroundStyle(.secondary)
            }
            .padding(.leading, 25)
        }
    }

    private func runtimeBadge(_ name: String, version: String?, state: String) -> some View {
        let healthy = state.split(separator: " ").last?.caseInsensitiveCompare("healthy") == .orderedSame
        return HStack(spacing: 3) {
            Image(systemName: healthy ? "circle.fill" : "circle")
                .font(.system(size: 6, weight: .semibold))
                .foregroundStyle(healthy ? Color.green : Color.secondary)
            Text(name)
            if let version { Text(version).foregroundStyle(.secondary) }
        }
        .font(.system(size: 10, weight: .medium))
        .help("\(name) \(version ?? "") · \(state)")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(name) \(version ?? "version unavailable"), \(state)")
    }

    @ViewBuilder private var expandedDetails: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(displayPath(project.path))
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(project.path)
            if let routes {
                ForEach(routes, id: \.route.id) { route in
                    HStack(spacing: 6) {
                        Image(systemName: route.route.tls == .local ? "lock.fill" : "globe")
                            .foregroundStyle(route.route.tls == .local ? Color.green : Color.secondary)
                        Text(route.route.hostname).font(.caption.weight(.medium)).lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Open") { model.openProjectRoute(route) }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                        Button("Copy URL") { model.copyProjectRouteURL(route) }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                        if isSharing(route) {
                            Button("Copy Share URL") { model.copyCloudflareTunnelURL() }
                                .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                            Button("Stop Sharing") { Task { await model.stopCloudflareTunnel() } }
                                .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                        } else if isConnecting(route) {
                            Label("Connecting to Cloudflare…", systemImage: "arrow.trianglehead.2.clockwise.rotate.90")
                                .font(.caption2).foregroundStyle(.secondary)
                            Button("Stop Sharing") { Task { await model.stopCloudflareTunnel() } }
                                .buttonStyle(SettingsBorderedButtonStyle(height: 24)).disabled(model.cloudflareTunnelInFlight)
                        } else {
                            Button("Share with Cloudflare…") {
                                shareRoute = route
                                sharingSheetPresented = true
                            }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                            .disabled(!canShare(route) || model.cloudflareTunnelInFlight || model.cloudflareTunnelStatus?.state == .running)
                        }
                    }
                    if isSharing(route), let publicURL = model.cloudflareTunnelStatus?.publicURL {
                        Link(publicURL, destination: URL(string: publicURL)!)
                            .font(.caption2.monospaced())
                            .lineLimit(1)
                            .help("Anyone with this URL can access the shared site")
                        if !model.cloudflareTunnelStatus!.allowedEmails.isEmpty {
                            Text("Email restricted to \(model.cloudflareTunnelStatus!.allowedEmails.joined(separator: ", "))")
                                .font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if let error = model.cloudflareTunnelError {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if routes == nil {
                Label(model.configuredRoutesError ?? "Site route state unavailable", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if project.availability != PathAvailability.available.rawValue {
                Label("Folder missing", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption).foregroundStyle(.orange)
            }
            if !warnings.isEmpty {
                ForEach(Array(warnings.enumerated()), id: \.offset) { _, warning in
                    HStack(alignment: .top, spacing: 5) {
                        Image(systemName: warning.severity == .error ? "exclamationmark.triangle.fill" : "exclamationmark.circle.fill")
                            .foregroundStyle(warning.severity == .error ? Color.red : Color.orange)
                            .frame(width: 14, alignment: .leading)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(warning.message)
                                .font(.caption)
                                .foregroundStyle(warning.severity == .error ? Color.red : Color.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            if let suggestion = warning.suggestion {
                                Text(suggestion)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            ProjectDevProcessControls(project: project, model: model)
            if let routes, !routes.isEmpty {
                HStack(alignment: .top, spacing: 5) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                        .frame(width: 14, alignment: .leading)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Site error").font(.caption.weight(.semibold))
                        if model.projectSiteErrorInFlight.contains(project.path) {
                            ProgressView("Checking recent site errors…").controlSize(.small)
                        } else if let siteError = model.projectSiteErrors[project.path] ?? nil {
                            Text("\(siteError.host) · \(siteError.source): \(siteError.message)").font(.caption.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        } else if let error = model.projectSiteErrorMessages[project.path] {
                            Text("Could not read recent site errors: \(error)").font(.caption).foregroundStyle(.orange)
                        } else {
                            Text("No recent site error for this site.").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        model.refreshProjectSiteError(project, hosts: Set(routes.map { $0.route.hostname }))
                    }
                    .buttonStyle(SettingsPlainButtonStyle())
                    .disabled(model.projectSiteErrorInFlight.contains(project.path))
                }
                .task(id: project.path + routes.map { $0.route.hostname }.joined(separator: ",")) {
                    model.refreshProjectSiteError(project, hosts: Set(routes.map { $0.route.hostname }))
                }
                .accessibilityElement(children: .contain)
            }
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("PHP").foregroundStyle(.secondary)
                    ProjectPHPMenu(project: project, report: report, model: model)
                }
                HStack(spacing: 6) {
                    Text("Node").foregroundStyle(.secondary)
                    ProjectNodeMenu(project: project, model: model)
                }
                Spacer(minLength: 4)
            }
            if let phpVersion = report?.observed.php.resolvedVersion ?? report?.observed.php.overrideVersion,
               let xdebugConfig = model.phpConfiguration?.versions.first(where: { $0.version == phpVersion }) {
                HStack(spacing: 6) {
                    Text("Xdebug").foregroundStyle(.secondary)
                    Toggle("", isOn: Binding(
                        get: { xdebugConfig.xdebugEnabled },
                        set: { enabled in Task { await model.setPHPXdebug(version: phpVersion, enabled: enabled) } }
                    ))
                    .toggleStyle(.switch).controlSize(.small).labelsHidden()
                    .accessibilityLabel("Xdebug for PHP \(phpVersion)")
                    Text("PHP \(phpVersion)").font(.caption2).foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                }
            }
            if let hostname = routes?.first?.route.hostname {
                if let proxy = model.localProxies?.first(where: { $0.hostname == hostname }) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left.arrow.right").foregroundStyle(.secondary)
                        Text("Proxy").font(.caption.weight(.medium))
                        Text(proxy.upstreamURL).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 4)
                        Button("Remove Proxy") { Task { await model.removeLocalProxy(hostname: hostname) } }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                    }
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left.arrow.right").foregroundStyle(.secondary)
                        Text("Proxy").font(.caption.weight(.medium))
                        TextField("Upstream URL, e.g. http://127.0.0.1:5173", text: $proxyUpstreamURL)
                            .textFieldStyle(.roundedBorder).font(.caption.monospaced()).frame(maxWidth: 240)
                            .accessibilityLabel("Proxy upstream URL for \(hostname)")
                        Button("Add Proxy") { Task { await model.addLocalProxy(hostname: hostname, upstreamURL: proxyUpstreamURL) } }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                            .disabled(proxyUpstreamURL.trimmingCharacters(in: .whitespaces).isEmpty)
                        Spacer(minLength: 4)
                    }
                }
            }
            HStack(spacing: 12) {
                Button {
                    model.openProjectFolder(project)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "folder")
                        Text("Open Folder")
                    }
                }
                    .accessibilityLabel("Open Folder")
                    .disabled(!model.canOpenProjectFolder(project))
                Button {
                    model.openProjectInEditor(project)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "curlybraces")
                        Text("Open in Editor")
                    }
                }
                    .accessibilityLabel("Open in Editor")
                    .disabled(!model.canOpenProjectFolder(project))
                Button {
                    model.openProjectTerminal(project)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "terminal")
                        Text("Open Terminal")
                    }
                }
                    .accessibilityLabel("Open Terminal")
                    .disabled(!model.canOpenProjectFolder(project))
                Button {
                    model.copyProjectPath(project)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.on.doc")
                        Text("Copy Path")
                    }
                }
                    .accessibilityLabel("Copy Path")
                Button {
                    showEnvironmentFileEditor = true
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "doc.text")
                        Text("Edit .env")
                    }
                }
                    .accessibilityLabel("Edit .env")
                    .disabled(!model.canOpenProjectFolder(project) || project.registration != ProjectRegistrationKind.linked.rawValue)
                Button {
                    model.openProjectTinker(project)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "terminal")
                        Text("Tinker")
                    }
                }
                    .accessibilityLabel("Tinker")
                    .disabled(!model.canOpenProjectFolder(project))
            }
            .buttonStyle(SettingsPlainButtonStyle())
        }
        .font(.caption)
            .padding(.leading, 25)
        .padding(.top, 3)
        .transition(.identity)
    }

    private func environmentSummary(_ report: ProjectEnvironmentReport) -> String? {
        var values = [String]()
            if let version = report.observed.php.resolvedVersion {
                values.append("PHP \(version.split(separator: ".").prefix(2).joined(separator: "."))" + (report.observed.php.overrideVersion == nil ? "" : " · Project Override"))
            } else if let override = report.observed.php.overrideVersion {
                values.append("PHP \(override) · Unavailable")
        }
        if report.desired.mysql == true, let mysql = report.observed.mysql, let version = mysql.selectedVersion ?? mysql.installedVersion {
            values.append("MySQL \(version)")
        }
        if model.projectSiteURL(report)?.scheme == "https" { values.append("HTTPS ✓") }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    private func isSharing(_ route: RouteIntent) -> Bool {
        guard let status = model.cloudflareTunnelStatus, status.state == .running,
              status.projectPath == project.path else { return false }
        let scheme = route.route.tls == .local ? "https" : "http"
        return status.originURL == "\(scheme)://\(route.route.hostname)"
    }

    private func isConnecting(_ route: RouteIntent) -> Bool {
        guard let status = model.cloudflareTunnelStatus, status.state == .starting,
              status.projectPath == project.path else { return false }
        let scheme = route.route.tls == .local ? "https" : "http"
        return status.originURL == "\(scheme)://\(route.route.hostname)"
    }

    private func canShare(_ route: RouteIntent) -> Bool {
        guard project.availability == PathAvailability.available.rawValue,
              let siteURL = report?.usableSiteURL else { return false }
        return siteURL.host?.caseInsensitiveCompare(route.route.hostname) == .orderedSame
    }

}

struct CloudflareShareSheet: View {
    let project: ProjectWire
    let route: RouteIntent
    let isStarting: Bool
    let onShare: ([String]) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var allowedEmails = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Share \(project.name)").font(.system(size: 15, weight: .semibold))
            Text("Cloudflare will create a temporary public URL for \(route.route.hostname). Anyone with the link can open the site unless you restrict access by email.")
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 6) {
                Text("Allowed email addresses (optional)").font(.system(size: 12, weight: .semibold))
                TextField("name@example.com, *@example.com", text: $allowedEmails)
                    .textFieldStyle(.roundedBorder)
                Text("Cloudflare sends visitors a one-time PIN. Quick Tunnel URLs change each time and are for development previews.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(isStarting ? "Connecting…" : "Share Site") {
                    onShare(allowedEmails.split(separator: ",").map { String($0).trimmingCharacters(in: .whitespacesAndNewlines) })
                    dismiss()
                }
                .buttonStyle(SettingsPrimaryButtonStyle(height: 28))
                .disabled(isStarting)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 440)
    }
}

struct ProjectDevProcessControls: View {
    let project: ProjectWire
    let model: AppModel

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("Development processes").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.bottom, 7).padding(.leading, 12)
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(ProjectDevProcessCommand.allCases.enumerated()), id: \.element.rawValue) { index, command in
                    processRow(command)
                        .settingsTopDivider(shows: index > 0)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
        }
    }

    @ViewBuilder
    private func processRow(_ command: ProjectDevProcessCommand) -> some View {
        let snapshot = model.projectDevProcess(command, for: project)
        let busy = model.projectDevProcessIsBusy(command, for: project)
        let canRun = project.registration == ProjectRegistrationKind.linked.rawValue && project.availability == PathAvailability.available.rawValue
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                Text(command.title).font(.system(size: 13, weight: .medium))
                Circle().fill(statusColor(snapshot?.state ?? .stopped)).frame(width: 7, height: 7)
                Text(statusTitle(snapshot?.state ?? .stopped, exitCode: snapshot?.exitCode))
                    .font(.caption2).foregroundStyle(.secondary)
                Spacer()
                if snapshot?.state == .running || snapshot?.state == .failed {
                    Button("Stop") { Task { await model.stopProjectDevProcess(command, for: project) } }
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(.red)
                        .buttonStyle(.plain).disabled(busy)
                } else {
                    Button("Start") { Task { await model.startProjectDevProcess(command, for: project) } }
                        .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.primary)
                        .buttonStyle(.plain).disabled(busy || !canRun)
                }
            }
            Text("\(command.commandLine)  ·  \(displayPath(project.path))")
                .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                .textSelection(.enabled).lineLimit(2).truncationMode(.middle)
            if let detail = snapshot?.detail {
                Label(detail, systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            let errorKey = project.path + "\u{0}" + command.rawValue
            if let error = model.projectDevProcessErrors[errorKey] {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if let output = snapshot?.output, !output.isEmpty {
                ScrollView([.vertical, .horizontal]) {
                    Text(output).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(maxHeight: 110)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
                .accessibilityLabel("\(command.title) output")
            }
            if busy { ProgressView("Working…").controlSize(.small) }
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
    }

    private func statusTitle(_ state: ProjectDevProcessState, exitCode: Int32?) -> String {
        switch state {
        case .stopped: "Stopped"
        case .running: "Running"
        case .exited: "Exited successfully"
        case .failed: exitCode.map { "Failed · exit \($0)" } ?? "Failed"
        }
    }

    private func statusColor(_ state: ProjectDevProcessState) -> Color {
        switch state {
        case .running: .green
        case .failed: .orange
        case .stopped, .exited: .secondary
        }
    }
}

struct CompiledSiteControls: View {
    let project: ProjectWire
    let model: AppModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var showingReclaim = false

    private func advisoryText(_ finding: AdvisoryFinding) -> String {
        let affected = finding.affectedVersion.isEmpty ? finding.packageName : "\(finding.packageName) \(finding.affectedVersion)"
        let fixed = finding.fixedVersions.isEmpty ? "" : " Fixed in: \(finding.fixedVersions.joined(separator: ", "))."
        return "\(affected) has \(finding.advisoryID): \(finding.title).\(fixed)"
    }

    var body: some View {
        let snapshot = model.compiledSite(for: project)
        let busy = model.compiledSiteIsBusy(for: project) || (snapshot?.building ?? false)
        let kind = project.siteKind ?? snapshot?.kind?.rawValue ?? "compiled"
        let hasRoute = model.configuredRoutes?.contains { $0.projectPath == project.path } ?? false
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Compiled app").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
                Text(kind.capitalized).font(.caption2).foregroundStyle(.secondary)
                Spacer()
                statusChip(snapshot)
            }
            .padding(.bottom, 7).padding(.leading, 12)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    if snapshot?.state == .running || snapshot?.state == .compileFailed {
                        Button("Stop") { Task { await model.stopCompiledSite(for: project) } }
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.red)
                            .buttonStyle(.plain).disabled(busy)
                    } else {
                        Button("Start") { Task { await model.startCompiledSite(for: project) } }
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.primary)
                            .buttonStyle(.plain).disabled(busy)
                    }
                    if snapshot?.state == .running || snapshot?.state == .compileFailed {
                        Button("Rebuild") { Task { await model.rebuildCompiledSite(for: project) } }
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .buttonStyle(.plain).disabled(busy)
                    }
                    Spacer()
                    if !hasRoute {
                        Button("Create secure site route") { Task { await model.createCompiledSiteRoute(for: project) } }
                            .font(.system(size: 12)).foregroundStyle(.secondary)
                            .buttonStyle(.plain).disabled(busy)
                    }
                    Button { Task { await model.profileCompiledSite(for: project) } } label: {
                        Label("Profile", systemImage: "gauge.with.needle").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).disabled(busy || model.isProfileRecording(for: project))
                    Button { Task { await model.checkCompiledAdvisories(for: project) } } label: {
                        Label("Advisories", systemImage: "exclamationmark.shield").font(.system(size: 12)).foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain).disabled(busy)
                    if snapshot?.state == .stopped {
                        Button("Reclaim build space…") {
                            Task {
                                if kind == "go" { await model.previewGoReclaim() } else { await model.previewRustReclaim() }
                                showingReclaim = true
                            }
                        }
                        .font(.system(size: 12)).foregroundStyle(.secondary)
                        .buttonStyle(.plain)
                    }
                }
                if model.isProfileRecording(for: project) {
                    HStack(spacing: 8) {
                        Label("Recording — use your site now", systemImage: "circle.fill")
                            .font(.system(size: 12)).foregroundStyle(.red)
                        Spacer()
                        Button("Stop") { Task { await model.stopProfileCompiledSite(for: project) } }
                            .font(.system(size: 12, weight: .semibold)).foregroundStyle(.red)
                            .buttonStyle(.plain).disabled(busy)
                    }
                }
                if let toolchain = snapshot?.toolchain {
                    Text("\(kind.capitalized) \(toolchain)" + (snapshot?.activePort.map { " · port \($0)" } ?? "") + (snapshot?.processIdentifier.map { " · PID \($0)" } ?? ""))
                        .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
                }
                if snapshot?.state == .compileFailed || snapshot?.state == .failed {
                    Text(snapshot?.state == .compileFailed ? "The new build did not compile. The previous build keeps serving; page loads show the compile error page." : "The build or app failed to start.")
                        .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let detail = snapshot?.detail {
                    Label(detail, systemImage: "exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let error = model.compiledSiteErrors[project.path] {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(.caption2).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let errors = snapshot?.errors, !errors.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(errors.enumerated()), id: \.offset) { _, diagnostic in
                            Button {
                                openDiagnostic(diagnostic)
                            } label: {
                                Text("\(diagnostic.locationText) \(diagnostic.message)")
                                    .font(.system(size: 11, design: .monospaced))
                                    .foregroundStyle(Color(red: 0.70, green: 0.07, blue: 0.25))
                                    .multilineTextAlignment(.leading)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if let findings = model.compiledAdvisories[project.path], !findings.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(findings.enumerated()), id: \.offset) { _, finding in
                            Label(advisoryText(finding), systemImage: "exclamationmark.triangle.fill")
                                .font(.system(size: 12)).foregroundStyle(.orange)
                                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        }
                    }
                }
                if snapshot?.isLaravel == true {
                    CompiledLaravelControls(project: project, model: model)
                }
                if let output = snapshot?.output, !output.isEmpty {
                    ScrollView([.vertical, .horizontal]) {
                        Text(output).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                    }
                    .frame(maxHeight: 130)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
                    .accessibilityLabel("Compiled app output")
                }
                if let buildSize = snapshot?.buildSizeBytes {
                    Text("Build artifacts \(ByteCountFormatter.string(fromByteCount: buildSize, countStyle: .file))")
                        .font(.caption2).foregroundStyle(.secondary)
                }
                if busy { ProgressView(snapshot?.building == true ? "Building…" : "Working…").controlSize(.small) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
            .padding(.horizontal, 12)
        }
        .task(id: project.path) {
            await model.refreshCompiledSite(for: project)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                await model.refreshCompiledSite(for: project)
            }
        }
        .sheet(isPresented: $showingReclaim) {
            CompiledReclaimSheet(title: "Reclaim build space", items: kind == "go" ? model.goReclaimItems : model.rustReclaimItems, busy: kind == "go" ? model.goToolchainBusy : model.rustToolchainBusy, onCancel: { showingReclaim = false }) {
                Task {
                    if kind == "go" { await model.performGoReclaim() } else { await model.performRustReclaim() }
                    showingReclaim = false
                    await model.refreshCompiledSite(for: project)
                }
            }
        }
    }

    @ViewBuilder
    private func statusChip(_ snapshot: CompiledSiteSnapshot?) -> some View {
        HStack(spacing: 5) {
            Circle().fill(statusColor(snapshot?.state)).frame(width: 7, height: 7)
            Text(statusTitle(snapshot)).font(.caption2).foregroundStyle(.secondary)
        }
    }

    private func statusTitle(_ snapshot: CompiledSiteSnapshot?) -> String {
        switch snapshot?.state {
        case .running: snapshot?.building == true ? "Running · rebuilding" : "Running"
        case .building: "Building"
        case .compileFailed: "Compile failed · old build serving"
        case .failed: "Failed"
        case .stopped, .none: "Stopped"
        }
    }

    private func statusColor(_ state: CompiledSiteState?) -> Color {
        switch state {
        case .running: .green
        case .building, .compileFailed, .failed: .orange
        case .stopped, .none: .secondary
        }
    }

    private func openDiagnostic(_ diagnostic: CompileDiagnostic) {
        guard !diagnostic.file.isEmpty else { return }
        let filePath = diagnostic.file.hasPrefix("/") ? diagnostic.file : "/" + diagnostic.file
        if let preference = (try? EditorPreferenceStore().load()).flatMap({ $0 }) {
            let scheme: String?
            switch preference.bundleIdentifier {
            case "com.microsoft.VSCode", "com.visualstudio.code.oss", "com.vscodium": scheme = "vscode"
            case "com.todesktop.230313mzl4w4u92": scheme = "cursor"
            case "dev.zed.Zed": scheme = "zed"
            default: scheme = nil
            }
            if let scheme {
                var target = "\(scheme)://file\(filePath):\(diagnostic.line)"
                if let column = diagnostic.column { target += ":\(column)" }
                if let url = URL(string: target) {
                    NSWorkspace.shared.open(url)
                    return
                }
            }
            if let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: preference.bundleIdentifier) {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.activates = true
                NSWorkspace.shared.open([URL(fileURLWithPath: filePath)], withApplicationAt: application, configuration: configuration)
            }
            return
        }
        NSWorkspace.shared.open(URL(fileURLWithPath: filePath))
    }
}

private struct CompiledLaravelControls: View {
    let project: ProjectWire
    let model: AppModel

    @Environment(\.colorScheme) private var colorScheme
    @State private var showingCommands = false

    var body: some View {
        let busy = model.compiledSiteIsBusy(for: project)
        VStack(alignment: .leading, spacing: 7) {
            Text(project.siteKind == "go" ? "Laravel Go" : "Laravel Rust").font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            HStack(spacing: 12) {
                Button("Migrate") { Task { await model.runCompiledLaravelCommand("migrate", for: project) } }
                    .font(.system(size: 12)).foregroundStyle(.primary).buttonStyle(.plain).disabled(busy)
                Button("Routes") { Task { await model.runCompiledLaravelCommand("route:list", for: project) } }
                    .font(.system(size: 12)).foregroundStyle(.secondary).buttonStyle(.plain).disabled(busy)
                Button("Commands…") { showingCommands = true }
                    .font(.system(size: 12)).foregroundStyle(.secondary).buttonStyle(.plain)
            }
            HStack(spacing: 12) {
                auxToggle("Queue", .queueWorker, busy: busy)
                auxToggle("Scheduler", .scheduleWorker, busy: busy)
                auxToggle("Reverb", .reverbServer, busy: busy)
            }
            HStack(spacing: 12) {
                auxToggle("Vite", .vite, busy: busy)
                auxToggle("Laravel Dev", .laravelDev, busy: busy)
                Button("Configure .env") { Task { await model.configureCompiledEnvironment(for: project) } }
                    .font(.system(size: 12)).foregroundStyle(.secondary).buttonStyle(.plain).disabled(busy)
            }
            HStack(spacing: 12) {
                Button("Use PostgreSQL") { Task { await model.useManagedDatabase("postgres", for: project) } }
                    .font(.system(size: 12)).foregroundStyle(.secondary).buttonStyle(.plain).disabled(busy)
                Button("Use MySQL") { Task { await model.useManagedDatabase("mysql", for: project) } }
                    .font(.system(size: 12)).foregroundStyle(.secondary).buttonStyle(.plain).disabled(busy)
                Button("Use SQLite") { Task { await model.useManagedDatabase("sqlite", for: project) } }
                    .font(.system(size: 12)).foregroundStyle(.secondary).buttonStyle(.plain).disabled(busy)
                Button("Use Valkey") { Task { await model.useManagedRedis(for: project) } }
                    .font(.system(size: 12)).foregroundStyle(.secondary).buttonStyle(.plain).disabled(busy)
            }
            if let detail = model.laravelActionDetails[project.path] {
                Label(detail, systemImage: "info.circle").font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            if let output = model.laravelCommandOutputs[project.path], !output.isEmpty {
                ScrollView([.vertical, .horizontal]) {
                    Text(output).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                }
                .frame(maxHeight: 130)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
                .accessibilityLabel("Command output")
            }
            Text("This app logs mail instead of sending SMTP. Use Logs to read logged mail.").font(.caption2).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $showingCommands) {
            commandsSheet
        }
    }

    private func auxToggle(_ title: String, _ command: ProjectDevProcessCommand, busy: Bool) -> some View {
        let running = model.projectDevProcess(command, for: project)?.state == .running
        return Button(running ? "Stop \(title)" : "Start \(title)") {
            Task {
                if running { await model.stopProjectDevProcess(command, for: project) }
                else { await model.startProjectDevProcess(command, for: project) }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(running ? Color.red : Color.primary)
        .buttonStyle(.plain)
        .disabled(busy || model.projectDevProcessIsBusy(command, for: project))
    }

    @ViewBuilder
    private var commandsSheet: some View {
        let commands = model.laravelCommands[project.path] ?? []
        VStack(alignment: .leading, spacing: 10) {
            Text("Laravel Commands").font(.system(size: 15, weight: .semibold))
            if commands.isEmpty {
                Text("No commands loaded yet.").font(.system(size: 12)).foregroundStyle(.secondary)
                Button("Load Commands") { Task { await model.loadCompiledLaravelCommands(for: project) } }
                    .font(.system(size: 12)).buttonStyle(.plain)
            } else {
                List(commands, id: \.self) { command in
                    Button(command) {
                        Task { await model.runCompiledLaravelCommand(command, for: project) }
                    }
                    .font(.system(size: 12, design: .monospaced)).buttonStyle(.plain)
                }
                .frame(minHeight: 220)
            }
            if let output = model.laravelCommandOutputs[project.path], !output.isEmpty {
                ScrollView {
                    Text(output).font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
            }
            HStack {
                Spacer()
                Button("Load Commands") { Task { await model.loadCompiledLaravelCommands(for: project) } }
                    .font(.system(size: 12)).buttonStyle(.plain)
                Button("Close") { showingCommands = false }
                    .font(.system(size: 12, weight: .semibold)).buttonStyle(.plain)
            }
        }
        .padding(20)
        .frame(width: 480)
        .task { if commands.isEmpty { await model.loadCompiledLaravelCommands(for: project) } }
    }
}

private struct FrameworkLogo {
    let asset: String
    let color: Color
    let needsDarkModeBacking: Bool
}

private struct FrameworkMark: View {
    let framework: String?
    @Environment(\.colorScheme) private var colorScheme

    private var logo: FrameworkLogo? {
        guard let framework = framework?.lowercased() else { return nil }
        if framework.contains("expo") { return .init(asset: "Framework-expo", color: Color(hex: 0x1C2024), needsDarkModeBacking: true) }
        if framework.contains("react") { return .init(asset: "Framework-react", color: Color(hex: 0x61DAFB), needsDarkModeBacking: false) }
        if framework.contains("laravel") { return .init(asset: "Framework-laravel", color: Color(hex: 0xFF2D20), needsDarkModeBacking: false) }
        if framework.contains("next") { return .init(asset: "Framework-nextdotjs", color: Color(hex: 0x000000), needsDarkModeBacking: true) }
        if framework.contains("wordpress") { return .init(asset: "Framework-wordpress", color: Color(hex: 0x21759B), needsDarkModeBacking: false) }
        if framework.contains("symfony") { return .init(asset: "Framework-symfony", color: Color(hex: 0x000000), needsDarkModeBacking: true) }
        if framework.contains("drupal") { return .init(asset: "Framework-drupal", color: Color(hex: 0x0678BE), needsDarkModeBacking: false) }
        if framework.contains("magento") { return nil }
        if framework.contains("nuxt") { return .init(asset: "Framework-nuxt", color: Color(hex: 0x00DC82), needsDarkModeBacking: false) }
        if framework.contains("svelte") { return .init(asset: "Framework-svelte", color: Color(hex: 0xFF3E00), needsDarkModeBacking: false) }
        if framework.contains("astro") { return .init(asset: "Framework-astro", color: Color(hex: 0xBC52EE), needsDarkModeBacking: false) }
        if framework.contains("vue") { return .init(asset: "Framework-vuedotjs", color: Color(hex: 0x4FC08D), needsDarkModeBacking: false) }
        if framework.contains("angular") { return .init(asset: "Framework-angular", color: Color(hex: 0x0F0F11), needsDarkModeBacking: true) }
        return nil
    }

    var body: some View {
        if let logo, NSImage(named: logo.asset) != nil {
            Image(logo.asset)
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .padding(2)
                .foregroundStyle(colorScheme == .dark && logo.needsDarkModeBacking ? Color(hex: 0xF2F3F5) : logo.color)
                .background {
                    if colorScheme == .dark && logo.needsDarkModeBacking {
                        Circle().fill(Color.white.opacity(0.10))
                    }
                }
        } else {
            Image(systemName: "globe.desk")
                .resizable().scaledToFit().padding(3)
                .foregroundStyle(.secondary)
        }
    }
}
