import SwiftUI
import AppKit
import VaelenCore
import VaelenIPC

func settingsAccentTint(for scheme: ColorScheme) -> Color {
    (VaelenAccent(rawValue: UserDefaults.standard.string(forKey: "dev.vaelen.settings.accent") ?? "daybreak") ?? .daybreak).deepTint(for: scheme)
}

struct SettingsPageScroll<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                content
            }
            .frame(maxWidth: 620, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .padding(.leading, 20)
            .padding(.trailing, 28)
            .padding(.top, 4)
            .padding(.bottom, 32)
        }
    }
}

struct SettingsLead<Trailing: View>: View {
    let glyphColor: Color
    let glyph: String
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    init(glyphColor: Color, glyph: String, title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.glyphColor = glyphColor
        self.glyph = glyph
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text(glyph)
                .font(.system(size: 19, weight: .bold, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(glyphColor, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

struct SettingsLeadIcon<Trailing: View>: View {
    let symbol: String
    let color: Color
    let title: String
    let subtitle: String
    @ViewBuilder var trailing: Trailing

    init(symbol: String, color: Color, title: String, subtitle: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.symbol = symbol
        self.color = color
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background(color, in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 15, weight: .semibold))
                Text(subtitle).font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing
        }
    }
}

enum SettingsBannerTone {
    case accent
    case warn
    case neutral
}

struct SettingsBanner<Trailing: View>: View {
    let tone: SettingsBannerTone
    let symbol: String
    let title: String
    let detail: String
    @ViewBuilder var trailing: Trailing

    init(tone: SettingsBannerTone, symbol: String, title: String, detail: String, @ViewBuilder trailing: () -> Trailing = { EmptyView() }) {
        self.tone = tone
        self.symbol = symbol
        self.title = title
        self.detail = detail
        self.trailing = trailing()
    }

    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color {
        switch tone {
        case .accent: return settingsAccentTint(for: colorScheme)
        case .warn: return Color(hex: 0xC77412)
        case .neutral: return .secondary
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: symbol).font(.system(size: 19, weight: .regular)).foregroundStyle(tint).frame(width: 20, height: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 13, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary).lineSpacing(4.4).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background {
            ZStack {
                RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.045))
                switch tone {
                case .accent:
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill((VaelenAccent(rawValue: UserDefaults.standard.string(forKey: "dev.vaelen.settings.accent") ?? "daybreak") ?? .daybreak).color(for: colorScheme).opacity(0.26))
                case .warn:
                    RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(hex: 0xC77412).opacity(0.12))
                case .neutral:
                    EmptyView()
                }
            }
        }
    }
}

struct SettingsChip: View {
    let text: String
    var accent = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let selectedAccent = VaelenAccent(rawValue: UserDefaults.standard.string(forKey: "dev.vaelen.settings.accent") ?? "daybreak") ?? .daybreak
        Text(text)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(accent ? Color.primary : Color.secondary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 7)
            .frame(height: 20)
            .background(accent ? selectedAccent.color(for: colorScheme).opacity(0.4) : Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct SettingsPrimaryButtonStyle: ButtonStyle {
    var height: CGFloat = 24
    var cornerRadius: CGFloat = 6

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        let accent = VaelenAccent(rawValue: UserDefaults.standard.string(forKey: "dev.vaelen.settings.accent") ?? "daybreak") ?? .daybreak
        let scheme: ColorScheme = NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
        return configuration.label
            .font(.system(size: height > 24 ? 13 : 12, weight: .semibold))
            .foregroundStyle(accent.ink)
            .padding(.horizontal, height > 24 ? 14 : 10)
            .frame(height: height)
            .fixedSize(horizontal: true, vertical: false)
            .background {
                if let gradient = accent.fill(for: scheme) {
                    gradient
                } else {
                    accent.color(for: scheme)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(configuration.isPressed ? 0.84 : isEnabled ? 1 : 0.45)
    }
}

struct SettingsBorderedButtonStyle: ButtonStyle {
    var height: CGFloat = 24
    var cornerRadius: CGFloat = 6
    var fillsWidth: Bool = false

    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: height >= 28 ? 13 : 12, weight: .medium))
            .padding(.horizontal, height >= 28 ? 14 : 10)
            .frame(maxWidth: fillsWidth ? .infinity : nil)
            .frame(height: height)
            .fixedSize(horizontal: !fillsWidth, vertical: false)
            .background(Color.primary.opacity(configuration.isPressed ? 0.12 : 0.075), in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .opacity(isEnabled ? 1 : 0.45)
    }
}

struct SettingsPlainButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        PlainButtonLabel(configuration: configuration, isEnabled: isEnabled)
    }

    private struct PlainButtonLabel: View {
        let configuration: Configuration
        let isEnabled: Bool
        @State private var hovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .fixedSize(horizontal: true, vertical: false)
                .background(Color.primary.opacity(configuration.isPressed ? 0.12 : hovered ? 0.075 : 0), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .opacity(isEnabled ? 1 : 0.45)
                .onHover { hovered = $0 }
        }
    }
}

struct SettingsRichRow<Detail: View, Control: View>: View {
    let title: String
    let symbol: String?
    let leading: AnyView?
    let onTitleTap: (() -> Void)?
    @ViewBuilder var detail: Detail
    @ViewBuilder var control: Control

    init(_ title: String, symbol: String? = nil, leading: AnyView? = nil, @ViewBuilder detail: () -> Detail = { EmptyView() }, @ViewBuilder control: () -> Control = { EmptyView() }, onTitleTap: (() -> Void)? = nil) {
        self.title = title
        self.symbol = symbol
        self.leading = leading
        self.onTitleTap = onTitleTap
        self.detail = detail()
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 12) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 13, weight: .medium)).foregroundStyle(Color.accentColor)
                    .frame(width: 28, height: 28).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            }
            if let leading { leading }
            VStack(alignment: .leading, spacing: 2) {
                if let onTitleTap {
                    Button(action: onTitleTap) {
                        Text(title).font(.system(size: 13, weight: .medium)).frame(height: 16.25)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Shows details")
                } else {
                    Text(title).font(.system(size: 13, weight: .medium)).frame(height: 16.25)
                }
                detail.frame(minHeight: 14.85)
            }
            Spacer(minLength: 12)
            control
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }
}

func settingsDetailText(_ text: String) -> some View {
    Text(text).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
}

func settingsHeaderDetail(_ text: String) -> some View {
    Text(text).font(.system(size: 11)).foregroundStyle(.secondary)
}

func settingsStatusDot(color: Color) -> some View {
    Circle().fill(color).frame(width: 8, height: 8)
}

struct SettingsPrototypeStepper: View {
    @Binding var value: Int
    let step: Int
    let range: ClosedRange<Int>
    let suffix: String
    var disabled = false
    var onChange: ((Int) -> Void)? = nil

    private func bump(_ delta: Int) {
        let next = min(max(value + delta, range.lowerBound), range.upperBound)
        guard next != value else { return }
        value = next
        onChange?(next)
    }

    var body: some View {
        HStack(spacing: 2) {
            Button { bump(-step) } label: {
                Image(systemName: "minus").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .disabled(disabled || value <= range.lowerBound)
            Text("\(value)\(suffix)")
                .font(.system(size: 12, weight: .medium))
                .monospacedDigit()
                .frame(minWidth: 76).frame(height: 24)
                .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            Button { bump(step) } label: {
                Image(systemName: "plus").font(.system(size: 11, weight: .semibold)).frame(width: 22, height: 24)
            }
            .buttonStyle(.plain)
            .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .disabled(disabled || value >= range.upperBound)
        }
        .foregroundStyle(.primary)
        .disabled(disabled)
    }
}

struct SettingsFieldPill<Content: View>: View {
    var minWidth: CGFloat = 64
    @ViewBuilder var content: Content

