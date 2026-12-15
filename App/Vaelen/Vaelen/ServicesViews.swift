import SwiftUI
import AppKit
import VaelenIPC
import VaelenCore

private struct ServicePresentation {
    let title: String
    let symbol: String
    let tint: Color

    init(_ title: String, _ symbol: String, _ tint: Color) {
        self.title = title
        self.symbol = symbol
        self.tint = tint
    }
}

private struct ServiceIconButton: View {
    enum Emphasis { case start, stop }

    let label: String
    let systemImage: String
    var emphasis: Emphasis? = nil
    var disabled = false
    let action: () -> Void
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovered = false
    @FocusState private var focused: Bool

    private var emphasisTint: Color? {
        switch emphasis {
        case .start: return colorScheme == .light ? Color(hex: 0x398258) : Color(hex: 0x79C895)
        case .stop: return colorScheme == .light ? Color(hex: 0xB44F46) : Color(hex: 0xE98578)
        case nil: return nil
        }
    }

    private var feedbackVisible: Bool { hovered || focused }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 22, height: 24)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .foregroundStyle(disabled ? Color.primary.opacity(0.38) : (emphasisTint ?? Color.primary.opacity(0.78)))
        .disabled(disabled)
        .focused($focused)
        .focusable()
        .background {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(feedbackVisible ? (emphasisTint ?? VaelenUI.daybreakTint(for: colorScheme)).opacity(0.12) : .clear)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(feedbackVisible ? (emphasisTint ?? VaelenUI.daybreakTint(for: colorScheme)).opacity(0.38) : .clear, lineWidth: 1)
        }
        .onHover { hovered = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct ServiceSwitch: View {
    let title: String
    let isOn: Bool
    var isDisabled = false
    var helpText: String? = nil
    let action: (Bool) -> Void
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        Toggle(title, isOn: Binding(
            get: { isOn },
            set: { value in if value != isOn && !isDisabled { action(value) } }
        ))
        .labelsHidden()
        .toggleStyle(SettingsPrototypeToggleStyle(width: 32, height: 18, knob: 14))
        .help(helpText ?? title)
        .accessibilityLabel(title)
        .accessibilityAddTraits(isDisabled ? .isButton : [])
    }
}

private func serviceTileColor(_ title: String) -> Color {
    switch title {
    case "MySQL": Color(hex: 0x2F6E9E)
    case "Web server", "DNS": Color(hex: 0x3B3F46)
    case let title where title.hasPrefix("PostgreSQL"): Color(hex: 0x3D6A99)
    case let title where title.hasPrefix("Valkey"): Color(hex: 0xC2453B)
    case "Meilisearch": Color(hex: 0xD3456E)
    case "Mailpit": Color(hex: 0x2E8C67)
    default: Color(hex: 0x777982)
    }
}

struct StartingServicesCard: View {
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme

    private struct Row {
        let glyph: ProtoGlyph.Kind
        let title: String
        let version: String?
        let state: String
        let tint: Color
    }

    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                ServiceRow(glyph: row.glyph, title: row.title, version: row.version, state: row.state, stateSymbol: "", stateTint: row.tint, showsSeparator: index < rows.count - 1) { EmptyView() }
            }
        }
        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous).stroke(Color(nsColor: .separatorColor).opacity(0.35), lineWidth: 0.5))
        .accessibilityElement(children: .contain)
    }

    private var rows: [Row] {
        let startingTint = VaelenUI.daybreakTint(for: colorScheme)
        let waitingTint = VaelenUI.tertiaryLabel(for: colorScheme)
        var result: [Row] = [
            Row(glyph: .web, title: "Web server", version: nil, state: "Starting", tint: startingTint),
            Row(glyph: .clock, title: "DNS", version: nil, state: "Starting", tint: startingTint),
            Row(glyph: .db, title: "MySQL", version: nil, state: "Waiting", tint: waitingTint),
        ]
        if let entry = model.popoverServiceInstanceInventory?.entries.first(where: { $0.instance.kind == .postgresql })
            ?? model.popoverServiceInstanceInventory?.entries.first(where: { $0.instance.kind == .valkey }) {
            result.append(Row(glyph: entry.instance.kind == .valkey ? .bolt : .db, title: entry.instance.kind == .valkey ? "Valkey" : "PostgreSQL", version: nil, state: "Waiting", tint: waitingTint))
        } else {
            result.append(Row(glyph: .db, title: "PostgreSQL", version: nil, state: "Waiting", tint: waitingTint))
        }
        return result
    }
}

