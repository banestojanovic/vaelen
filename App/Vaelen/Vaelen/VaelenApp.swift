import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC
import VaelenCore

@main
struct VaelenApp: App {
    @State private var model = AppModel.modelForApplicationLaunch(arguments: ProcessInfo.processInfo.arguments)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.openSettings) private var openSettings
    @Environment(\.colorScheme) private var systemColorScheme
    @NSApplicationDelegateAdaptor(VaelenAppDelegate.self) private var appDelegate
    @AppStorage("dev.vaelen.settings.showInDock") private var showInDock = true
    @AppStorage("dev.vaelen.settings.statusBadge") private var showsStatusBadge = true
    @AppStorage("dev.vaelen.settings.runningCount") private var showsRunningCount = false
    @AppStorage("dev.vaelen.settings.appearance") private var appearanceMode = "system"
    @AppStorage("dev.vaelen.settings.appIcon") private var appIcon = "daybreak"

    var body: some Scene {
        let _ = configureStatusPanel()
        Settings {
            settingsContent
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 940, height: 640)
        .windowResizability(.contentMinSize)

        Window("Workspace", id: "workspace") {
            WorkspaceWindow(model: model)
                .preferredColorScheme(model.settingsFixtureDark ? .dark : model.settingsFixtureLight ? .light : preferredColorScheme)
                .tint(preferredAccent)
        }
        .defaultSize(width: 1_080, height: 720)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)

        Window("Service Logs", id: "service-logs") {
            ManagedLogsWindow(model: model.managedLogViewer)
        }
        .defaultSize(width: 820, height: 560)
        .windowResizability(.contentMinSize)
        .commands {
            CommandMenu("Workspace") {
                WorkspaceMenuCommand()
            }
            CommandGroup(replacing: .appSettings) {
                SettingsMenuCommand()
            }
            CommandGroup(replacing: .appTermination) {
                Button("Quit Vaelen") { Task { await model.quitVaelen() } }
                    .keyboardShortcut("q")
            }
        }
    }

    private var popoverColorScheme: ColorScheme {
        if model.settingsFixtureDark { return .dark }
        if model.settingsFixtureLight { return .light }
        if appearanceMode == "dark" { return .dark }
        if appearanceMode == "light" { return .light }
        return systemColorScheme
    }

    private var preferredColorScheme: ColorScheme? {
        appearanceMode == "dark" ? .dark : appearanceMode == "light" ? .light : nil
    }

    private var preferredAccent: Color {
        (VaelenAccent(rawValue: UserDefaults.standard.string(forKey: "dev.vaelen.settings.accent") ?? "daybreak") ?? .daybreak)
            .deepTint(for: popoverColorScheme)
    }

    private var runningSitesCount: Int {
        model.projectReports.filter {
            $0.observed.route.runtimeRouteObserved == true
                && $0.observed.route.routerState == .running
                && $0.observed.route.routerHealth == .healthy
        }.count
    }

    private func configureStatusPanel() {
        NSApplication.shared.appearance = appearanceMode == "dark" ? NSAppearance(named: .darkAqua) : appearanceMode == "light" ? NSAppearance(named: .aqua) : nil
        let activationPolicy: NSApplication.ActivationPolicy = showInDock ? .regular : .accessory
        if NSApplication.shared.activationPolicy() != activationPolicy {
            NSApplication.shared.setActivationPolicy(activationPolicy)
        }
        NSApplication.shared.applicationIconImage = SettingsIconRenderer.applicationIcon(named: appIcon)
        StatusItemController.shared.update(
            state: model.menuBarIconState,
            showsStatusBadge: showsStatusBadge,
            runningSitesCount: showsRunningCount ? runningSitesCount : nil
        )
        if !model.isSettingsFixture { model.startMonitoring() }
        appDelegate.requestQuit = { Task { await model.quitVaelen() } }
        let isFirstConfiguration = StatusPanelController.shared.configure(makeContent: {
            let hosting = NSHostingView(rootView: StatusView(
                    model: model,
                    onOpenSettings: { SettingsWindowActivation.openSettings { openSettings() } },
                    onOpenWorkspace: { SettingsWindowActivation.openWorkspace { openWindow(id: "workspace") } }
                )
                .environment(\.colorScheme, popoverColorScheme)
                .preferredColorScheme(popoverColorScheme))
            hosting.safeAreaRegions = []
            return hosting
        }, opensFixturePopover: model.isSettingsFixture && model.settingsFixturePopover)
        guard isFirstConfiguration else { return }
        if !model.isSettingsFixture {
            refreshInstalledCLIFromBundle()
        }
        if model.isSettingsFixture && model.settingsFixtureWorkspaceSection != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                SettingsWindowActivation.openWorkspace { openWindow(id: "workspace") }
            }
        } else if model.isSettingsFixture && !model.settingsFixturePopover {
            SettingsWindowActivation.openSettings { openSettings() }
        } else if !model.settingsFixturePopover {
            DispatchQueue.main.async {
                SettingsWindowActivation.openSettings { openSettings() }
            }
        }
    }

    private func refreshInstalledCLIFromBundle() {
        guard let resources = Bundle.main.resourceURL else { return }
        let candidate = resources.appendingPathComponent("val")
        let installer = resources.appendingPathComponent("install-bundled-cli.sh")
        let transaction = resources.appendingPathComponent("cli-install-transaction.sh")
        guard FileManager.default.isExecutableFile(atPath: candidate.path),
              FileManager.default.isExecutableFile(atPath: installer.path),
              FileManager.default.isReadableFile(atPath: transaction.path) else { return }
        let binDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Vaelen/bin", isDirectory: true)
        let localBin = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".local/bin", isDirectory: true)
        DispatchQueue.global(qos: .utility).async {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/bash")
            process.arguments = [installer.path, candidate.path, binDirectory.path, localBin.path, transaction.path]
            do {
                try process.run()
                process.waitUntilExit()
            } catch {
                return
            }
        }
    }

    private var settingsContent: some View {
        Group {
            if model.settingsFixtureMode == "icon-preview" {
                StatusIconPreviewView()
            } else {
                SettingsView(model: model, initialPage: model.settingsFixturePage ?? model.verificationOpenSettingsPage ?? .services)
            }
        }
        .preferredColorScheme(model.settingsFixtureDark ? .dark : model.settingsFixtureLight ? .light : preferredColorScheme)
        .tint(preferredAccent)
    }
}

