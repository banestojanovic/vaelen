import SwiftUI
import VaelenIPC
import VaelenCore

private enum WorkspaceSection: String, CaseIterable, Hashable, Identifiable {
    case projects = "Projects"
    case mail = "Mail"
    case logs = "Logs"
    case databases = "Databases"
    case services = "Services"

    var id: String { rawValue }
    var symbol: String {
        switch self {
        case .projects: "folder"
        case .mail: "envelope"
        case .logs: "doc.text.magnifyingglass"
        case .databases: "cylinder.split.1x2"
        case .services: "server.rack"
        }
    }
}

struct WorkspaceWindow: View {
    let model: AppModel
    @State private var selection: WorkspaceSection = .projects
    @State private var selectedProjectPath: String?
    @State private var isLaravelWizardPresented = false
    @Environment(\.colorScheme) private var colorScheme

    private var mailUnreadDotVisible: Bool { (model.mailUnreadCount ?? 0) > 0 }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                Color.clear.frame(height: 52)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(WorkspaceSection.allCases) { section in
                        WorkspaceNavRow(section: section, isSelected: selection == section, showsUnreadDot: section == .mail && mailUnreadDotVisible) {
                            selection = section
                        }
                    }
                }
                .padding(.horizontal, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                Spacer(minLength: 0)
            }
            .frame(width: 216)
            .frame(maxHeight: .infinity)
            .background(VaelenUI.sidebarFill(for: colorScheme))
            Rectangle().fill(VaelenUI.separator(for: colorScheme)).frame(width: 0.5)
            Group {
                switch selection {
                case .projects:
                    projects
                case .mail:
                    MailWorkspaceView(model: model)
                case .logs:
                    ManagedLogsWindow(model: model.managedLogViewer, showsCompactHeader: true)
                case .databases:
                    databases
                case .services:
                    ServicesWorkspaceView(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(VaelenUI.windowBackground(for: colorScheme))
        .background(WorkspaceWindowChrome())
        .frame(minWidth: 850, minHeight: 560)
        .sheet(isPresented: $isLaravelWizardPresented) {
            LaravelProjectWizard(model: model)
        }
        .task {
            if model.isSettingsFixture, model.settingsFixtureWorkspaceSection?.lowercased() == "logs" {
                let viewer = model.managedLogViewer
                await viewer.refresh()
                await viewer.selectLineCount(500)
                viewer.setFollowing(true)
                if let atlas = model.projects.first(where: { $0.name == "Atlas" }) {
                    await viewer.selectProject(path: atlas.path)
                    if let entry = viewer.catalog.first(where: { $0.projectPath == atlas.path }) {
                        await viewer.select(id: entry.id)
                    }
                }
            }
        }
        .onAppear {
            model.startMonitoring()
            if let fixtureSection = model.settingsFixtureWorkspaceSection,
               let section = WorkspaceSection.allCases.first(where: { $0.rawValue.lowercased() == fixtureSection.lowercased() }) {
                selection = section
            }
            if model.settingsFixtureWorkspaceWizard { isLaravelWizardPresented = true }
            if let fixtureProject = model.settingsFixtureWorkspaceProject {
                selectedProjectPath = model.projects.first { $0.name.localizedCaseInsensitiveCompare(fixtureProject) == .orderedSame || $0.path == fixtureProject }?.path
            }
            if model.workspaceMailRequested {
                selection = .mail
                model.workspaceMailRequested = false
            }
        }
        .onChange(of: model.workspaceMailRequested) { _, requested in
            if requested {
                selection = .mail
                model.workspaceMailRequested = false
            }
        }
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
            if let selected = projects.first(where: { $0.path == selectedProjectPath }) {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Button { selectedProjectPath = nil } label: {
                            Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Back to projects")
                        Text(selected.name).font(.system(size: 15, weight: .semibold))
                        Spacer()
                    }
                    .padding(.horizontal, 20).frame(height: 52)
                    SettingsPageScroll {
                        ProjectSelectedDetail(project: selected, model: model)
                    }
                }
                .task(id: selected.path) {
                    await model.refreshProjectDevProcesses([selected], includeStopped: true)
                    await model.refreshCompiledSite(for: selected)
                }
            } else {
                projectsList(projects)
                    .task(id: projects.map(\.path).joined(separator: "\u{0}")) {
                        await model.refreshProjectDevProcesses(projects, includeStopped: true)
                        while !Task.isCancelled {
                            if model.hasActiveProjectDevProcesses(in: projects) {
                                await model.refreshProjectDevProcesses(projects)
                            }
                            await model.refreshCompiledSites(projects)
                            try? await Task.sleep(for: .seconds(1))
                        }
                    }
            }
        }
    }

    @ViewBuilder
    private func projectsList(_ projects: [ProjectWire]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if !projects.isEmpty {
                HStack(spacing: 8) {
                    Text("Projects").font(.system(size: 15, weight: .semibold))
                    Spacer()
                    Menu {
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                        Divider()
                        Button("Add Folder…", systemImage: "folder.badge.plus") {
                            if let path = chooseDirectory(title: "Add Folder", prompt: "Park Folder") { Task { await model.parkFolder(at: path) } }
                        }
                        .disabled(model.relationshipMutationInFlight)
                        Button("Link Project…", systemImage: "link.badge.plus") {
                            if let path = chooseDirectory(title: "Link Folder", prompt: "Link Project") { Task { await model.linkProject(at: path) } }
                        }
                        .disabled(model.relationshipMutationInFlight)
                        Button("New Laravel Project") { isLaravelWizardPresented = true }
                            .disabled(model.relationshipMutationInFlight)
                    } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 28, height: 28) }
                    .menuStyle(.borderlessButton)
                    .tint(.secondary)
                    .accessibilityLabel("Project actions")
                }
                .padding(.horizontal, 20).frame(height: 40)
            }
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
                    Button("New Laravel Project") { isLaravelWizardPresented = true }
                        .buttonStyle(SettingsPlainButtonStyle())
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
            } else {
                SettingsPageScroll {
                    ForEach(Self.frameworkGroups(in: projects), id: \.title) { group in
                        SettingsGroup(group.title) {
                            ForEach(Array(group.projects.enumerated()), id: \.element.path) { index, project in
                                projectRow(project, showsDivider: index > 0)
                            }
                        }
                    }
                    SettingsInsetCard {
                        VStack(spacing: 0) {
                            addProjectRow("Link Project…") {
                                if let path = chooseDirectory(title: "Link Folder", prompt: "Link Project") { Task { await model.linkProject(at: path) } }
                            }
                            Rectangle().fill(VaelenUI.separator(for: colorScheme).opacity(0.6)).frame(height: 0.5).padding(.leading, 12)
                            addProjectRow("New Laravel Project") { isLaravelWizardPresented = true }
                        }
                    }
                }
            }
        }
    }

    private func projectRow(_ project: ProjectWire, showsDivider: Bool) -> some View {
        let report = model.projectReports.first { $0.identity.path == project.path }
        let routes = routesForProject(project, report: report, configured: model.configuredRoutes)
        let running = model.projectLifecycleState(for: project).plan?.state == .satisfied
        let chips = projectChips(project, report: report)
        return SettingsRow(project.name, detail: "\(displayPath(project.path)) · \(routes?.first.map { "https://\($0.route.hostname)" } ?? "No route")", leading: AnyView(
            SettingsSiteTile(letter: settingsFrameworkInitial(project.detectedFramework), color: settingsFrameworkColor(project.detectedFramework), size: 20)
        ), control: {
            if model.projectSiteErrors[project.path] != nil {
                Text("Site error").font(.system(size: 11, weight: .medium)).foregroundStyle(.orange)
                    .padding(.horizontal, 7).frame(height: 20)
                    .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            HStack(spacing: 4) {
                ForEach(chips, id: \.self) { chip in
                    Text(chip).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                }
            }
            Circle().fill(running ? Color.green : Color.secondary).frame(width: 7, height: 7)
            Text(running ? "Running" : "Stopped").font(.system(size: 11)).foregroundStyle(.secondary)
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary)
        }, onTitleTap: { selectedProjectPath = project.path })
        .settingsTopDivider(shows: showsDivider)
    }

    private func addProjectRow(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(settingsAccentTint(for: colorScheme))
                    Image(systemName: "plus").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                }.frame(width: 20, height: 20)
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(settingsAccentTint(for: colorScheme))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).frame(height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(model.relationshipMutationInFlight)
        .accessibilityLabel(title)
    }

    private func projectChips(_ project: ProjectWire, report: ProjectEnvironmentReport?) -> [String] {
        var chips: [String] = []
        if let version = report?.observed.php.resolvedVersion ?? report?.observed.php.overrideVersion {
            chips.append("PHP \(version)")
        }
        if let projectID = project.id, let selection = model.nodeSnapshot?.selections.first(where: { $0.projectID.rawValue == projectID }), let version = selection.pinnedVersion {
            let major = String("\(version)").split(separator: ".").first.map(String.init) ?? "\(version)"
            chips.append("Node \(major)")
        }
        if let connection = report?.configured.dbConnection, !connection.isEmpty {
            let key = connection.lowercased()
            chips.append(key == "pgsql" || key == "postgres" || key == "postgresql" ? "PostgreSQL" : key == "mysql" ? "MySQL" : key == "sqlite" ? "SQLite" : connection.capitalized)
        } else if report?.desired.mysql == true {
            chips.append("MySQL")
        }
        return chips
    }

    private static func frameworkTitle(for project: ProjectWire) -> String {
        let framework = (project.detectedFramework ?? "").lowercased()
        if framework.contains("expo") { return "Expo" }
        if framework.contains("laravel") && framework.contains("rust") { return "Laravel Rust" }
        if framework.contains("laravel") && framework.contains("go") { return "Laravel Go" }
        if framework.contains("laravel") { return "Laravel" }
        if framework.contains("wordpress") { return "WordPress" }
        return "Other"
    }

    private static func frameworkGroups(in projects: [ProjectWire]) -> [(title: String, projects: [ProjectWire])] {
        let order = ["Laravel", "Laravel Rust", "Laravel Go", "Expo", "WordPress", "Other"]
        return order.compactMap { title in
            let group = projects.filter { frameworkTitle(for: $0) == title }
            return group.isEmpty ? nil : (title: title, projects: group)
        }
    }
}