    init(minWidth: CGFloat = 64, @ViewBuilder content: () -> Content) {
        self.minWidth = minWidth
        self.content = content()
    }

    var body: some View {
        content
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 8)
            .frame(minWidth: minWidth, alignment: .trailing).frame(height: 24)
            .background(Color.primary.opacity(0.075), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

struct SettingsCopyButton: View {
    let value: String
    let title: String
    var iconSize: CGFloat = 28
    @State private var copied = false

    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            Group {
                if copied {
                    Image(systemName: "checkmark").font(.system(size: 13, weight: .medium)).foregroundStyle(VaelenUI.running)
                } else {
                    SettingsCopyGlyph(size: 19)
                }
            }
            .frame(width: iconSize, height: iconSize)
        }
        .buttonStyle(.plain)
        .help("Copy \(title)")
        .accessibilityLabel("Copy \(title)")
    }
}

func settingsFrameworkColor(_ framework: String?) -> Color {
    let value = (framework ?? "").lowercased()
    if value.contains("statamic") { return Color(hex: 0x7A5AF0) }
    if value.contains("laravel rust") || value.contains("rust") { return Color(hex: 0xC4572A) }
    if value.contains("laravel go") || value == "go" { return Color(hex: 0x2A9CC4) }
    if value.contains("laravel") { return Color(hex: 0xE9533C) }
    if value.contains("next") { return Color(hex: 0x1F2430) }
    if value.contains("react") { return Color(hex: 0x1682A4) }
    if value.contains("wordpress") { return Color(hex: 0x21759B) }
    if value.contains("vue") { return Color(hex: 0x42A27A) }
    return Color(hex: 0x777982)
}

func settingsFrameworkInitial(_ framework: String?) -> String {
    let value = (framework ?? "").lowercased()
    if value.contains("laravel rust") || value.contains("rust") { return "R" }
    if value.contains("laravel go") || value == "go" { return "G" }
    if value.contains("laravel") { return "L" }
    return String((framework ?? "?").first ?? "?").uppercased()
}

struct SettingsSiteTile: View {
    let letter: String
    let color: Color
    var size: CGFloat = 28

    var body: some View {
        Text(letter)
            .font(.system(size: size == 44 ? 17 : 12, weight: .bold, design: .rounded))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(color, in: RoundedRectangle(cornerRadius: size == 44 ? 11 : 7, style: .continuous))
            .accessibilityHidden(true)
    }
}

struct SitesSettingsPage: View {
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @AppStorage("dev.vaelen.settings.sitesSecureHTTPS") private var secureHTTPS = true
    @AppStorage("dev.vaelen.settings.sitesDefaultPHP") private var defaultPHPFamily = ""
    @AppStorage("dev.vaelen.settings.sitesDefaultNode") private var defaultNodeVersion = ""
    @State private var folderToRemove: ParkedPathWire?
    @State private var projectToUnlink: ProjectWire?
    @State private var selectedLinkedProjectPath: String?

    private var folderColors: [Color] { [Color(hex: 0x4F7CD9), Color(hex: 0x8A63D2), Color(hex: 0x2A9CC4), Color(hex: 0xD97742)] }

    private func discovered(in folder: ParkedPathWire) -> [ProjectWire] {
        model.projects.filter { $0.registration != "linked" && $0.path.hasPrefix(folder.path + "/") }
    }

    private func linkedHost(_ project: ProjectWire) -> String {
        if let route = model.configuredRoutes?.first(where: { $0.projectPath == project.path }) { return route.route.hostname }
        return "\(project.name.lowercased()).test"
    }

    private var phpFamilies: [String] {
        var seen: [String] = []
        for runtime in (model.phpCatalog?.installedVersions ?? []).sorted(by: { ($0.version) > ($1.version) }) {
            let family = runtime.series ?? String(runtime.version.split(separator: ".").prefix(2).joined(separator: "."))
            if !seen.contains(family) { seen.append(family) }
        }
        return seen
    }

    private var resolvedDefaultPHP: String {
        if !defaultPHPFamily.isEmpty, phpFamilies.contains(defaultPHPFamily) { return defaultPHPFamily }
        return model.phpCatalog?.installedVersions.first(where: { $0.isDefault })?.series ?? phpFamilies.first ?? ""
    }

    private var nodeVersions: [String] {
        (model.nodeSnapshot?.installedPackages ?? []).map { $0.version.description }.sorted(by: >)
    }

    private var resolvedDefaultNode: String {
        if !defaultNodeVersion.isEmpty, nodeVersions.contains(defaultNodeVersion) { return defaultNodeVersion }
        return nodeVersions.first ?? ""
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Sites", subtitle: "Your workspaces, runtime choices, and local sites.")
            SettingsPageScroll {
                SettingsLeadIcon(symbol: "globe", color: Color(hex: 0x4F7CD9), title: "\(model.projects.count) sites", subtitle: "Vaelen serves every project inside a folder you add, plus single folders you link. Each one opens at https://name.test.")
                SettingsGroup( "Folders", footnote: "Removing a folder stops serving its sites. Your files are never touched.") {
                    ForEach(Array(model.parkedFolders.enumerated()), id: \.element.id) { index, folder in
                        folderRow(folder, color: folderColors[index % folderColors.count], showsDivider: index > 0)
                    }
                    addRow(title: "Add Folder…", showsDivider: !model.parkedFolders.isEmpty) {
                        if let path = chooseDirectory(title: "Add Folder", prompt: "Park Folder") { Task { await model.parkFolder(at: path) } }
                    }
                }
                SettingsGroup( "Linked folders", footnote: "For a project that lives outside your folders.") {
                    ForEach(Array(model.linkedProjects.enumerated()), id: \.element.id) { index, project in
                        linkedRow(project, showsDivider: index > 0)
                    }
                    addRow(title: "Link Folder…", showsDivider: !model.linkedProjects.isEmpty) {
                        if let path = chooseDirectory(title: "Link Folder", prompt: "Link Project") { Task { await model.linkProject(at: path) } }
                    }
                }
                if let selected = model.linkedProjects.first(where: { $0.path == selectedLinkedProjectPath }) {
                    ProjectSelectedDetail(project: selected, model: model)
                }
                SettingsGroup( "New sites") {
                    SettingsRow("Secure with HTTPS", detail: "New sites open at https://name.test.") {
                        Toggle("", isOn: $secureHTTPS).toggleStyle(SettingsPrototypeToggleStyle()).labelsHidden().accessibilityLabel("Secure with HTTPS")
                    }
                    SettingsRow("Default PHP", detail: "Sites without a version file use this.") {
                        SettingsPopup(value: Binding(get: { resolvedDefaultPHP }, set: { defaultPHPFamily = $0 }), options: phpFamilies) { value in
                            Text(value.isEmpty ? "—" : value)
                        }
                        .disabled(phpFamilies.isEmpty)
                    }
                    .settingsTopDivider()
                    SettingsRow("Default Node") {
                        SettingsPopup(value: Binding(get: { resolvedDefaultNode }, set: { defaultNodeVersion = $0 }), options: nodeVersions) { value in
                            Text(value.isEmpty ? "—" : value.split(separator: ".").prefix(2).joined(separator: "."))
                        }
                        .disabled(nodeVersions.isEmpty)
                    }
                    .settingsTopDivider()
                }
                SettingsBanner(tone: .neutral, symbol: "info.circle", title: "Looking for a site’s own settings?", detail: "PHP version, .env, processes, Tinker and sharing for each site are in the Workspace.") {
                    Button("Open Workspace") { SettingsWindowActivation.openWorkspace { openWindow(id: "workspace") } }
                        .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                }
            }
        }
        .confirmationDialog("Remove folder?", isPresented: Binding(get: { folderToRemove != nil }, set: { if !$0 { folderToRemove = nil } }), titleVisibility: .visible) {
            if let folderToRemove {
                Button("Remove Folder", role: .destructive) { Task { await model.removeParkedFolder(folderToRemove) }; self.folderToRemove = nil }.settingsDestructiveTint()
                Button("Cancel", role: .cancel) { self.folderToRemove = nil }
            }
        } message: {
            Text("Vaelen stops serving this folder's sites. Your files are never touched.")
        }
        .confirmationDialog("Unlink project?", isPresented: Binding(get: { projectToUnlink != nil }, set: { if !$0 { projectToUnlink = nil } }), titleVisibility: .visible) {
            if let projectToUnlink {
                Button("Unlink", role: .destructive) { Task { await model.unlinkProject(projectToUnlink) }; self.projectToUnlink = nil }.settingsDestructiveTint()
                Button("Cancel", role: .cancel) { self.projectToUnlink = nil }
            }
        } message: {
            Text("The project folder and its files are not changed. Vaelen stops serving it.")
        }
    }

