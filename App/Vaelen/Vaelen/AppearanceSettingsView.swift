import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC
import VaelenCore

struct AppearanceSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("dev.vaelen.settings.showInDock") private var showInDock = true
    @AppStorage("dev.vaelen.settings.statusBadge") private var statusBadge = true
    @AppStorage("dev.vaelen.settings.runningCount") private var runningCount = false
    @AppStorage("dev.vaelen.settings.appearance") private var appearance = "system"
    @AppStorage("dev.vaelen.settings.accent") private var accentName = "daybreak"
    @AppStorage("dev.vaelen.settings.failureNotice") private var failureNotice = true
    @AppStorage("dev.vaelen.settings.failureSound") private var failureSound = false
    @AppStorage("dev.vaelen.settings.appIcon") private var appIcon = "daybreak"

    var body: some View {
        VStack(spacing: 0) {
            Text("Appearance").font(.system(size: 15, weight: .semibold)).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12).padding(.trailing, 20).frame(height: 52)
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    SettingsGroup("App icon", footnote: "Shown in the Dock, Finder and the app switcher.") {
                        HStack(spacing: 8) {
                            ForEach(SettingsIconDesign.allCases) { design in
                                Button {
                                    appIcon = design.rawValue
                                    NSApplication.shared.applicationIconImage = SettingsIconRenderer.applicationIcon(for: design)
                                } label: {
                                    VStack(spacing: 6) {
                                        Image(nsImage: SettingsIconRenderer.image(for: design)).resizable().frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                                        Text(design.title).font(.system(size: 11, weight: .medium)).foregroundStyle(appIcon == design.rawValue ? .primary : .secondary)
                                    }
                                        .padding(.horizontal, 4).padding(.vertical, 10).frame(maxWidth: .infinity)
                                    .background(appIcon == design.rawValue ? Color.primary.opacity(colorScheme == .dark ? 0.085 : 0.075) : .clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                }
                                .buttonStyle(.plain).accessibilityLabel("Use \(design.title) app icon")
                                .accessibilityAddTraits(appIcon == design.rawValue ? .isSelected : [])
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .center).padding(.horizontal, 8).padding(.vertical, 12)
                    }

                    SettingsGroup("Dock and menu bar") {
                        SettingsRow("Show in Dock", detail: "Off keeps Vaelen in the menu bar only. Settings and the Workspace still open as windows.") {
                            Toggle("Show in Dock", isOn: $showInDock).labelsHidden().toggleStyle(SettingsPrototypeToggleStyle())
                        }
                        SettingsRow("Status badge", detail: "A small mark on the menu bar icon when something needs you, a site is shared, or an update runs.", leading: AnyView(SettingsStatusBadgePreview())) {
                            Toggle("Status badge", isOn: $statusBadge).labelsHidden().toggleStyle(SettingsPrototypeToggleStyle())
                        }.settingsTopDivider(inset: 52)
                        SettingsRow("Show running sites count", detail: "Adds a number next to the menu bar icon.") {
                            Toggle("Show running sites count", isOn: $runningCount).labelsHidden().toggleStyle(SettingsPrototypeToggleStyle())
                        }.settingsTopDivider(inset: 52)
                    }

                    SettingsGroup("Look") {
                        SettingsRow("Appearance") {
                            HStack(spacing: 2) {
                                ForEach([("system", "System"), ("light", "Light"), ("dark", "Dark")], id: \.0) { value, title in
                                    Button {
                                        appearance = value
                                    } label: {
                                        Text(title)
                                            .font(.system(size: 12, weight: .medium))
                                            .foregroundStyle(appearance == value ? .primary : .secondary)
                                            .frame(maxWidth: .infinity)
                                            .frame(height: 24)
                                            .background(appearance == value ? (colorScheme == .dark ? Color.white.opacity(0.17) : Color.white) : .clear, in: RoundedRectangle(cornerRadius: 6))
                                            .shadow(color: appearance == value ? Color.black.opacity(colorScheme == .dark ? 0.35 : 0.12) : .clear, radius: 1, y: 1)
                                    }
                                    .buttonStyle(.plain)
                                    .accessibilityAddTraits(appearance == value ? .isSelected : [])
                                }
                            }
                            .padding(2)
                            .frame(width: 210)
                            .background(Color.primary.opacity(colorScheme == .dark ? 0.085 : 0.075), in: RoundedRectangle(cornerRadius: 8))
                            .accessibilityElement(children: .contain)
                            .accessibilityLabel("Appearance")
                        }
                        SettingsRow("Accent colour", detail: "Daybreak matches the app icon. The others are optional.") {
                            HStack(spacing: 8) {
                                ForEach(VaelenAccent.allCases, id: \.self) { accent in
                                    Button {
                                        accentName = accent.rawValue
                                    } label: {
                                        ZStack {
                                            Circle()
                                                .fill(accent.swatchFill)
                                                .frame(width: 22, height: 22)
                                            if accentName == accent.rawValue {
                                                Circle().stroke(Color(nsColor: .windowBackgroundColor), lineWidth: 2).frame(width: 26, height: 26)
                                                Circle().stroke(accent.deepTint(for: colorScheme), lineWidth: 2).frame(width: 30, height: 30)
                                            }
                                        }
                                        .frame(width: 30, height: 30)
                                    }
                                    .buttonStyle(.plain).help(accent.rawValue.capitalized).accessibilityLabel(accent.rawValue.capitalized)
                                    .accessibilityAddTraits(accentName == accent.rawValue ? .isSelected : [])
                                }
                            }
                        }.settingsTopDivider(inset: 52)
                        SettingsRow("Transparency and motion", detail: "Vaelen follows Reduce Transparency and Reduce Motion in System Settings.") {
                            Button("Open Accessibility") { NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Accessibility-Display")!) }.buttonStyle(.borderless).foregroundStyle(.primary)
                        }.settingsTopDivider(inset: 12)
                    }

                    SettingsGroup("Notifications") {
                        SettingsRow("Show a notice when something fails", detail: "Appears under the menu bar icon and never takes focus.") {
                            Toggle("Failure notice", isOn: $failureNotice).labelsHidden().toggleStyle(SettingsPrototypeToggleStyle())
                        }
                        SettingsRow("Play a sound") {
                            Toggle("Play a sound", isOn: $failureSound).labelsHidden().toggleStyle(SettingsPrototypeToggleStyle())
                        }.settingsTopDivider(inset: 52)
                    }
                }
                .frame(maxWidth: 620, alignment: .leading).frame(maxWidth: .infinity, alignment: .topLeading).padding(.leading, 20).padding(.trailing, 28).padding(.top, 4).padding(.bottom, 32)
            }
        }
        .onAppear { NSApplication.shared.applicationIconImage = SettingsIconRenderer.applicationIcon(named: appIcon) }
    }
}