private struct WorkspaceNavRow: View {
    let section: WorkspaceSection
    let isSelected: Bool
    var showsUnreadDot = false
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                WorkspaceSidebarIcon(section: section)
                    .frame(width: 20, height: 20)
                Text(section.rawValue).font(.system(size: 13.5, weight: isSelected ? .medium : .regular)).lineLimit(1)
                Spacer(minLength: 2)
                if showsUnreadDot {
                    Circle().fill(Color(red: 0.94, green: 0.25, blue: 0.5)).frame(width: 7, height: 7)
                }
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(isSelected ? VaelenUI.strongFill(for: colorScheme) : .clear, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
    }
}

private struct WorkspaceSidebarIcon: View {
    let section: WorkspaceSection

    var body: some View {
        GeometryReader { proxy in
            let scale = proxy.size.width / 20
            let style = StrokeStyle(lineWidth: 1.5 * scale, lineCap: .round, lineJoin: .round)
            ZStack {
                ScaledIconPath(section: section).stroke(Color.primary, style: style)
                if section == .services {
                    ScaledIconPath(section: section, dotsOnly: true).fill(Color.primary)
                }
            }
        }
    }
}

private struct ScaledIconPath: Shape {
    let section: WorkspaceSection
    var dotsOnly = false

    func path(in rect: CGRect) -> Path {
        let s = rect.width / 20
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * s + rect.minX, y: y * s + rect.minY) }
        var path = Path()
        switch section {
        case .projects:
            path.move(to: p(2.5, 6))
            path.addArc(center: p(4, 6), radius: 1.5 * s, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false)
            path.addLine(to: p(7.5, 4.5))
            path.addLine(to: p(9.5, 6.5))
            path.addLine(to: p(16, 6.5))
            path.addArc(center: p(16, 8), radius: 1.5 * s, startAngle: .degrees(270), endAngle: .degrees(360), clockwise: true)
            path.addLine(to: p(17.5, 14.5))
            path.addArc(center: p(16, 14.5), radius: 1.5 * s, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: true)
            path.addLine(to: p(4, 16))
            path.addArc(center: p(2.5, 14.5), radius: 1.5 * s, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: true)
            path.closeSubpath()
        case .mail:
            if dotsOnly { break }
            path.addRoundedRect(in: CGRect(x: p(2.5, 4.5).x, y: p(2.5, 4.5).y, width: 15 * s, height: 11 * s), cornerSize: CGSize(width: 2 * s, height: 2 * s))
            path.move(to: p(3, 5.5))
            path.addLine(to: p(10, 11))
            path.addLine(to: p(17, 5.5))
        case .logs:
            if dotsOnly { break }
            for (y, end) in [(4.5, 15.0), (8.5, 15.0), (12.5, 11.0), (16.0, 13.0)] {
                path.move(to: p(5, y))
                path.addLine(to: p(end, y))
            }
        case .databases:
            if dotsOnly { break }
            path.addEllipse(in: CGRect(x: p(4, 2.7).x, y: p(4, 2.7).y, width: 12 * s, height: 4.6 * s))
            path.move(to: p(4, 5))
            path.addLine(to: p(4, 15))
            path.addQuadCurve(to: p(10, 17.3), control: p(4, 17.3))
            path.addQuadCurve(to: p(16, 15), control: p(16, 17.3))
            path.addLine(to: p(16, 5))
            path.move(to: p(4, 10))
            path.addQuadCurve(to: p(10, 12.3), control: p(4, 12.3))
            path.addQuadCurve(to: p(16, 10), control: p(16, 12.3))
        case .services:
            if dotsOnly {
                path.addEllipse(in: CGRect(x: p(5.1, 5.1).x, y: p(5.1, 5.1).y, width: 1.8 * s, height: 1.8 * s))
                path.addEllipse(in: CGRect(x: p(5.1, 13.1).x, y: p(5.1, 13.1).y, width: 1.8 * s, height: 1.8 * s))
            } else {
                path.addRoundedRect(in: CGRect(x: p(3, 3.5).x, y: p(3, 3.5).y, width: 14 * s, height: 5 * s), cornerSize: CGSize(width: 1.6 * s, height: 1.6 * s))
                path.addRoundedRect(in: CGRect(x: p(3, 11.5).x, y: p(3, 11.5).y, width: 14 * s, height: 5 * s), cornerSize: CGSize(width: 1.6 * s, height: 1.6 * s))
            }
        }
        return path
    }
}