    @ViewBuilder private func folderRow(_ folder: ParkedPathWire, color: Color, showsDivider: Bool = false) -> some View {
        let projects = discovered(in: folder)
        SettingsRow(URL(fileURLWithPath: folder.path).lastPathComponent, detail: displayPath(folder.path), leading: AnyView(
            Image(systemName: "folder").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                .frame(width: 28, height: 28).background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        )) {
            HStack(spacing: 6) {
                if !projects.isEmpty {
                    HStack(spacing: -5) {
                        ForEach(Array(projects.prefix(3).enumerated()), id: \.element.id) { _, project in
                            SettingsSiteTile(letter: settingsFrameworkInitial(project.detectedFramework), color: settingsFrameworkColor(project.detectedFramework), size: 20)
                                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2))
                        }
                    }
                    if projects.count > 3 {
                        Text("+\(projects.count - 3)").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    }
                }
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: folder.path, isDirectory: true)]) }
                    .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                Button { folderToRemove = folder } label: {
                    Image(systemName: "minus").font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Remove \(URL(fileURLWithPath: folder.path).lastPathComponent) folder")
            }
        }
        .settingsTopDivider(inset: 52, shows: showsDivider)
    }

    @ViewBuilder private func linkedRow(_ project: ProjectWire, showsDivider: Bool = false) -> some View {
        SettingsRow(project.name, detail: project.availability != PathAvailability.available.rawValue ? "\(displayPath(project.path)) · Folder missing" : "\(displayPath(project.path)) → \(linkedHost(project))", leading: AnyView(
            SettingsSiteTile(letter: settingsFrameworkInitial(project.detectedFramework), color: settingsFrameworkColor(project.detectedFramework))
        ), control: {
            HStack(spacing: 6) {
                Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: project.path, isDirectory: true)]) }
                    .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                Button("Unlink…") { projectToUnlink = project }
                    .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            }
        }, onTitleTap: { selectedLinkedProjectPath = selectedLinkedProjectPath == project.path ? nil : project.path })
        .settingsTopDivider(inset: 52, shows: showsDivider)
    }

    @ViewBuilder private func addRow(title: String, showsDivider: Bool = false, action: @escaping () -> Void) -> some View {
        let accent = settingsAccentTint(for: colorScheme)
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: "plus").font(.system(size: 13, weight: .semibold)).foregroundStyle(accent)
                    .frame(width: 28, height: 28).background(accent.opacity(0.34), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(accent)
                Spacer(minLength: 12)
            }
            .padding(.horizontal, 12).padding(.vertical, 10).frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .settingsTopDivider(inset: 52, shows: showsDivider)
    }
}

struct NodeSettingsPage: View {
    let model: AppModel
    @AppStorage("dev.vaelen.settings.sitesDefaultNode") private var defaultNodeVersion = ""
    @AppStorage("dev.vaelen.settings.nodeCorepack") private var corepackEnabled = true

    private var installed: [NodePackageIdentity] {
        (model.nodeSnapshot?.installedPackages ?? []).sorted { $0.version.description > $1.version.description }
    }

    private var available: [NodeRelease] {
        let installedVersions = Set(installed.map { $0.version })
        return (model.nodeSnapshot?.releases ?? []).filter { !installedVersions.contains($0.version) }.sorted { $0.version.description > $1.version.description }
    }

    private var resolvedDefault: String {
        if !defaultNodeVersion.isEmpty, installed.contains(where: { $0.version.description == defaultNodeVersion }) { return defaultNodeVersion }
        return model.nodeSnapshot?.installedPackage?.version.description ?? installed.first?.version.description ?? ""
    }

    private func siteCount(for version: String) -> Int {
        guard let selections = model.nodeSnapshot?.selections else { return 0 }
        return selections.filter { $0.pinnedVersion?.description == version }.count
    }

    private func channelChip(for version: String) -> String {
        let major = Int(version.split(separator: ".").first ?? "") ?? 0
        return major % 2 == 0 ? "LTS" : "Current"
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Node", subtitle: "Node versions for Node and Laravel Breeze sites.")
            SettingsPageScroll {
                if let error = model.nodeError {
                    SettingsBanner(tone: .warn, symbol: "exclamationmark.triangle", title: "Node needs attention", detail: error)
                }
                SettingsGroup("Versions", headerTrailing: { settingsHeaderDetail("Apple Silicon") }) {
                    ForEach(Array(installed.enumerated()), id: \.element.version) { index, package in
                        let version = package.version.description
                        let isDefault = version == resolvedDefault
                        SettingsRichRow("Node \(version)", detail: {
                            HStack(spacing: 6) {
                                SettingsChip(text: channelChip(for: version), accent: isDefault)
                                Text(isDefault ? "Default · \(siteCount(for: version)) site\(siteCount(for: version) == 1 ? "" : "s")" : "\(siteCount(for: version)) site\(siteCount(for: version) == 1 ? "" : "s")")
                                    .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }) {
                            if isDefault {
                                Button("Remove…") { }
                                    .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                            } else {
                                Button("Make Default") { defaultNodeVersion = version }
                                    .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                            }
                        }
                        .settingsTopDivider(shows: index > 0)
                    }
                    ForEach(Array(available.enumerated()), id: \.element.version) { index, release in
                        SettingsRichRow("Node \(release.version)", detail: {
                            settingsDetailText(channelChip(for: release.version.description))
                        }) {
                            Button("Install") { Task { await model.installNodeVersion(release.version) } }
                                .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                                .disabled(model.isSettingsFixture)
                        }
                        .settingsTopDivider(shows: !installed.isEmpty || index > 0)
                    }
                    if installed.isEmpty && available.isEmpty {
                        SettingsRow("Node unavailable", detail: model.nodeError ?? "No managed Node versions were reported.") {
                            Button("Retry") { Task { await model.refreshNodeSelections() } }
                                .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                        }
                    }
                }
                SettingsGroup("Package managers") {
                    SettingsRow("Corepack", detail: "Use the pnpm or yarn version a project pins.") {
                        Toggle("", isOn: $corepackEnabled).toggleStyle(SettingsPrototypeToggleStyle()).labelsHidden().accessibilityLabel("Corepack")
                    }
                    SettingsRow("npm") {
                        SettingsFieldPill(minWidth: 64) { Text(npmVersion) }
                    }
                    .settingsTopDivider()
                    SettingsRow("pnpm") {
                        SettingsFieldPill(minWidth: 64) { Text(model.isSettingsFixture ? "9.14.2" : "Managed by Vaelen") }
                    }
                    .settingsTopDivider()
                }
            }
        }
        .task { await model.refreshNodeSelections() }
    }

    private var npmVersion: String {
        guard let resolved = installed.first(where: { $0.version.description == resolvedDefault }),
              let release = model.nodeSnapshot?.releases.first(where: { $0.version == resolved.version }) else {
            return "—"
        }
        return release.npmVersion
    }
}