struct SettingsPrototypeToggleStyle: ToggleStyle {
    var width: CGFloat = 32
    var height: CGFloat = 18
    var knob: CGFloat = 14
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Capsule()
                .fill(configuration.isOn ? settingsAccentTint(for: colorScheme) : VaelenUI.strongFill(for: colorScheme))
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Circle()
                        .fill(.white)
                        .shadow(color: .black.opacity(0.12), radius: 1, y: 1)
                        .padding((height - knob) / 2)
                        .frame(width: knob + (height - knob), height: knob + (height - knob))
                }
                .frame(width: width, height: height)
                .overlay {
                    configuration.label.opacity(0)
                }
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

private struct SettingsStatusBadgePreview: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.075))
            Image(colorScheme == .dark ? "StatusBadgePreview" : "StatusBadgePreviewLight").renderingMode(.original).resizable().frame(width: 20, height: 20)
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}

enum SettingsIconRenderer {
    static func named(_ name: String) -> SettingsIconDesign {
        SettingsIconDesign(rawValue: name) ?? .daybreak
    }

    static func image(named name: String) -> NSImage {
        let assetName = "VaelenIcon\(SettingsIconRenderer.named(name).rawValue.capitalized)"
        let image = NSImage(named: NSImage.Name(assetName)) ?? NSImage(systemSymbolName: "app.dashed", accessibilityDescription: "Vaelen") ?? NSImage()
        image.size = NSSize(width: 128, height: 128)
        return image
    }

    static func image(for design: SettingsIconDesign) -> NSImage {
        image(named: design.rawValue)
    }

    static func applicationIcon(named name: String) -> NSImage? {
        applicationIcon(for: named(name))
    }

    static func applicationIcon(for design: SettingsIconDesign) -> NSImage? {
        guard design != .daybreak else { return nil }
        let asset = image(named: design.rawValue)
        let canvas = NSImage(size: NSSize(width: 128, height: 128))
        canvas.lockFocus()
        let inset: CGFloat = 100.0 / 1024 * 128
        let side = 128 - inset * 2
        let rect = NSRect(x: inset, y: inset, width: side, height: side)
        if let context = NSGraphicsContext.current?.cgContext {
            context.setShadow(offset: CGSize(width: 0, height: -5), blur: 12, color: NSColor.black.withAlphaComponent(0.28).cgColor)
        }
        asset.draw(in: rect)
        if let context = NSGraphicsContext.current?.cgContext {
            context.setShadow(offset: .zero, blur: 0)
        }
        asset.draw(in: rect)
        canvas.unlockFocus()
        canvas.size = NSSize(width: 128, height: 128)
        return canvas
    }
}
