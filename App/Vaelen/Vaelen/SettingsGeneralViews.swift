import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC
import VaelenCore

struct GeneralSettingsView: View {
    @AppStorage("dev.vaelen.settings.appIcon") private var appIcon = "daybreak"
    @State private var updateChecking = false
    @State private var updateDetailText: String?
    @State private var updateAvailableURL: URL?

    var body: some View {
        VStack(spacing: 0) {
            Text("General").font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12).padding(.trailing, 20).frame(height: 52)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SettingsGroup("Vaelen") {
                        SettingsRow("Open at login", detail: loginItemDetail) {
                            HStack(spacing: 8) {
                                if loginItemStatus == .requiresApproval {
                                    Button("Open Settings") { openLoginItemsSettings() }
                                        .buttonStyle(SettingsPlainButtonStyle())
                                }
                                Toggle("Open at login", isOn: Binding(get: { loginItemOn }, set: { setLoginItemEnabled($0) })).labelsHidden().toggleStyle(SettingsPrototypeToggleStyle())
                            }
                        }
                        SettingsRow("Keyboard shortcut", detail: "Opens the menu bar panel from anywhere.") {
                            SettingsFieldPill(minWidth: 64) { Text("⌥⌘V") }
                        }.settingsTopDivider(inset: 12)
                        SettingsRow("Stop services when quitting", detail: "Databases keep their data either way.") {
                            Toggle("Stop services when quitting", isOn: $stopServicesWhenQuitting).labelsHidden().toggleStyle(SettingsPrototypeToggleStyle())
                        }.settingsTopDivider(inset: 12)
                    }

                    SettingsGroup("Open with", footnote: "Used by Open in Editor, Open Terminal and Open Database everywhere in Vaelen.") {
                        SettingsRow("Code editor") {
                            SettingsPopup(value: $editorSelection, options: ["Zed", "Visual Studio Code", "Cursor", "Other…"]) { Text($0) }
                        }
                        SettingsRow("Terminal") { SettingsPopup(value: $terminalSelection, options: ["Ghostty", "Terminal", "iTerm"]) { Text($0) } }.settingsTopDivider(inset: 12)
                        SettingsRow("Database client") { SettingsPopup(value: $databaseSelection, options: ["TablePlus", "Sequel Ace"]) { Text($0) } }.settingsTopDivider(inset: 12)
                        SettingsRow("Browser") { SettingsPopup(value: $browserSelection, options: ["Default browser", "Safari", "Google Chrome", "Firefox"]) { Text($0) } }.settingsTopDivider(inset: 12)
                    }

                    SettingsGroup("Updates") {
                        SettingsRow("Vaelen \(VaelenBuildInfo.version)", detail: updateChecking ? "Checking for updates…" : (updateDetailText ?? "Update checks start with the first public release"), leading: AnyView(
                            Image(nsImage: SettingsIconRenderer.image(named: appIcon))
                                .resizable()
                                .frame(width: 32, height: 32)
                        )) {
                            HStack(spacing: 8) {
                                if let updateAvailableURL {
                                    Button("Download") { NSWorkspace.shared.open(updateAvailableURL) }
                                        .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                                }
                                Button("Check Now") { Task { await checkForUpdates() } }
                                    .buttonStyle(SettingsBorderedButtonStyle())
                                    .disabled(updateChecking)
                            }
                        }
                        SettingsRow("Check for runtime releases", detail: "Shows a notice when PHP, Node, Rust or Go has a newer patch.") {
                            Toggle("Check for runtime releases", isOn: $checksForRuntimeReleases).labelsHidden().toggleStyle(SettingsPrototypeToggleStyle())
                        }.settingsTopDivider(inset: 12)
                    }
                }
                .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity, alignment: .topLeading).padding(.leading, 20).padding(.trailing, 28).padding(.top, 4).padding(.bottom, 32)
            }
        }
        .onAppear { loginItemStatus = SMAppService.mainApp.status }
    }

    private var loginItemOn: Bool {
        loginItemStatus == .enabled || loginItemStatus == .requiresApproval
    }

    private func checkForUpdates() async {
        updateChecking = true
        defer { updateChecking = false }
        updateAvailableURL = nil
        guard var components = URLComponents(string: "https://api.github.com/repos/banestojanovic/vaelen/releases") else {
            updateDetailText = "Update check failed. Try again later."
            return
        }
        components.queryItems = [URLQueryItem(name: "per_page", value: "100")]
        guard let url = components.url else {
            updateDetailText = "Update check failed. Try again later."
            return
        }
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await URLSession.shared.data(for: request)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                updateDetailText = http.statusCode == 403 || http.statusCode == 429
                    ? "Update check failed (rate limited). Try again later."
                    : "Update check failed (HTTP \(http.statusCode))."
                return
            }
            let releases = try JSONDecoder().decode([AppReleaseCheck.Release].self, from: data)
            switch AppReleaseCheck.evaluate(releases: releases, currentVersion: VaelenBuildInfo.version) {
            case .upToDate:
                updateDetailText = "Vaelen is up to date"
            case .available(let version, let releaseURL):
                updateDetailText = "Vaelen \(version) is available"
                updateAvailableURL = releaseURL
            case .noPublicRelease:
                updateDetailText = "No public release yet"
            }
        } catch is URLError {
            updateDetailText = "Could not check for updates (offline)."
        } catch {
            updateDetailText = "Update check failed. Try again later."
        }
    }

    private var loginItemDetail: String {
        if let loginItemError { return loginItemError }
        if loginItemStatus == .requiresApproval {
            return "Requires approval in System Settings → General → Login Items & Extensions."
        }
        return "Vaelen starts quietly in the menu bar."
    }

    private func setLoginItemEnabled(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
            loginItemError = nil
        } catch {
            loginItemError = error.localizedDescription
        }
        loginItemStatus = SMAppService.mainApp.status
        LoginItemStatusLog.log(context: enabled ? "toggleOn" : "toggleOff", error: loginItemError)
    }

    private func openLoginItemsSettings() {
        for raw in ["x-apple.systempreferences:com.apple.LoginItems-Settings.extension", "x-apple.systempreferences:com.apple.preference.loginitems", "x-apple.systempreferences:"] {
            if let url = URL(string: raw), NSWorkspace.shared.open(url) { return }
        }
    }

    @State private var loginItemStatus: SMAppService.Status = SMAppService.mainApp.status
    @State private var loginItemError: String?
    @AppStorage("dev.vaelen.settings.stopServicesWhenQuitting") private var stopServicesWhenQuitting = true
    @AppStorage("dev.vaelen.settings.editor") private var editorSelection = "Zed"
    @AppStorage("dev.vaelen.settings.terminal") private var terminalSelection = "Ghostty"
    @AppStorage("dev.vaelen.settings.databaseClient") private var databaseSelection = "TablePlus"
    @AppStorage("dev.vaelen.settings.browser") private var browserSelection = "Default browser"
    @AppStorage("dev.vaelen.settings.checkRuntimeReleases") private var checksForRuntimeReleases = true
}

enum LoginItemStatusLog {
    static let logger = Logger(subsystem: "dev.vaelen.app", category: "LoginItem")

    static func name(for status: SMAppService.Status) -> String {
        switch status {
        case .notRegistered: return "notRegistered"
        case .enabled: return "enabled"
        case .requiresApproval: return "requiresApproval"
        case .notFound: return "notFound"
        @unknown default: return "unknown"
        }
    }

    static func log(context: String, error: String? = nil) {
        let mainAppStatus = name(for: SMAppService.mainApp.status)
        let helperStatus = name(for: SMAppService.daemon(plistName: "dev.vaelen.privileged-helper.plist").status)
        if let error {
            logger.info("loginItem context=\(context, privacy: .public) mainApp=\(mainAppStatus, privacy: .public) helper=\(helperStatus, privacy: .public) error=\(error, privacy: .public)")
        } else {
            logger.info("loginItem context=\(context, privacy: .public) mainApp=\(mainAppStatus, privacy: .public) helper=\(helperStatus, privacy: .public)")
        }
    }
}

enum SettingsIconDesign: String, CaseIterable, Identifiable {
    case daybreak, obsidian, aurora, prism
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}