struct CompiledReclaimSheet: View {
    let title: String
    let items: [CompiledReclaimItem]
    let busy: Bool
    let onCancel: () -> Void
    let onConfirm: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.system(size: 16, weight: .semibold))
            Text("Only stopped projects are cleaned. Vaelen removes exactly the items listed here.").font(.system(size: 12)).foregroundStyle(.secondary)
            if items.isEmpty {
                Text("Nothing to reclaim yet.").font(.system(size: 12)).foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(items, id: \.id) { item in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(item.title).font(.system(size: 13, weight: .medium))
                                    Spacer()
                                    Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file)).font(.system(size: 12)).foregroundStyle(.secondary)
                                }
                                Text(item.detail).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                            }
                        }
                    }
                }
                .frame(maxHeight: 260)
                HStack {
                    Text("Total").font(.system(size: 12, weight: .medium))
                    Spacer()
                    Text(ByteCountFormatter.string(fromByteCount: items.reduce(Int64(0)) { $0 + $1.bytes }, countStyle: .file)).font(.system(size: 12, weight: .semibold))
                }
            }
            HStack {
                Spacer()
                Button("Cancel", action: onCancel).buttonStyle(SettingsBorderedButtonStyle())
                Button("Reclaim", action: onConfirm)
                    .buttonStyle(SettingsBorderedButtonStyle())
                    .disabled(items.isEmpty || busy)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

struct RustSettingsPage: View {
    let model: AppModel
    @AppStorage("dev.vaelen.settings.rustRebuildOnSave") private var rebuildOnSave = true
    @State private var showingReclaim = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Rust", subtitle: "Toolchains for Rust sites, managed by Vaelen.")
            SettingsPageScroll {
                SettingsGroup("Versions", footnote: "Vaelen installs its own toolchain. Your rustup is never changed.", headerTrailing: { settingsHeaderDetail("Apple Silicon") }) {
                    if let snapshot = model.rustToolchainSnapshot {
                        if snapshot.installed.isEmpty {
                            SettingsRichRow("No toolchain installed", detail: { settingsDetailText("Install one to build Rust sites") }) { EmptyView() }
                        }
                        ForEach(Array(snapshot.installed.enumerated()), id: \.element) { index, version in
                            SettingsRichRow("Rust \(version)", detail: {
                                HStack(spacing: 6) {
                                    if snapshot.defaultVersion == version { SettingsChip(text: "default", accent: true) }
                                    Text("Installed by Vaelen").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }) {
                                HStack(spacing: 10) {
                                    if snapshot.defaultVersion != version {
                                        Button("Make default") { Task { await model.setDefaultRustToolchain(version) } }
                                            .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary).disabled(model.rustToolchainBusy)
                                    }
                                    Button("Remove…") { Task { await model.removeRustToolchain(version) } }
                                        .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary).disabled(model.rustToolchainBusy)
                                }
                            }
                            .settingsTopDivider(shows: index > 0)
                        }
                        ForEach(Array(snapshot.available.filter { !snapshot.installed.contains($0) }.enumerated()), id: \.element) { index, version in
                            SettingsRichRow("Rust \(version)", detail: { settingsDetailText("Available") }) {
                                Button("Install") { Task { await model.installRustToolchain(version) } }
                                    .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary).disabled(model.rustToolchainBusy)
                            }
                            .settingsTopDivider(shows: index > 0 || !snapshot.installed.isEmpty)
                        }
                        if let detail = snapshot.detail {
                            Label(detail, systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                                .padding(.top, 8)
                        }
                    } else {
                        SettingsRichRow("Loading toolchains…", detail: { settingsDetailText("Checking Vaelen's Rust folder") }) {
                            if model.rustToolchainBusy { ProgressView().controlSize(.small) }
                        }
                    }
                }
                SettingsGroup("Builds", footnote: "Reclaim only cleans stopped projects and lists what it removes first.") {
                    SettingsRow("Rebuild on save", detail: "The previous build keeps serving until the new one is ready.") {
                        Toggle("", isOn: $rebuildOnSave).toggleStyle(SettingsPrototypeToggleStyle()).labelsHidden().accessibilityLabel("Rebuild on save")
                    }
                    SettingsRow("Shared build cache", detail: model.rustToolchainSnapshot?.cacheSizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Unknown") {
                        Button("Reclaim…") {
                            Task {
                                await model.previewRustReclaim()
                                showingReclaim = true
                            }
                        }
                        .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary).disabled(model.rustToolchainBusy)
                    }
                    .settingsTopDivider()
                }
            }
        }
        .task { await model.refreshRustToolchain() }
        .sheet(isPresented: $showingReclaim) {
            CompiledReclaimSheet(title: "Reclaim Rust build space", items: model.rustReclaimItems, busy: model.rustToolchainBusy, onCancel: { showingReclaim = false }) {
                Task {
                    await model.performRustReclaim()
                    showingReclaim = false
                }
            }
        }
    }
}

struct GoSettingsPage: View {
    let model: AppModel
    @AppStorage("dev.vaelen.settings.goRebuildOnSave") private var rebuildOnSave = true
    @State private var showingReclaim = false

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Go", subtitle: "Toolchains for Go sites, managed by Vaelen.")
            SettingsPageScroll {
                SettingsGroup("Versions", footnote: "Vaelen installs its own toolchain with its own GOPATH. Your Go install is never changed.", headerTrailing: { settingsHeaderDetail("Apple Silicon") }) {
                    if let snapshot = model.goToolchainSnapshot {
                        if snapshot.installed.isEmpty {
                            SettingsRichRow("No version installed", detail: { settingsDetailText("Install one to build Go sites") }) { EmptyView() }
                        }
                        ForEach(Array(snapshot.installed.enumerated()), id: \.element) { index, version in
                            SettingsRichRow("Go \(version)", detail: {
                                HStack(spacing: 6) {
                                    if snapshot.defaultVersion == version { SettingsChip(text: "default", accent: true) }
                                    Text("Installed by Vaelen").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                                }
                            }) {
                                HStack(spacing: 10) {
                                    if snapshot.defaultVersion != version {
                                        Button("Make default") { Task { await model.setDefaultGoToolchain(version) } }
                                            .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary).disabled(model.goToolchainBusy)
                                    }
                                    Button("Remove…") { Task { await model.removeGoToolchain(version) } }
                                        .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary).disabled(model.goToolchainBusy)
                                }
                            }
                            .settingsTopDivider(shows: index > 0)
                        }
                        ForEach(Array(snapshot.available.filter { !snapshot.installed.contains($0) }.prefix(4).enumerated()), id: \.element) { index, version in
                            SettingsRichRow("Go \(version)", detail: { settingsDetailText("Available") }) {
                                Button("Install") { Task { await model.installGoToolchain(version) } }
                                    .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary).disabled(model.goToolchainBusy)
                            }
                            .settingsTopDivider(shows: index > 0 || !snapshot.installed.isEmpty)
                        }
                        if let detail = snapshot.detail {
                            Label(detail, systemImage: "exclamationmark.triangle")
                                .font(.caption).foregroundStyle(.orange)
                                .padding(.top, 8)
                        }
                    } else {
                        SettingsRichRow("Loading versions…", detail: { settingsDetailText("Checking Vaelen's Go folder") }) {
                            if model.goToolchainBusy { ProgressView().controlSize(.small) }
                        }
                    }
                }
                SettingsGroup("Builds", footnote: "Reclaim only cleans stopped projects and lists what it removes first.") {
                    SettingsRow("Rebuild on save", detail: "The previous build keeps serving until the new one is ready.") {
                        Toggle("", isOn: $rebuildOnSave).toggleStyle(SettingsPrototypeToggleStyle()).labelsHidden().accessibilityLabel("Rebuild on save")
                    }
                    SettingsRow("Build cache", detail: model.goToolchainSnapshot?.cacheSizeBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Unknown") {
                        Button("Reclaim…") {
                            Task {
                                await model.previewGoReclaim()
                                showingReclaim = true
                            }
                        }
                        .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary).disabled(model.goToolchainBusy)
                    }
                    .settingsTopDivider()
                }
            }
        }
        .task { await model.refreshGoToolchain() }
        .sheet(isPresented: $showingReclaim) {
            CompiledReclaimSheet(title: "Reclaim Go build space", items: model.goReclaimItems, busy: model.goToolchainBusy, onCancel: { showingReclaim = false }) {
                Task {
                    await model.performGoReclaim()
                    showingReclaim = false
                }
            }
        }
    }
}

