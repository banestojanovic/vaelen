import SwiftUI
import AppKit
import WebKit
import VaelenIPC
import VaelenCore

struct MailWorkspaceView: View {
    let model: AppModel
    @State private var copiedMessage: String?
    @State private var webViewError: String?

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
            settingsBar
        }
        .navigationTitle("Mail")
        .toolbar { if isRunning { ToolbarItem { Button("Open in Browser", systemImage: "safari") { openBrowser() } } } }
        .onChange(of: mailpit?.uiEndpoint) { _, _ in webViewError = nil }
        .onChange(of: mailpit?.state) { _, state in
            if state == .running { Task { await model.refresh() } }
        }
        .task { await model.refresh() }
    }

    @ViewBuilder
    private var serviceContent: some View {
        if isRunning, let endpoint = managedEndpoint {
                MailpitWebView(url: endpoint, onExternalNavigation: openExternal, onFailure: { webViewError = $0 })
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if let webViewError {
                    HStack {
                        Label(webViewError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                        Spacer()
                        Button("Open in Browser", systemImage: "safari") { NSWorkspace.shared.open(endpoint) }
                    }
                    .font(.caption).padding(10)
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
                        Button("Install Mailpit") { Task { await model.installMailpit() } }.buttonStyle(.borderedProminent)
                    } else if canStart {
                        Button("Start Mailpit") { Task { await model.startMailpit() } }.buttonStyle(.borderedProminent)
                            .disabled(model.serviceOperation != nil)
                    } else if mailpit?.state == .starting || model.serviceOperation != nil {
                        ProgressView(model.serviceOperation ?? "Starting Mailpit…")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "envelope").font(.title2).foregroundStyle(.tint)
                .frame(width: 42, height: 42).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 11))
            VStack(alignment: .leading, spacing: 3) {
                Text("Mail").font(.title2.weight(.semibold))
                Label(serviceStatusTitle, systemImage: isRunning ? "checkmark.circle.fill" : "circle")
                    .font(.caption).foregroundStyle(isRunning ? .green : .secondary)
            }
            Spacer()
            if isRunning {
                Button("Stop", systemImage: "stop.fill") { Task { await model.stopMailpit() } }
                    .disabled(model.serviceOperation != nil)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .background(.bar)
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

    private var settingsBar: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("SMTP settings").font(.headline)
                Spacer()
                if let copiedMessage { Text(copiedMessage).font(.caption).foregroundStyle(.secondary) }
            }
            HStack(spacing: 18) {
                setting("Host", value: smtpHost)
                setting("Port", value: smtpPort.map(String.init) ?? "—")
                setting("Encryption", value: "None")
                setting("Authentication", value: "None")
                Spacer(minLength: 4)
                Button("Copy SMTP", systemImage: "doc.on.doc") {
                    guard let smtpPort else { return }
                    copy("MAIL_HOST=\(smtpHost)\nMAIL_PORT=\(smtpPort)\nMAIL_ENCRYPTION=null\nMAIL_USERNAME=null\nMAIL_PASSWORD=null", label: "SMTP settings copied")
                }
                .disabled(smtpPort == nil)
                Button("Copy .env", systemImage: "doc.on.doc") {
                    guard let smtpPort else { return }
                    copy("MAIL_MAILER=smtp\nMAIL_HOST=\(smtpHost)\nMAIL_PORT=\(smtpPort)\nMAIL_USERNAME=null\nMAIL_PASSWORD=null\nMAIL_ENCRYPTION=null\nMAIL_FROM_ADDRESS=hello@example.test\nMAIL_FROM_NAME=\"${APP_NAME}\"", label: ".env snippet copied")
                }
                .disabled(smtpPort == nil)
            }
            Text("Mailpit is a shared local inbox. Messages sent to this SMTP endpoint appear above.")
                .font(.caption).foregroundStyle(.secondary)
            if let error = model.serviceError {
                Label(error, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
            }
        }
        .padding(.horizontal, 22).padding(.vertical, 14)
        .background(.bar)
    }

    private func setting(_ title: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            Text(value).font(.system(.callout, design: .monospaced)).textSelection(.enabled)
        }
    }

    private var managedEndpoint: URL? {
        guard let raw = mailpit?.uiEndpoint, let url = URL(string: raw),
              url.scheme == "http", url.host == "127.0.0.1", url.port != nil else { return nil }
        return url
    }

    private func copy(_ value: String, label: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedMessage = label
    }

    private func openBrowser() {
        guard let endpoint = managedEndpoint else { return }
        NSWorkspace.shared.open(endpoint)
    }

    private func openExternal(_ url: URL) { NSWorkspace.shared.open(url) }
}

private struct MailpitWebView: NSViewRepresentable {
    let url: URL
    let onExternalNavigation: (URL) -> Void
    let onFailure: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(url: url, onExternalNavigation: onExternalNavigation, onFailure: onFailure) }

    func makeNSView(context: Context) -> WKWebView {
        let view = WKWebView(frame: .zero)
        view.navigationDelegate = context.coordinator
        view.load(URLRequest(url: url))
        return view
    }

    func updateNSView(_ view: WKWebView, context: Context) {
        context.coordinator.url = url
        if view.url?.host != url.host || view.url?.port != url.port { view.load(URLRequest(url: url)) }
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        var url: URL
        let onExternalNavigation: (URL) -> Void
        let onFailure: (String) -> Void

        init(url: URL, onExternalNavigation: @escaping (URL) -> Void, onFailure: @escaping (String) -> Void) {
            self.url = url
            self.onExternalNavigation = onExternalNavigation
            self.onFailure = onFailure
        }

        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void) {
            guard let target = navigationAction.request.url else { decisionHandler(.cancel); return }
            if target.scheme == "http", target.host == url.host, target.port == url.port {
                decisionHandler(.allow)
            } else if navigationAction.navigationType == .linkActivated {
                onExternalNavigation(target)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onFailure(error.localizedDescription) }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { onFailure(error.localizedDescription) }
    }
}
