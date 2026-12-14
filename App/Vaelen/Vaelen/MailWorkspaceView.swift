import SwiftUI
import AppKit
import UniformTypeIdentifiers
import VaelenIPC
import VaelenCore

struct MailWorkspaceView: View {
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @State private var copiedMessage: String?

    private var mailpit: MailpitStatus? { model.mailpitStatus }
    private var isRunning: Bool { mailpit?.state == .running }
    private var smtpHost: String { mailpit == nil ? "—" : "127.0.0.1" }
    private var smtpPort: Int? { mailpit?.smtpPort }
    private var canStart: Bool { mailpit?.state == .installed || mailpit?.state == .stopped }
    private var emptyTitle: String {
        switch mailpit?.state {
        case .notInstalled: return "Set Up Local Mail"
        case .starting: return "Starting Mailpit"
        case .unhealthy: return "Mailpit Needs Attention"
        case .conflict: return "Mailpit Port Conflict"
        case .installed, .stopped: return "Mailpit Is Stopped"
        case .running: return "Mailpit UI Unavailable"
        case .none: return "Mail Status Unavailable"
        }
    }
    private var emptyDescription: String {
        switch mailpit?.state {
        case .notInstalled: return "Install Mailpit to capture messages sent by your local projects."
        case .starting: return "Vaelen is starting the local inbox."
        case .unhealthy, .conflict: return mailpit?.health ?? "Check Mailpit status in Services for details."
        case .installed, .stopped: return "Start Mailpit to open your local development inbox."
        case .running: return "Vaelen could not validate the Mailpit web address."
        case .none: return model.refreshError ?? "Vaelen Core has not provided Mailpit status yet."
        }
    }
    private var selectedSummary: MailpitMessageSummary? {
        guard let id = model.mailSelectedMessageID else { return nil }
        return model.mailMessages.first { $0.id == id }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            switch model.state {
            case .connecting:
                ProgressView("Connecting to Vaelen Core…").frame(maxWidth: .infinity, maxHeight: .infinity)
            case .unavailable:
                ContentUnavailableView("Core Unavailable", systemImage: "exclamationmark.triangle", description: Text(model.coreLaunchError ?? "Vaelen Core could not be reached."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .incompatible(let reason):
                ContentUnavailableView("Core Needs Attention", systemImage: "exclamationmark.triangle", description: Text(reason))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .running:
                serviceContent
            }
        }
        .onChange(of: mailpit?.state) { _, state in
            if state == .running { Task { await model.refreshMailMessages() } }
        }
        .task {
            await model.refresh()
            if isRunning { await model.refreshMailMessages() }
        }
    }

    @ViewBuilder
    private var serviceContent: some View {
        if isRunning {
            if let selectedSummary {
                messageDetail(selectedSummary)
            } else {
                inbox
            }
        } else if model.mailpitStatus == nil {
            ContentUnavailableView("Mail Status Unavailable", systemImage: "exclamationmark.triangle", description: Text(model.refreshError ?? "Vaelen Core has not provided Mailpit status yet."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView {
                Label(emptyTitle, systemImage: "envelope.badge")
            } description: {
                Text(emptyDescription)
            } actions: {
                if mailpit?.state == .notInstalled {
                    Button("Install Mailpit") { Task { await model.installMailpit() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28))
                } else if canStart {
                    Button("Start Mailpit") { Task { await model.startMailpit() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28))
                        .disabled(model.serviceOperation != nil)
                } else if mailpit?.state == .starting || model.serviceOperation != nil {
                    ProgressView(model.serviceOperation ?? "Starting Mailpit…")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var inbox: some View {
        SettingsPageScroll {
            smtpGroup
            SettingsGroup("Inbox — All Projects") {
                if model.mailInboxLoading && model.mailMessages.isEmpty {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Reading the Mailpit inbox…").font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(12)
                } else if let error = model.mailInboxError, model.mailMessages.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).padding(12)
                } else if model.mailMessages.isEmpty {
                    Text("No mail yet. Messages sent to this SMTP endpoint appear here.")
                        .font(.caption).foregroundStyle(.secondary).padding(12)
                } else {
                    ForEach(Array(model.mailMessages.enumerated()), id: \.element.id) { index, message in
                        inboxRow(message, showsDivider: index > 0)
                    }
                }
            }
            if let copiedMessage {
                Text(copiedMessage).font(.caption).foregroundStyle(.secondary)
            }
            if let error = model.serviceError {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func inboxRow(_ message: MailpitMessageSummary, showsDivider: Bool) -> some View {
        let senderName = message.from.displayName.components(separatedBy: " <").first ?? message.from.displayName
        let snippet = message.snippet.count > 28 ? String(message.snippet.prefix(28)) + "…" : message.snippet
        return SettingsRow(message.subject.isEmpty ? "(No subject)" : message.subject, detail: "\(senderName) · \(message.from.address) — \(snippet)", leading: AnyView(
            ZStack {
                RoundedRectangle(cornerRadius: 6, style: .continuous).fill(VaelenUI.subtleFill(for: colorScheme))
                Image(systemName: "envelope").font(.system(size: 11)).foregroundStyle(.primary)
            }.frame(width: 28, height: 28)
        ), control: {
            if !message.isRead {
                Circle().fill(settingsAccentTint(for: colorScheme)).frame(width: 7, height: 7)
            }
            Text(mailTime(message.created)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            if message.attachmentCount > 0 {
                Text("PDF").font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 7).frame(height: 20)
                    .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(.tertiary)
        }, onTitleTap: { model.mailSelectedMessageID = message.id })
        .settingsTopDivider(shows: showsDivider)
        .contentShape(Rectangle())
        .accessibilityLabel("\(message.subject), from \(message.from.displayName)")
    }

    @ViewBuilder
    private func messageDetail(_ summary: MailpitMessageSummary) -> some View {
        let detail = model.mailMessageDetails[summary.id]
        SettingsPageScroll {
            HStack(alignment: .top, spacing: 10) {
                Button { model.mailSelectedMessageID = nil } label: {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back to inbox")
                VStack(alignment: .leading, spacing: 3) {
                    Text(summary.subject.isEmpty ? "(No subject)" : summary.subject).font(.system(size: 15, weight: .semibold))
                    Text("\(summary.from.displayName) · to \(summary.to.map(\.address).joined(separator: ", ")) · \(mailTime(summary.created))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                Button("Delete", role: .destructive) {
                    Task { await model.deleteMailMessage(id: summary.id) }
                }
                .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: VaelenUI.controlRadius))
                .settingsDestructiveTint()
            }
            SettingsGroup("Headers") {
                headerRow("From", value: summary.from.address, showsDivider: false)
                headerRow("To", value: summary.to.map(\.address).joined(separator: ", "), showsDivider: true)
                headerRow("Subject", value: summary.subject, showsDivider: true)
                headerRow("Date", value: mailFullDate(summary.created), showsDivider: true)
            }
            SettingsGroup("Message") {
                Group {
                    if let detail {
                        Text(detail.text.isEmpty ? strippedHTML(detail.html) : detail.text)
                            .font(.system(size: 13))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                    } else {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Reading message…").font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(14)
                    }
                }
            }
            if let detail, !detail.attachments.isEmpty {
                SettingsGroup("Attachments") {
                    ForEach(Array(detail.attachments.enumerated()), id: \.element.id) { index, attachment in
                        SettingsRow(attachment.fileName, detail: "\(attachment.contentType) · \(ByteCountFormatter.string(fromByteCount: Int64(attachment.size), countStyle: .file))") {
                            Button("Download") { downloadAttachment(summary.id, attachment) }
                                .buttonStyle(SettingsBorderedButtonStyle(height: 24, cornerRadius: VaelenUI.controlRadius))
                        }
                        .settingsTopDivider(shows: index > 0)
                    }
                }
            }
            if let error = model.mailInboxError {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
        .task(id: summary.id) { _ = await model.mailMessageDetail(id: summary.id) }
    }

    private func headerRow(_ label: String, value: String, showsDivider: Bool) -> some View {
        SettingsRow(label, detail: value) {
            Button { copy(value, label: "\(label) copied") } label: {
                SettingsCopyGlyph(size: 14)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Copy \(label)")
        }
        .settingsTopDivider(shows: showsDivider)
    }

    private var smtpGroup: some View {
        SettingsGroup("SMTP") {
            SettingsRow("127.0.0.1 · port \(smtpPort.map(String.init) ?? "—")", detail: "No encryption · from any local site. Mailpit stores messages here until Vaelen quits.") {
                Button("Copy SMTP…") {
                    guard let smtpPort else { return }
                    copy("MAIL_HOST=\(smtpHost)\nMAIL_PORT=\(smtpPort)\nMAIL_ENCRYPTION=null\nMAIL_USERNAME=null\nMAIL_PASSWORD=null", label: "SMTP settings copied")
                }
                .buttonStyle(SettingsBorderedButtonStyle(height: 24, cornerRadius: VaelenUI.controlRadius))
                .disabled(smtpPort == nil)
                Button("Copy .env") {
                    guard let smtpPort else { return }
                    copy("MAIL_MAILER=smtp\nMAIL_HOST=\(smtpHost)\nMAIL_PORT=\(smtpPort)\nMAIL_USERNAME=null\nMAIL_PASSWORD=null\nMAIL_ENCRYPTION=null\nMAIL_FROM_ADDRESS=hello@example.test\nMAIL_FROM_NAME=\"${APP_NAME}\"", label: ".env snippet copied")
                }
                .buttonStyle(SettingsBorderedButtonStyle(height: 24, cornerRadius: VaelenUI.controlRadius))
                .disabled(smtpPort == nil)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text("Mail").font(.system(size: 15, weight: .semibold))
            Circle().fill(isRunning ? Color.green : Color.secondary).frame(width: 7, height: 7)
            Text(serviceStatusTitle).font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
            Spacer()
            Menu {
                if isRunning {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refreshMailMessages() } }
                        .disabled(model.mailInboxLoading)
                    Button("Open Mailpit UI in Browser", systemImage: "safari") { openBrowser() }
                    Divider()
                    Button("Stop Mailpit", systemImage: "stop.fill") { Task { await model.stopMailpit() } }
                        .disabled(model.serviceOperation != nil)
                } else if mailpit?.state == .notInstalled {
                    Button("Install Mailpit") { Task { await model.installMailpit() } }
                        .disabled(model.serviceOperation != nil)
                } else if canStart {
                    Button("Start Mailpit") { Task { await model.startMailpit() } }
                        .disabled(model.serviceOperation != nil)
                }
            } label: { Image(systemName: "ellipsis").foregroundStyle(.secondary).frame(width: 28, height: 28) }
            .menuStyle(.borderlessButton)
            .tint(.secondary)
            .accessibilityLabel("Mail actions")
        }
        .padding(.horizontal, 20).frame(height: 40)
        .background(VaelenUI.windowBackground(for: colorScheme))
        .overlay(alignment: .bottom) { Rectangle().fill(VaelenUI.separator(for: colorScheme)).frame(height: 0.5) }
    }

    private var serviceStatusTitle: String {
        switch model.state {
        case .connecting: return "Connecting to Vaelen Core"
        case .unavailable: return "Vaelen Core unavailable"
        case .incompatible: return "Vaelen Core needs attention"
        case .running:
            switch mailpit?.state {
            case .notInstalled: return "Mailpit is not installed"
            case .installed, .stopped: return "Mailpit is stopped"
            case .starting: return "Mailpit is starting"
            case .running: return "Mailpit is running"
            case .unhealthy: return "Mailpit needs attention"
            case .conflict: return "Mailpit has a port conflict"
            case .none: return "Mailpit status unavailable"
            }
        }
    }

    private func mailTime(_ date: Date?) -> String {
        guard let date else { return "" }
        if Calendar.current.isDateInToday(date) {
            let formatter = DateFormatter()
            formatter.dateFormat = "HH:mm"
            return formatter.string(from: date)
        }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        let formatter = DateFormatter()
        formatter.dateFormat = "d MMM"
        return formatter.string(from: date)
    }

    private func mailFullDate(_ date: Date?) -> String {
        guard let date else { return "—" }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "d MMM yyyy, HH:mm"
        return formatter.string(from: date)
    }

    private func strippedHTML(_ html: String) -> String {
        guard !html.isEmpty else { return "" }
        var text = html.replacingOccurrences(of: "<[^>]+>", with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: "&nbsp;", with: " ")
        text = text.replacingOccurrences(of: "&amp;", with: "&")
        text = text.replacingOccurrences(of: "&lt;", with: "<")
        text = text.replacingOccurrences(of: "&gt;", with: ">")
        text = text.replacingOccurrences(of: "&quot;", with: "\"")
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.joined(separator: "\n")
    }

    private func downloadAttachment(_ messageID: String, _ attachment: MailpitAttachment) {
        Task {
            guard let data = await model.mailAttachmentData(messageID: messageID, partID: attachment.partID) else { return }
            let panel = NSSavePanel()
            panel.nameFieldStringValue = attachment.fileName
            panel.canCreateDirectories = true
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    private func copy(_ value: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedMessage = label
    }

    private func openBrowser() {
        guard let raw = mailpit?.uiEndpoint, let url = URL(string: raw) else { return }
        NSWorkspace.shared.open(url)
    }
}