struct MailSettingsPage: View {
    let model: AppModel
    @AppStorage("dev.vaelen.settings.mailKeepMessages") private var keepMessages = "Last 500"

    private var status: MailpitStatus? { model.mailpitStatus }

    private var stateLabel: (String, Color) {
        switch status?.state {
        case .running: return ("Running", Color(hex: 0x2FA84F))
        case .starting: return ("Starting", Color.orange)
        case .installed, .stopped: return ("Stopped", Color.secondary)
        case .unhealthy, .conflict: return ("Needs attention", Color.orange)
        case .notInstalled: return ("Not installed", Color.secondary)
        case nil: return ("Unavailable", Color.secondary)
        }
    }

    private var mailPort: String { "\(status?.smtpPort ?? 1025)" }

    private var inboxTitle: String {
        guard let unread = model.mailUnreadCount, unread > 0 else { return "Caught messages" }
        return unread == 1 ? "1 new message" : "\(unread) new messages"
    }

    private var envBlock: String {
        "MAIL_HOST=127.0.0.1\nMAIL_PORT=\(mailPort)\nMAIL_MAILER=smtp"
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Mail", subtitle: "Mailpit local inbox.")
            SettingsPageScroll {
                SettingsLeadIcon(symbol: "envelope", color: Color(hex: 0x2E8C67), title: "Mailpit", subtitle: "Every email your sites send lands here instead of a real inbox.") {
                    HStack(spacing: 6) {
                        settingsStatusDot(color: stateLabel.1)
                        Text(stateLabel.0).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
                SettingsGroup("SMTP for your .env", headerHeight: 24, headerTrailing: {
                    Button("Copy All") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(envBlock, forType: .string)
                    }
                    .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                }) {
                    mailRow("MAIL_HOST", value: "127.0.0.1")
                    mailRow("MAIL_PORT", value: mailPort, showsDivider: true)
                    mailRow("MAIL_MAILER", value: "smtp", showsDivider: true)
                }
                SettingsGroup("Inbox") {
                    SettingsRow(inboxTitle, detail: "Shared by all sites") {
                        Button("Open Inbox") { Task { await model.openMailpit() } }
                            .buttonStyle(SettingsPrimaryButtonStyle())
                    }
                    SettingsRow("Keep messages") {
                        SettingsPopup(value: $keepMessages, options: ["Last 100", "Last 500", "Last 1,000", "Unlimited"]) { value in
                            Text(value)
                        }
                    }
                    .settingsTopDivider()
                    SettingsRow("Clear inbox", detail: "Deletes all caught messages.") {
                        Button("Clear…") { Task { await model.clearMail() } }
                            .buttonStyle(SettingsBorderedButtonStyle())
                            .foregroundStyle(.red)
                            .disabled(status?.state != .running || (model.mailUnreadCount ?? 0) == 0)
                    }
                    .settingsTopDivider()
                }
            }
        }
    }

    @ViewBuilder private func mailRow(_ title: String, value: String, showsDivider: Bool = false) -> some View {
        SettingsRow(title) {
            HStack(spacing: 6) {
                Text(value).font(.system(size: 12, design: .monospaced))
                SettingsCopyButton(value: value, title: title, iconSize: 24)
            }
        }
        .settingsTopDivider(shows: showsDivider)
    }
}

struct DomainsSettingsPage: View {
    let model: AppModel
    @State private var action: DomainAction?
    @State private var trustDetails: TLSTrustManagementDetails?

    private var status: (DNSStatus?, TLSStatus?, StandardPortsStatus?) {
        if case .running(_, _, _, _, let dns, let tls, let ports, _, _) = model.state {
            return (model.isServiceReadPending("DNS") ? nil : dns,
                    model.isServiceReadPending("TLS") ? nil : tls,
                    model.isServiceReadPending("standard-ports") ? nil : ports)
        }
        return (nil, nil, nil)
    }

    private var dnsPresentation: ServiceControlPresentation? {
        status.0.map { ServiceControlPresentation.dns(status: $0, savedOn: model.savedServiceIntents?.contains("dns"), blockedReason: model.startupIssue(for: "dns")) }
    }

    private var dnsDetail: (String, Color) {
        guard let dns = status.0 else { return ("Checking…", .secondary) }
        if dns.responderState == .ownedRunning && dns.health == "healthy" && dns.ownership == .vaelen {
            return ("Running · resolves *.test to this Mac", Color(hex: 0x2FA84F))
        }
        return (dnsPresentation?.title ?? "Unavailable", Color.orange)
    }

    private var tlsDetail: (String, Color) {
        guard let tls = status.1 else { return ("Checking…", .secondary) }
        if tls.trustObserved {
            if let trustedAt = tls.trustedAt {
                let formatter = DateFormatter()
                formatter.locale = .current
                formatter.calendar = Calendar(identifier: .gregorian)
                formatter.timeZone = TimeZone(secondsFromGMT: 0)
                formatter.dateFormat = "d MMM"
                return ("Trusted by macOS since \(formatter.string(from: trustedAt))", Color(hex: 0x2FA84F))
            }
            return ("Trusted by macOS", Color(hex: 0x2FA84F))
        }
        return ("Not trusted by macOS", Color.orange)
    }