private struct ServiceRow<Actions: View>: View {
    let glyph: ProtoGlyph.Kind
    let title: String
    let version: String?
    let state: String
    let stateSymbol: String
    let stateTint: Color
    let pending: Bool
    let busy: Bool
    var showsSeparator: Bool = true
    var dimmed: Bool = false
    @ViewBuilder var actions: Actions
    @Environment(\.colorScheme) private var colorScheme

    let tileColor: Color

    init(glyph: ProtoGlyph.Kind, title: String, version: String?, state: String, stateSymbol: String, stateTint: Color, pending: Bool = false, busy: Bool = false, showsSeparator: Bool = true, dimmed: Bool = false, @ViewBuilder actions: () -> Actions) {
        self.glyph = glyph
        self.tileColor = serviceTileColor(title)
        self.title = title
        self.version = version
        self.state = state
        self.stateSymbol = stateSymbol
        self.stateTint = stateTint
        self.pending = pending
        self.busy = busy
        self.showsSeparator = showsSeparator
        self.dimmed = dimmed
        self.actions = actions()
    }

    private var dimmedOpacity: Double {
        if pending || busy { return 0.45 }
        return 1
    }

    var body: some View {
        HStack(spacing: 12) {
            ProtoGlyph(kind: glyph, size: 14, strokeWidth: 1.8, color: .white)
                .frame(width: 20, height: 20)
                .background(tileColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                .opacity(dimmed ? 0.6 : 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 4) {
                    Text(title).font(VaelenUI.bodyText).foregroundStyle(dimmed ? VaelenUI.secondaryLabel(for: colorScheme) : VaelenUI.primaryLabel(for: colorScheme)).lineLimit(1)
                    if let version {
                        Text(version).font(VaelenUI.detailText).foregroundStyle(VaelenUI.tertiaryLabel(for: colorScheme)).lineLimit(1)
                    }
                }
                HStack(spacing: 5) {
                    if pending {
                        Circle().fill(VaelenUI.tertiaryLabel(for: colorScheme)).frame(width: 7, height: 7)
                        Text("Checking").font(VaelenUI.detailText).foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme))
                    } else {
                        Circle().fill(stateTint).frame(width: 7, height: 7)
                        Text(state).font(VaelenUI.detailText).foregroundStyle(VaelenUI.secondaryLabel(for: colorScheme))
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            actions
        }
        .padding(.horizontal, 12)
        .frame(minHeight: 48)
        .opacity(dimmedOpacity)
        .overlay(alignment: .bottom) {
            if showsSeparator {
                Rectangle()
                    .fill(Color.primary.opacity(colorScheme == .light ? 0.08 : 0.1))
                    .frame(height: 0.5)
                    .padding(.leading, 44)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

struct ServicesView: View {
    let routing: RouterStatus?
    let dns: DNSStatus?
    let mysql: MySQLStatus?
    let mailpit: MailpitStatus?
    let model: AppModel
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        servicesList
    }

    private var servicesList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: VaelenUI.spacing8) {
                VStack(spacing: 0) {
                    caddyRow
                    dnsRow
                    mysqlRow
                    postgresqlRows
                    valkeyRows
                    meilisearchRow
                    mailpitRow
                }
                .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius, style: .continuous))

                if let operation = model.serviceOperation {
                    VaelenStatusLabel(operation, systemImage: "arrow.triangle.2.circlepath", tint: .secondary)
                        .font(.caption)
                        .padding(.top, VaelenUI.spacing8)
                }
                if let error = model.startupServiceIssueMessage {
                    VaelenStatusLabel(error, systemImage: "exclamationmark.triangle", tint: .red)
                        .font(.caption)
                        .padding(.top, VaelenUI.spacing8)
                }
                if let error = model.popoverServiceInstanceInventoryError {
                    VaelenStatusLabel(error, systemImage: "exclamationmark.triangle", tint: VaelenUI.attention)
                        .font(VaelenUI.detailText)
                        .padding(.top, VaelenUI.spacing8)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .task { await model.refreshPopoverServiceInstanceInventory(force: true) }
    }

    private func resolved(_ value: ServicePresentation?, readLabel: String, present: Bool) -> (ServicePresentation, Bool) {
        let pending = !present && model.isServiceReadPending(readLabel)
        if let value { return (value, false) }
        if pending { return (.init("Checking", "circle.dotted", .secondary), true) }
        return (.init("Unavailable", "exclamationmark.triangle", VaelenUI.attention), false)
    }

    private var mysqlRow: some View {
        let pending = model.isServiceReadPending("MySQL") && mysql == nil
        let state = resolved(mysql.map(mysqlState), readLabel: "MySQL", present: mysql != nil).0
        let busy = model.serviceOperationIs(for: "MySQL")
        return ServiceRow(glyph: .db, title: "MySQL", version: mysql?.selectedVersion ?? mysql?.installedVersion, state: mysql?.state == .running ? "Running · \(mysql?.port ?? 3306)" : state.title, stateSymbol: state.symbol, stateTint: state.tint, pending: pending, busy: busy) {
            HStack(spacing: 3) {
                ServiceSwitch(title: "MySQL", isOn: mysql?.state == .running, isDisabled: mysql == nil || mysql?.state == .notInstalled || busy || pending) { value in
                    Task { if value { await model.startMySQL() } else { await model.stopMySQL() } }
                }
            }
        }
    }

    private var caddyRow: some View {
        let pending = model.isServiceReadPending("routing") && routing == nil
        let state = resolved(routing.map(routingState), readLabel: "routing", present: routing != nil).0
        let busy = model.serviceOperationIs(for: "Caddy")
        return ServiceRow(glyph: .web, title: "Web server", version: nil, state: routing?.state == .running ? "Running · 80 · 443" : state.title, stateSymbol: state.symbol, stateTint: state.tint, pending: pending, busy: busy) {
            HStack(spacing: 3) {
                ServiceSwitch(title: "Web server", isOn: routing?.state == .running, isDisabled: true, helpText: "Required by every site") { _ in }
            }
        }
    }

    private var postgresqlRows: some View {
        let entries = model.popoverServiceInstanceInventory?.entries.filter { $0.instance.kind == .postgresql } ?? []
        return ForEach(entries, id: \.identity) { entry in
            instanceRow(entry, title: "PostgreSQL", glyph: .db)
        }
    }

    private var valkeyRows: some View {
        let entries = model.popoverServiceInstanceInventory?.entries.filter { $0.instance.kind == .valkey } ?? []
        return ForEach(entries, id: \.identity) { entry in
            instanceRow(entry, title: "Valkey", glyph: .bolt)
        }
    }

    private func instanceRow(_ entry: ServiceInstanceInventoryEntryWire, title: String, glyph: ProtoGlyph.Kind) -> some View {
        let health = entry.assessedHealth ?? "unavailable"
        let running = health == "healthy"
        let port: Int = switch entry.instance.endpoint {
        case .postgresql(let port), .valkey(let port): port
        case .mysql(let port), .redis(let port): port
        case .mailpit(let smtpPort, _): smtpPort
        }
        let stateTitle = running ? "Running · \(port)" : health == "stopped" ? "Stopped" : health == "catalog-only" ? "Unavailable" : "Needs attention"
        let status = ServicePresentation(stateTitle, running ? "checkmark.circle.fill" : health == "stopped" ? "pause.circle" : "exclamationmark.triangle", running ? VaelenUI.running : health == "stopped" ? .secondary : VaelenUI.attention)
        let busy = model.serviceOperationIs(for: title)
        return ServiceRow(glyph: glyph, title: entry.instance.name.value == "default" ? title : "\(title) · \(entry.instance.name.value)", version: entry.instance.packageIdentifier, state: status.title, stateSymbol: status.symbol, stateTint: status.tint, busy: busy) {
            ServiceSwitch(title: "\(title) \(entry.instance.name.value)", isOn: running, isDisabled: health == "catalog-only" || health == "identity-unverified" || busy) { value in
                Task { await model.setPopoverServiceInstanceRunning(entry, running: value) }
            }
        }
    }

    private var meilisearchRow: some View {
        let status = model.meilisearchStatus
        let pending = model.isServiceReadPending("Meilisearch") && status == nil
        let state: ServicePresentation
        switch status?.state {
        case .running where status?.health == "healthy": state = .init("Running · \(VaelenNetworkPorts.meilisearchHTTP)", "checkmark.circle.fill", VaelenUI.running)
        case .installed, .stopped: state = .init("Stopped", "pause.circle", .secondary)
        case .notInstalled: state = .init("Not installed", "circle", .secondary)
        case .conflict, .unhealthy: state = .init("Needs attention", "exclamationmark.triangle", VaelenUI.attention)
        default: state = resolved(nil, readLabel: "Meilisearch", present: status != nil).0
        }
        let busy = model.serviceOperationIs(for: "Meilisearch")
        return ServiceRow(glyph: .search, title: "Meilisearch", version: status?.installedVersion, state: state.title, stateSymbol: state.symbol, stateTint: state.tint, pending: pending, busy: busy) {
            HStack(spacing: 3) {
                ServiceSwitch(title: "Meilisearch", isOn: status?.state == .running, isDisabled: status == nil || status?.state == .notInstalled || pending) { value in
                    Task { if value { await model.startMeilisearch() } else { await model.stopMeilisearch() } }
                }
            }
        }
    }

    private var mailpitRow: some View {
        let pending = model.isServiceReadPending("Mailpit") && mailpit == nil
        let state = resolved(mailpit.map(mailpitState), readLabel: "Mailpit", present: mailpit != nil).0
        let busy = model.serviceOperationIs(for: "Mailpit")
        return ServiceRow(glyph: .mail, title: "Mailpit", version: mailpit?.installedVersion, state: mailpit?.state == .running ? "Running · 1025 · 8025" : state.title, stateSymbol: state.symbol, stateTint: state.tint, pending: pending, busy: busy, showsSeparator: false) {
            HStack(spacing: 3) {
                if mailpit?.state == .running, let unread = model.mailUnreadCount, unread > 0 {
                    Button("\(unread) new") {
                        model.workspaceMailRequested = true
                        SettingsWindowActivation.openWorkspace { openWindow(id: "workspace") }
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(VaelenUI.primaryLabel(for: colorScheme))
                    .padding(.horizontal, 10)
                    .frame(height: 24)
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
                    .help("Open Mail")
                }
                ServiceSwitch(title: "Mailpit", isOn: mailpit?.state == .running, isDisabled: mailpit == nil || mailpit?.state == .notInstalled || busy || pending) { value in
                    Task { if value { await model.startMailpit() } else { await model.stopMailpit() } }
                }
            }
        }
    }

    private var dnsRow: some View {
        let pending = model.isServiceReadPending("DNS") && dns == nil
        let control = dns.map { ServiceControlPresentation.dns(status: $0, savedOn: model.savedServiceIntents?.contains("dns"), blockedReason: model.startupIssue(for: "dns")) }
        let state = control.map { ServicePresentation($0.title, serviceSymbol($0.title), serviceTint($0.title)) }
        let resolvedState = resolved(state, readLabel: "DNS", present: dns != nil).0
        let busy = model.serviceOperationIs(for: "DNS")
        let isRunning = dns?.state == .installed && dns?.ownership == .vaelen && dns?.responderState == .ownedRunning
        return ServiceRow(glyph: .clock, title: "DNS", version: nil, state: isRunning ? "Running · 53" : resolvedState.title, stateSymbol: resolvedState.symbol, stateTint: isRunning ? VaelenUI.running : resolvedState.tint, pending: pending, busy: busy) {
            HStack(spacing: 3) {
                if dns != nil {
                    ServiceSwitch(title: "DNS", isOn: isRunning, isDisabled: true, helpText: "Required by every site") { _ in }
                } else if !pending {
                    ServiceIconButton(label: "Refresh DNS status", systemImage: "arrow.clockwise") { Task { await model.refresh() } }
                }
            }
        }
    }

    private func mysqlState(_ mysql: MySQLStatus) -> ServicePresentation {
        switch mysql.state {
        case .running where mysql.health == "healthy": return .init("Running", "checkmark.circle.fill", VaelenUI.running)
        case .notInstalled: return .init("Not installed", "circle", .secondary)
        case .conflict, .unhealthy: return .init("Needs attention", "exclamationmark.triangle", VaelenUI.attention)
        case .stopped, .installed: return .init("Stopped", "pause.circle", .secondary)
        default: return .init(mysql.state.rawValue.capitalized, "arrow.triangle.2.circlepath", .secondary)
        }
    }

    private func mailpitState(_ mailpit: MailpitStatus) -> ServicePresentation {
        switch mailpit.state {
        case .running where mailpit.health == "healthy": return .init("Running", "checkmark.circle.fill", VaelenUI.running)
        case .notInstalled: return .init("Not installed", "circle", .secondary)
        case .conflict, .unhealthy: return .init("Needs attention", "exclamationmark.triangle", VaelenUI.attention)
        case .stopped, .installed: return .init("Stopped", "pause.circle", .secondary)
        default: return .init(mailpit.state.rawValue.capitalized, "arrow.triangle.2.circlepath", .secondary)
        }
    }

    private func routingState(_ routing: RouterStatus) -> ServicePresentation {
        routing.state == .running && routing.health == .healthy ? .init("Running", "checkmark.circle.fill", VaelenUI.running) : (routing.state == .stopped ? .init("Stopped", "pause.circle", .secondary) : .init("Needs attention", "exclamationmark.triangle", VaelenUI.attention))
    }

    private func serviceSymbol(_ title: String) -> String {
        if title == "Needs attention" || title == "State unavailable" { return "exclamationmark.triangle" }
        if title.localizedCaseInsensitiveContains("start") || title.localizedCaseInsensitiveContains("check") { return "arrow.triangle.2.circlepath" }
        if title.hasPrefix("On") || title == "Enabled" || title == "Ready" || title == "Trusted" { return "checkmark.circle.fill" }
        if title == "Off" || title == "Stopped" || title == "Disabled" { return "pause.circle" }
        return "circle"
    }

    private func serviceTint(_ title: String) -> Color {
        if title == "Needs attention" || title == "State unavailable" { return VaelenUI.attention }
        if title == "Running" || title.hasPrefix("On") || title == "Enabled" || title == "Trusted" { return VaelenUI.running }
        return .secondary
    }

}

private struct LocalCATrustDetailsView: View {
    let fingerprint: String?
    let certificatePath: String?
    let explanation: String
    let manualSteps: String?
    let onBack: () -> Void
    @State private var copiedFingerprint = false

    var body: some View {
        VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
            HStack {
                Button("Back to Services", systemImage: "chevron.backward", action: onBack)
                    .keyboardShortcut(.cancelAction)
                    .accessibilityHint("Returns to the Services list and keeps the Vaelen popover open.")
                Spacer()
            }

            ScrollView {
                VStack(alignment: .leading, spacing: VaelenUI.spacing12) {
                    Text("Manage Local CA Trust")
                        .font(.system(size: 12, weight: .semibold))
                        .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: VaelenUI.spacing8) {
                        if let fingerprint, !fingerprint.isEmpty {
                            Text("CA certificate SHA-256")
                                .font(.system(size: 12, weight: .semibold))
                            Text(fingerprint)
                                .font(.system(.caption, design: .monospaced))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityLabel("CA certificate SHA-256 fingerprint: \(fingerprint)")
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(fingerprint, forType: .string)
                                copiedFingerprint = true
                            } label: {
                                Label(copiedFingerprint ? "Copied" : "Copy SHA-256", systemImage: copiedFingerprint ? "checkmark" : "doc.on.doc")
                            }
                            .accessibilityLabel(copiedFingerprint ? "Fingerprint copied" : "Copy CA SHA-256 fingerprint")
                            .accessibilityHint("Copies the full CA certificate fingerprint to the clipboard.")
                            .accessibilityIdentifier("localCATrust.copyFingerprint")
                        } else {
                            VaelenStatusLabel("CA fingerprint unavailable. Do not change any Keychain trust setting.", systemImage: "exclamationmark.triangle", tint: .orange)
                                .font(.caption)
                        }

                        if let certificatePath, !certificatePath.isEmpty {
                            Text("Certificate file: \(certificatePath)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(VaelenUI.spacing8)
                    .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: VaelenUI.cardRadius))

                    Text(explanation)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled)
                        .accessibilityLabel("Why automatic trust removal is unavailable and safe manual Keychain instructions")
                    if let manualSteps {
                        Text(manualSteps)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .textSelection(.enabled)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, VaelenUI.spacing6)
            }
            .accessibilityLabel("Local CA trust details")
        }
        .padding(VaelenUI.spacing12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

}