private struct WorkspaceWindowChrome: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.observe(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) { context.coordinator.apply(to: nsView) }

    final class Coordinator: NSObject {
        private var observers: [NSObjectProtocol] = []

        func observe(_ view: NSView) {
            DispatchQueue.main.async { [weak view] in view.map(Coordinator.apply) }
            observers.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
                DispatchQueue.main.async { [weak view] in view.map(Coordinator.apply) }
            })
        }

        func apply(to view: NSView) { Self.apply(to: view) }

        static func apply(to view: NSView) {
            guard let window = view.window else { return }
            window.styleMask.insert(.titled)
            window.styleMask.insert(.fullSizeContentView)
            window.styleMask.remove(.unifiedTitleAndToolbar)
            window.titleVisibility = .hidden
            window.titlebarAppearsTransparent = true
            window.titlebarSeparatorStyle = .none
            window.toolbar = nil
            if objc_getAssociatedObject(window, &positionedControlsKey) == nil {
                let shifts: [(NSWindow.ButtonType, CGFloat)] = [(.closeButton, 12), (.miniaturizeButton, 9), (.zoomButton, 6)]
                for (buttonType, shiftX) in shifts {
                    guard let button = window.standardWindowButton(buttonType) else { continue }
                    var frame = button.frame
                    frame.origin.x += shiftX
                    frame.origin.y -= 12
                    button.setFrameOrigin(frame.origin)
                }
                objc_setAssociatedObject(window, &positionedControlsKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            }
        }

        nonisolated(unsafe) private static var positionedControlsKey: UInt8 = 0

        deinit {
            observers.forEach { NotificationCenter.default.removeObserver($0) }
        }
    }
}