    private var portsOn: Bool { status.2?.forwardingActive == true }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Domains & HTTPS", subtitle: "Local domains, web ports, and HTTPS trust on this Mac.")
            SettingsPageScroll {
                if let error = model.refreshError {
                    SettingsBanner(tone: .warn, symbol: "clock.arrow.circlepath", title: "Showing last confirmed state", detail: error)
                }
                SettingsGroup("Domain") {
                    SettingsRow("Local domain", detail: "Sites open at name.test.") {
                        SettingsFieldPill(minWidth: 64) {
                            Text(".test")
                        }
                    }
                    SettingsRichRow("DNS resolver", detail: {
                        HStack(spacing: 6) {
                            settingsStatusDot(color: dnsDetail.1)
                            Text(dnsDetail.0).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }) {
                        dnsControl
                    }
                    .settingsTopDivider()
                }
                SettingsGroup("HTTPS", footnote: "Vaelen’s certificate authority only signs .test names and stays on this Mac.") {
                    SettingsRichRow("Local certificate authority", detail: {
                        HStack(spacing: 6) {
                            settingsStatusDot(color: tlsDetail.1)
                            Text(tlsDetail.0).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }, control: { tlsControl }, onTitleTap: { presentTrustDetails() })
                    SettingsRow("Fingerprint (SHA-256)") {
                        if let fingerprint = status.1?.caFingerprint {
                            HStack(spacing: 6) {
                                Text(shortFingerprint(fingerprint)).font(.system(size: 12, design: .monospaced))
                                SettingsCopyButton(value: fingerprint, title: "SHA-256 fingerprint", iconSize: 24)
                            }
                        } else {
                            Text("Unavailable").font(.system(size: 12)).foregroundStyle(.secondary)
                        }
                    }
                    .settingsTopDivider()
                }
                SettingsGroup("Ports") {
                    SettingsRow("Use standard ports", detail: "Sites open without :8443. Needs your password once.") {
                        Toggle("", isOn: Binding(get: { portsOn }, set: { action = $0 ? .portsEnable : .portsDisable }))
                            .toggleStyle(SettingsPrototypeToggleStyle())
                            .labelsHidden()
                            .accessibilityLabel("Use standard ports")
                            .disabled(status.2 == nil)
                    }
                    SettingsRow("In use") {
                        SettingsFieldPill(minWidth: 64) {
                            Text(status.2.map { "\($0.httpPort) · \($0.httpsPort)" } ?? "—").monospacedDigit()
                        }
                    }
                    .settingsTopDivider()
                }
                if let error = model.serviceError ?? model.trustError {
                    Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .confirmationDialog(action?.title ?? "Confirm", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }), titleVisibility: .visible) {
            if let action {
                Button(action.button, role: action.destructive ? .destructive : nil) { perform(action) }
                Button("Cancel", role: .cancel) { self.action = nil }
            }
        } message: {
            Text(action?.message ?? "")
        }
        .sheet(item: $trustDetails) { details in
            LocalTrustDetailsSheet(details: details)
        }
    }

    private func presentTrustDetails() {
        guard let tls = status.1,
              let details = TLSTrustControlPresentation(tls).manageTrustDetails(caFingerprint: tls.caFingerprint, certificatePath: tls.caCertificatePath) else { return }
        trustDetails = details
    }

    @ViewBuilder private var dnsControl: some View {
        if let presentation = dnsPresentation {
            switch presentation.action {
            case .enable: Button("Enable…") { action = .dnsEnable }.buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            case .retry: Button("Retry…") { action = .dnsRetry }.buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            case .stop, .disable: Button("Stop…") { action = .dnsStop }.buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            case nil: EmptyView()
            }
        }
    }

    @ViewBuilder private var tlsControl: some View {
        if let tls = status.1 {
            let control = TLSTrustControlPresentation(tls)
            if control.canTrust {
                Button("Trust…") { action = .trust }.buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            }
            if control.canRemove {
                Button("Remove Trust…") { action = .removeTrust }.buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            }
        }
    }

    private func shortFingerprint(_ value: String) -> String {
        let hex = value.replacingOccurrences(of: ":", with: "").uppercased()
        guard hex.count >= 8 else { return value }
        return "\(hex.prefix(2)):\(hex.dropFirst(2).prefix(2)):…:\(hex.suffix(4).prefix(2)):\(hex.suffix(2))"
    }

    private func perform(_ action: DomainAction) {
        self.action = nil
        switch action.id {
        case "dns-stop": Task { await model.stopDNS() }
        case "dns-enable", "dns-retry": Task { await model.startDNS() }
        case "ports-disable": Task { await model.removeStandardPorts() }
        case "ports-enable": Task { await model.installStandardPorts() }
        case "trust": Task { await model.trustLocalCA() }
        case "remove-trust": Task { await model.removeLocalCATrust() }
        default: break
        }
    }
}

private struct DomainAction: Identifiable {
    let id: String
    let title: String
    let button: String
    let message: String
    var destructive = false