private struct StatusIconPreviewView: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Menu bar status icon").font(.system(size: 22, weight: .semibold))
                Text("Native renderer · 16 pt · \(appearanceName)").font(.system(size: 13)).foregroundStyle(.secondary)
            }
            HStack(alignment: .top, spacing: 22) {
                ForEach(MenuBarIconState.allCases, id: \.self) { state in
                    VStack(spacing: 9) {
                        Image(nsImage: StatusItemController.previewImage(for: state, dark: colorScheme == .dark))
                            .frame(width: 20, height: 20)
                            .frame(width: 84, height: 42)
                            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        Text(state.title).font(.system(size: 12, weight: .medium))
                    }
                    .frame(width: 84)
                }
            }
        }
        .padding(28)
        .frame(minWidth: 690, minHeight: 150, alignment: .leading)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var appearanceName: String {
        colorScheme == .dark ? "Dark" : "Light"
    }
}

@MainActor
enum VaelenBrand {
    private struct BluePalette {
        let light: Color
        let dark: Color

        func foreground(for scheme: ColorScheme) -> Color {
            scheme == .dark ? dark : light
        }
    }

    private static let blue = BluePalette(
        light: Color(red: 27.0 / 255, green: 100.0 / 255, blue: 233.0 / 255),
        dark: Color(red: 56.0 / 255, green: 178.0 / 255, blue: 246.0 / 255)
    )
    static let accentColor = blue.light
    static func selectedBlue(for scheme: ColorScheme) -> Color { blue.foreground(for: scheme) }
    static var settingsImage: NSImage {
        guard let url = Bundle.main.url(forResource: "vaelen-mark-dark", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else {
            return NSImage(systemSymbolName: "wrench.and.screwdriver", accessibilityDescription: "Vaelen") ?? NSImage()
        }
        image.size = NSSize(width: 36, height: 25)
        image.isTemplate = true
        return image
    }

    static let headerMarkDark = loadHeaderMark(resource: "vaelen-mark-dark")
    static let headerMarkWhite = loadHeaderMark(resource: "vaelen-mark-white")
    static let headerMarkBlue: NSImage = {
        guard let url = Bundle.main.url(forResource: "vaelen-mark-blue", withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return settingsImage }
        image.isTemplate = false
        return image
    }()

    private static func loadHeaderMark(resource: String) -> NSImage {
        guard let url = Bundle.main.url(forResource: resource, withExtension: "svg"),
              let image = NSImage(contentsOf: url) else { return settingsImage }

        image.isTemplate = false
        return image
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