    static let dnsStop = Self(id: "dns-stop", title: "Stop Vaelen DNS?", button: "Stop DNS", message: ".test hostnames may stop resolving. External DNS configuration is preserved.", destructive: true)
    static let dnsEnable = Self(id: "dns-enable", title: "Enable Vaelen DNS?", button: "Continue…", message: "Vaelen installs its .test resolver only if Core can safely preserve existing DNS. macOS may ask you to approve its background helper.")
    static let dnsRetry = Self(id: "dns-retry", title: "Retry Vaelen DNS setup?", button: "Retry…", message: "Core re-checks ownership before retrying. External resolver configuration remains untouched; macOS may request helper approval.")
    static let portsDisable = Self(id: "ports-disable", title: "Disable Standard Ports?", button: "Disable Ports", message: "Local sites on ports 80/443 may be unavailable. Only Vaelen-owned PF state can be removed.", destructive: true)
    static let portsEnable = Self(id: "ports-enable", title: "Enable Standard Ports?", button: "Continue…", message: "Vaelen installs fixed forwarding only after helper-confirmed ownership. macOS may request background-helper approval.")
    static let trust = Self(id: "trust", title: "Trust Vaelen Local CA?", button: "Continue to macOS…", message: "macOS will request approval to trust Vaelen’s local CA in your user Keychain.")
    static let removeTrust = Self(id: "remove-trust", title: "Remove Vaelen CA trust?", button: "Remove Trust", message: "Core removes trust only when Vaelen has confirmed provenance.", destructive: true)
}

private struct LocalTrustDetailsSheet: View {
    let details: TLSTrustManagementDetails
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Manage Local CA Trust").font(.title2.weight(.semibold))
            if let fingerprint = details.fingerprint {
                Text("CA certificate SHA-256").font(.subheadline.weight(.semibold))
                Text(fingerprint).font(.system(.caption, design: .monospaced)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Button(copied ? "Copied" : "Copy SHA-256", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents(); NSPasteboard.general.setString(fingerprint, forType: .string); copied = true
                }
            } else {
                Label("Fingerprint unavailable. Do not change any Keychain trust setting.", systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
            if let path = details.certificatePath { Text("Certificate file: \(path)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            Text(details.explanation).fixedSize(horizontal: false, vertical: true)
            if let manual = details.manualSteps { Text(manual).font(.callout).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
            HStack { Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding(22).frame(minWidth: 480, idealWidth: 540, minHeight: 300, idealHeight: 450)
    }
}

struct ProxiesSettingsPage: View {
    let model: AppModel
    @State private var nameInput = ""
    @State private var portInput = ""

    private var hostname: String {
        let trimmed = nameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty || trimmed.lowercased().hasSuffix(".test") { return trimmed }
        return "\(trimmed).test"
    }

    private var upstreamURL: String {
        "http://127.0.0.1:\(portInput.trimmingCharacters(in: .whitespacesAndNewlines))"
    }

    private var validation: LocalProxyFormValidation {
        LocalProxyFormValidation(hostname: hostname, upstreamURL: upstreamURL, proxies: model.localProxies)
    }

    private var proxyFieldBackground: Color {
        Color(nsColor: .textBackgroundColor)
    }

    private var proxyNameField: some View {
        HStack(spacing: 6) {
            TextField("name", text: $nameInput)
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel("Proxy hostname")
            Text(".test").font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.28))
        }
        .font(.system(size: 12))
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(proxyFieldBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
    }

    private var proxyUpstreamField: some View {
        HStack(spacing: 6) {
            Text("http://127.0.0.1:").foregroundStyle(Color.primary.opacity(0.28))
            TextField("5173", text: $portInput)
                .textFieldStyle(.plain)
                .foregroundStyle(.primary)
                .accessibilityLabel("Upstream port")
        }
        .font(.system(size: 12))
        .foregroundStyle(.primary)
        .tint(.secondary)
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(proxyFieldBackground, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
        }
    }

    private var addProxyButton: some View {
        Button("Add") {
            let newHostname = hostname
            let newUpstreamURL = upstreamURL
            nameInput = ""
            portInput = ""
            Task { await model.addLocalProxy(hostname: newHostname, upstreamURL: newUpstreamURL) }
        }
        .buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
        .disabled(!validation.isReady)
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Proxies", subtitle: "Local .test names for dev servers.")
            SettingsPageScroll {
                SettingsLeadIcon(symbol: "arrow.up.right.square", color: Color(hex: 0x7A5AF0), title: "Proxies", subtitle: "Give any port on this Mac a .test name with HTTPS: a Vite server, Reverb, a Node app, or a container.")
                SettingsGroup("Add a proxy") {
                    GeometryReader { form in
                        let flexible = form.size.width - 16 - 24 - 56
                        HStack(spacing: 8) {
                            proxyNameField.frame(width: flexible / 2.2)
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.28))
                            proxyUpstreamField.frame(width: flexible * 1.2 / 2.2)
                            Spacer(minLength: 0)
                            addProxyButton
                        }
                    }
                    .frame(height: 28)
                    .padding(.horizontal, 12).padding(.vertical, 12)
                    if let error = validation.hostnameError {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 11)).foregroundStyle(.red)
                            .padding(.horizontal, 12).padding(.bottom, 2)
                    }
                    if let error = validation.upstreamError {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .font(.system(size: 11)).foregroundStyle(.red)
                            .padding(.horizontal, 12).padding(.bottom, 8)
                    }
                }
                SettingsGroup("Active", footnote: "A proxy whose upstream stops answering shows a Vaelen page explaining that, instead of a browser error.", headerTrailing: { settingsHeaderDetail(model.localProxies.map { "\($0.count)" } ?? "") }) {
                    if let proxies = model.localProxies {
                        if proxies.isEmpty {
                            SettingsRow("No proxies yet", detail: "Add a port above to give it a .test name.")
                        }
                        ForEach(Array(proxies.enumerated()), id: \.element.routeID) { index, proxy in
                            proxyRow(proxy, showsDivider: index > 0)
                        }
                    } else {
                        SettingsRow("Proxies unavailable", detail: model.localProxiesError ?? "Core has not confirmed local proxy state.")
                    }
                }
                if let proxies = model.localProxies, !proxies.isEmpty, let error = model.localProxiesError {
                    Text(error).font(.system(size: 11)).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private func proxyRow(_ proxy: LocalProxyWire, showsDivider: Bool = false) -> some View {
        let reachable = proxy.upstreamReachability == .reachable
        SettingsRichRow("https://\(proxy.hostname)", leading: AnyView(
            Image(systemName: "arrow.up.right.square").font(.system(size: 13, weight: .medium)).foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(reachable ? Color(hex: 0x7A5AF0) : Color(hex: 0x8E8E93), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        ), detail: {
            HStack(spacing: 6) {
                settingsStatusDot(color: reachable ? Color(hex: 0x2FA84F) : Color(hex: 0xC77412))
                if !reachable {
                    Text("Nothing is listening").font(.system(size: 11)).foregroundStyle(.secondary)
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
                }
                Text(upstreamHostPort(proxy.upstreamURL)).font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
            }
        }) {
            HStack(spacing: 6) {
                SettingsCopyButton(value: "https://\(proxy.hostname)", title: "Copy URL")
                Button("Open") {
                    if let route = model.localProxyRoute(proxy) {
                        model.openProjectRoute(route)
                    } else if let url = URL(string: "https://\(proxy.hostname)") {
                        NSWorkspace.shared.open(url)
                    }
                }
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .buttonStyle(.plain)
                Button {
                    Task { await model.removeLocalProxy(hostname: proxy.hostname) }
                } label: {
                    Image(systemName: "minus").font(.system(size: 13, weight: .semibold)).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Remove \(proxy.hostname) proxy")
            }
        }
        .settingsTopDivider(inset: 52, shows: showsDivider)
    }

    private func upstreamHostPort(_ value: String) -> String {
        guard let components = URLComponents(string: value), let host = components.host else { return value }
        if let port = components.port { return "\(host):\(port)" }
        return host
    }
}

struct SharingSettingsPage: View {
    let model: AppModel
    @AppStorage("dev.vaelen.settings.shareStopOnQuit") private var stopOnQuit = true
    @State private var selectedSiteName = ""

    private var tunnel: CloudflareTunnelStatus? { model.cloudflareTunnelStatus }

    private var sharingProject: ProjectWire? {
        guard let path = tunnel?.projectPath else { return nil }
        return model.projects.first { $0.path == path }
    }

    private var fallbackName: String {
        guard let path = tunnel?.projectPath else { return "Site" }
        let name = URL(fileURLWithPath: path).lastPathComponent
        return name.isEmpty ? "Site" : name.prefix(1).uppercased() + name.dropFirst()
    }

    private var shareableProjects: [ProjectWire] {
        model.projects.filter { project in
            model.configuredRoutes?.contains { $0.projectPath == project.path } ?? false
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Sharing", subtitle: "Share a site with a temporary link.")
            SettingsPageScroll {
                SettingsLeadIcon(symbol: "square.and.arrow.up", color: Color(hex: 0x2F8FD0), title: "Share a site", subtitle: "Anyone with the link can open the site until you stop sharing. Uses a Cloudflare quick tunnel; no account needed.")
                if let error = model.cloudflareTunnelError {
                    SettingsBanner(tone: .warn, symbol: "exclamationmark.triangle", title: "Sharing needs attention", detail: error)
                }
                SettingsGroup("Shared now") {
                    if let tunnel, tunnel.state == .running || tunnel.state == .starting {
                        sharedRow
                    } else {
                        SettingsRow("Nothing is shared", detail: "Shared sites appear here until you stop sharing.")
                    }
                }
                SettingsGroup("Options") {
                    SettingsRow("Stop sharing when Vaelen quits") {
                        Toggle("", isOn: $stopOnQuit).toggleStyle(SettingsPrototypeToggleStyle()).labelsHidden().accessibilityLabel("Stop sharing when Vaelen quits")
                    }
                    SettingsRow("Share a site") {
                        SettingsPopup(value: Binding(get: { selectedSiteName }, set: { name in

                            selectedSiteName = ""
                            guard !name.isEmpty,
                                  let project = shareableProjects.first(where: { $0.name == name }),
                                  let route = model.configuredRoutes?.first(where: { $0.projectPath == project.path }) else { return }
                            Task { await model.startCloudflareTunnel(project: project, route: route, allowedEmails: []) }
                        }), options: shareableProjects.map(\.name)) { name in
                            Text(name.isEmpty ? "Choose…" : name)
                        }
                    }
                    .settingsTopDivider()
                }
            }
        }
    }

    private var sharingDetail: String {
        guard let tunnel else { return "Starting…" }
        guard let url = tunnel.publicURL else { return "Starting…" }
        guard let startedAt = tunnel.startedAt else { return url }
        let seconds = Int(Date().timeIntervalSince(startedAt))
        if seconds < 60 { return "\(url) · just now" }
        if seconds < 3600 { return "\(url) · \(seconds / 60) min" }
        return "\(url) · \(seconds / 3600) h"
    }

    @ViewBuilder private var sharedRow: some View {
        let name = sharingProject?.name ?? fallbackName
        let tile = sharingProject.map {
            SettingsSiteTile(letter: settingsFrameworkInitial($0.detectedFramework), color: settingsFrameworkColor($0.detectedFramework), size: 20)
        } ?? SettingsSiteTile(letter: String(fallbackName.first ?? "S").uppercased(), color: Color(hex: 0x777982), size: 20)
        SettingsRichRow(name, leading: AnyView(tile), detail: {
            Text(sharingDetail).font(.system(size: 11)).foregroundStyle(.secondary)
        }) {
            HStack(spacing: 6) {
                if let publicURL = tunnel?.publicURL {
                    SettingsCopyButton(value: publicURL, title: "Copy share link")
                }
                Button("Stop") { Task { await model.stopCloudflareTunnel() } }
                    .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                    .disabled(model.cloudflareTunnelInFlight)
            }
        }
    }
}

struct IntegrationsSettingsPage: View {
    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Integrations", subtitle: "MCP server and provider keys.")
            SettingsPageScroll {
                SettingsBanner(tone: .neutral, symbol: "info.circle", title: "Coming later", detail: "Vaelen works fully without these. They stay off until you turn them on.")
                SettingsGroup("AI tools") {
                    SettingsRichRow("MCP server", leading: AnyView(
                        Image(systemName: "chevron.left.forwardslash.chevron.right").font(.system(size: 12, weight: .bold)).foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Color(hex: 0x5E5CE6), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    ), detail: {
                        settingsDetailText("Lets coding agents read your sites, logs and service details. Read-only unless you allow more.")
                    }) {
                        HStack(spacing: 6) {
                            SettingsChip(text: "Later")
                            Toggle("", isOn: .constant(false)).toggleStyle(SettingsPrototypeToggleStyle()).labelsHidden().opacity(0.45).disabled(true).accessibilityLabel("MCP server")
                        }
                    }
                    SettingsRichRow("Bring your own key", leading: AnyView(
                        Image(systemName: "key.horizontal.fill").font(.system(size: 12, weight: .medium)).foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(Color(hex: 0x3B3F46), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                    ), detail: {
                        settingsDetailText("Use your own provider key. Stored in your Keychain, never in Vaelen’s files.")
                    }) {
                        HStack(spacing: 6) {
                            SettingsChip(text: "Later")
                            Button("Add Key…") { }.buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary).disabled(true)
                        }
                    }
                    .settingsTopDivider(inset: 52)
                }
            }
        }
    }
}

struct AdvancedSettingsPage: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var copiedDiagnostics = false
    @State private var sizeDetail = "Calculating…"
    @State private var showingResetConfirmation = false

    private var vaelenFolderURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vaelen", isDirectory: true)
    }

    private var coreDetail: (String, Color) {
        if case .running(let status, _, _, _, _, _, _, _, _) = model.state {
            let uptime = model.isSettingsFixture ? " · up 3 h" : Self.uptimeText(pid: status.core.pid)
            return ("Running · \(status.core.version)\(uptime)", Color(hex: 0x2FA84F))
        }
        if case .connecting = model.state {
            return ("Starting…", .secondary)
        }
        return ("Not running", Color.orange)
    }

    private var diagnosticsText: String {
        var lines = ["Vaelen diagnostics"]
        if case .running(let status, _, _, _, _, _, _, _, _) = model.state {
            lines.append("Core \(status.core.version) · pid \(status.core.pid)")
        } else {
            lines.append("Core " + coreDetail.0.lowercased())
        }
        if case .running(_, _, _, _, let dns, let tls, let ports, _, _) = model.state {
            lines.append("DNS " + (dns.map { "\($0.state.rawValue) · \($0.health)" } ?? "unavailable"))
            lines.append("TLS " + (tls.map { "\($0.state.rawValue) · trusted \($0.trustObserved)" } ?? "unavailable"))
            lines.append("Ports " + (ports.map { "\($0.state.rawValue) · \($0.httpPort)/\($0.httpsPort)" } ?? "unavailable"))
        } else {
            lines.append("DNS unavailable")
            lines.append("TLS unavailable")
            lines.append("Ports unavailable")
        }
        lines.append("Mailpit \(model.mailpitStatus?.state.rawValue ?? "unavailable")")
        lines.append("Proxies \(model.localProxies.map { "\($0.count)" } ?? "unavailable")")
        lines.append("Sharing \(model.cloudflareTunnelStatus?.state.rawValue ?? "stopped")")
        return lines.joined(separator: "\n")
    }

    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Advanced", subtitle: "Vaelen Core, data and reset.")
            SettingsPageScroll {
                SettingsGroup("Vaelen Core") {
                    SettingsRichRow("Status", detail: {
                        HStack(spacing: 6) {
                            settingsStatusDot(color: coreDetail.1)
                            Text(coreDetail.0).font(.system(size: 11)).foregroundStyle(.secondary)
                        }
                    }) {
                        Button("Restart") { Task { await model.restartCore() } }
                            .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                    }
                    SettingsRow("Core log") {
                        Button("Open") { openWindow(id: "service-logs") }
                            .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                    }
                    .settingsTopDivider()
                    SettingsRow("Diagnostics", detail: "Versions, ports and service states. No project files.") {
                        Button(copiedDiagnostics ? "Copied" : "Copy") { copyDiagnostics() }
                            .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                    }
                    .settingsTopDivider()
                }
                SettingsGroup("Data") {
                    SettingsRow("Vaelen folder", detail: "~/Library/Application Support/Vaelen") {
                        Button("Reveal") { NSWorkspace.shared.activateFileViewerSelecting([vaelenFolderURL]) }
                            .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                    }
                    SettingsRow("Total size", detail: sizeDetail).settingsTopDivider()
                }
                SettingsGroup("Reset") {
                    SettingsRow("Reset preferences", detail: "Keeps sites, runtimes and databases.") {
                        Button("Reset…") { showingResetConfirmation = true }
                            .buttonStyle(SettingsBorderedButtonStyle())
                            .foregroundStyle(.red)
                            .disabled(model.isSettingsFixture)
                    }
                }
            }
        }
        .confirmationDialog("Reset preferences?", isPresented: $showingResetConfirmation, titleVisibility: .visible) {
            Button("Reset Preferences", role: .destructive) { resetPreferences() }.settingsDestructiveTint()
            Button("Cancel", role: .cancel) { }
        } message: {
            Text("Vaelen returns every setting on these pages to its default. Sites, runtimes and databases are kept.")
        }
        .task {
            if model.isSettingsFixture {
                sizeDetail = "4.1 GB · runtimes 2.2 GB, databases 1.3 GB, caches 0.6 GB"
            } else {
                let folderURL = vaelenFolderURL
                sizeDetail = await Task.detached { Self.sizeDetail(for: folderURL) }.value
            }
        }
    }

    private func copyDiagnostics() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(diagnosticsText, forType: .string)
        copiedDiagnostics = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copiedDiagnostics = false }
    }

    private func resetPreferences() {
        let defaults = UserDefaults.standard
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("dev.vaelen.settings") {
            defaults.removeObject(forKey: key)
        }
    }

    private nonisolated static func directorySize(_ url: URL) -> UInt64 {
        guard let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles]) else { return 0 }
        var total: UInt64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey]), let size = values.fileSize {
                total += UInt64(size)
            }
        }
        return total
    }

    private static func uptimeText(pid: Int32) -> String {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.stride)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return "" }
        let started = Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
        let seconds = Int(Date().timeIntervalSince(started))
        guard seconds >= 60 else { return "" }
        if seconds < 3600 { return " · up \(seconds / 60) min" }
        return " · up \(seconds / 3600) h"
    }

    private nonisolated static func sizeDetail(for root: URL) -> String {
        let total = directorySize(root)
        guard total > 0 else { return "Unavailable" }
        var parts: [String] = []
        let runtimes = directorySize(root.appendingPathComponent("packages", isDirectory: true))
        if runtimes > 0 { parts.append("runtimes \(formattedSize(runtimes))") }
        let databases = directorySize(root.appendingPathComponent("instances", isDirectory: true))
        if databases > 0 { parts.append("databases \(formattedSize(databases))") }
        let totalText = formattedSize(total)
        return parts.isEmpty ? totalText : "\(totalText) · " + parts.joined(separator: ", ")
    }

    private nonisolated static func formattedSize(_ bytes: UInt64) -> String {
        func scaled(_ divisor: Double, _ unit: String) -> String {
            var text = String(format: "%.1f", Double(bytes) / divisor)
            if text.hasSuffix(".0") { text = String(text.dropLast(2)) }
            return "\(text) \(unit)"
        }
        if bytes >= 1_000_000_000 { return scaled(1_000_000_000, "GB") }
        if bytes >= 1_000_000 { return scaled(1_000_000, "MB") }
        if bytes >= 1_000 { return scaled(1_000, "KB") }
        return "\(bytes) bytes"
    }
}
