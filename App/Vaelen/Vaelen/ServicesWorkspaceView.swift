import SwiftUI
import AppKit
import VaelenCore
import VaelenIPC

struct ServicesWorkspaceView: View {
    let model: AppModel
    @State private var selectedID: String?
    @State private var confirmation: ServiceConfirmation?
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openSettings) private var openSettingsScene

    private struct ServiceRowData: Identifiable {
        var id: String
        var name: String
        var kind: String
        var version: String?
        var statusText: String
        var isRunning: Bool
        var isBusy: Bool
        var core: Bool
        var tileColor: Color
        var tileSymbol: String
        var owners: [String]
    }

    private enum ServiceConfirmation: Identifiable {
        case stopMySQL
        case initializeMySQL
        case stopMailpit
        case stopMeilisearch

        var id: String {
            switch self {
            case .stopMySQL: "mysql-stop"
            case .initializeMySQL: "mysql-initialize"
            case .stopMailpit: "mailpit-stop"
            case .stopMeilisearch: "meilisearch-stop"
            }
        }

        var title: String {
            switch self {
            case .stopMySQL: "Stop MySQL?"
            case .initializeMySQL: "Initialize MySQL data directory?"
            case .stopMailpit: "Stop Mailpit?"
            case .stopMeilisearch: "Stop Meilisearch?"
            }
        }

        var button: String {
            switch self {
            case .stopMySQL: "Stop MySQL"
            case .initializeMySQL: "Initialize & Start"
            case .stopMailpit: "Stop Mailpit"
            case .stopMeilisearch: "Stop Meilisearch"
            }
        }

        var message: String {
            switch self {
            case .stopMySQL: "Projects depending on MySQL may lose their local database connection."
            case .initializeMySQL: "Core confirmed MySQL is not initialized. This creates Vaelen-managed database files at the reported data path; project files are not changed."
            case .stopMailpit: "The local inbox will be unavailable until Mailpit is started again."
            case .stopMeilisearch: "Local search requests from Laravel Scout will fail until Meilisearch is started again."
            }
        }

        var destructive: Bool {
            switch self {
            case .initializeMySQL: false
            default: true
            }
        }
    }

    var body: some View {
        Group {
            if let selectedID, let row = rows.first(where: { $0.id == selectedID }) {
                detail(row)
            } else {
                list
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear {
            if model.isSettingsFixture, let preselected = ProcessInfo.processInfo.environment["VAELEN_SETTINGS_SERVICE"], rows.contains(where: { $0.id == preselected }) {
                selectedID = preselected
            }
        }
        .confirmationDialog(confirmation?.title ?? "Confirm action", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
            if let confirmation {
                Button(confirmation.button, role: confirmation.destructive ? .destructive : nil) { perform(confirmation) }
                    .tint(confirmation.destructive ? .red : .accentColor)
                Button("Cancel", role: .cancel) { self.confirmation = nil }
            }
        } message: { Text(confirmation?.message ?? "") }
    }

    private var list: some View {
        SettingsPageScroll {
            HStack(spacing: 10) {
                Text("Services").font(.system(size: 15, weight: .semibold))
                Spacer()
                Menu {
                    Button("Add Service…") { openServicesSettings() }
                    Button("Back Up…") { openServicesSettings() }
                    Button("Restore…") { openServicesSettings() }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(VaelenUI.mediumFill(for: colorScheme), in: RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: VaelenUI.controlRadius, style: .continuous).stroke(VaelenUI.separator(for: colorScheme), lineWidth: 0.5))
                }
                .menuStyle(.borderlessButton)
                .tint(.secondary)
                .accessibilityLabel("Services actions")
            }
            if let error = model.serviceError {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
            }
            SettingsGroup("Services") {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    Button { selectedID = row.id } label: {
                        HStack(spacing: 12) {
                            tile(row, size: 36)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(row.name).font(.system(size: 13.5, weight: .medium))
                                Text(row.version.map { "\($0) · \(row.statusText)" } ?? row.statusText)
                                    .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer(minLength: 12)
                            ownerStack(row.owners)
                            if row.core {
                                Text("Always on")
                                    .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                                    .padding(.horizontal, 7).frame(height: 20)
                                    .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            } else {
                                Button(row.isRunning ? "Stop" : "Start") { setRunning(row.id, !row.isRunning) }
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(Color.primary)
                                    .buttonStyle(SettingsBorderedButtonStyle(height: 24))
                                    .disabled(row.isBusy || model.serviceOperation != nil)
                                    .accessibilityLabel("\(row.isRunning ? "Stop" : "Start") \(row.name)")
                            }
                            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12).padding(.vertical, 9)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .settingsTopDivider(shows: index > 0)
                    .accessibilityLabel("\(row.name), \(row.statusText)")
                }
            }
        }
    }

    private func detail(_ row: ServiceRowData) -> some View {
        SettingsPageScroll {
            HStack(spacing: 8) {
                Button { selectedID = nil } label: {
                    HStack(spacing: 2) {
                        Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold))
                        Text(row.name).font(.system(size: 15, weight: .semibold))
                    }
                }
                .buttonStyle(SettingsPlainButtonStyle())
                .foregroundStyle(.primary)
                .accessibilityLabel("Back to Services")
                Spacer()
                Menu {
                    if row.id == "mysql", let mysql = mysqlStatus {
                        Button("Open in TablePlus") { model.openMySQLInTablePlus(mysql) }
                            .disabled(mysql.health != "healthy")
                    }
                    if row.id == "mailpit" {
                        Button("Copy SMTP Host and Port") { copySMTP() }
                    }
                    Button("Back Up…") { openServicesSettings() }
                    Button("Restore…") { openServicesSettings() }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                }
                .menuStyle(.borderlessButton)
                .tint(.secondary)
                .accessibilityLabel("\(row.name) actions")
            }
            .padding(.top, 4)
            HStack(alignment: .center, spacing: 12) {
                tile(row, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(row.name).font(.system(size: 16, weight: .semibold))
                    Text(row.version.map { "\($0) · \(row.kind)" } ?? row.kind).font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
                Spacer()
                HStack(spacing: 6) {
                    Circle().fill(row.isRunning ? Color.green : Color.secondary).frame(width: 8, height: 8)
                    Text(detailStatusText(row)).font(.system(size: 12.5)).foregroundStyle(.secondary)
                }
            }
            HStack(spacing: 12) {
                factTile("State", detailStateWord(row))
                factTile("Port", detailPort(row).map { "\($0)" } ?? "—")
                factTile("Used by", row.owners.isEmpty ? "—" : row.owners.joined(separator: ", "))
            }
            SettingsGroup("Details") {
                ForEach(Array(detailRows(row).enumerated()), id: \.offset) { index, item in
                    SettingsRow(item.title, detail: displayPath(item.value)) {
                        if let action = item.action {
                            Button(action.title) { action.body() }
                                .font(.system(size: 12.5))
                                .buttonStyle(SettingsPlainButtonStyle())
                        }
                    }
                    .settingsTopDivider(shows: index > 0)
                }
            }
            if !row.core {
                HStack(spacing: 10) {
                    Group {
                        if row.isRunning {
                            Button("Stop") { setRunning(row.id, false) }
                                .buttonStyle(SettingsBorderedButtonStyle(height: 28))
                        } else {
                            Button("Start") { setRunning(row.id, true) }
                                .buttonStyle(SettingsBorderedButtonStyle(height: 28))
                        }
                    }
                    .disabled(row.isBusy || model.serviceOperation != nil)
                    if row.isRunning {
                        Button("Restart") { restart(row.id) }
                            .buttonStyle(SettingsBorderedButtonStyle(height: 28))
                            .disabled(model.serviceOperation != nil)
                    }
                }
            }
            if row.id == "mysql", mysqlStatus?.health == "not-initialized" {
                Button("Initialize & Start…") { confirmation = .initializeMySQL }
                    .buttonStyle(SettingsPrimaryButtonStyle(height: 28))
            }
        }
    }

    private func factTile(_ label: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(label).font(.system(size: 12)).foregroundStyle(.secondary)
            Text(value).font(.system(size: 14, weight: .semibold)).lineLimit(1)
        }
        .padding(.horizontal, 12).padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(VaelenUI.subtleFill(for: colorScheme), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func tile(_ row: ServiceRowData, size: CGFloat) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.22, style: .continuous).fill(row.tileColor).frame(width: size, height: size)
            Image(systemName: row.tileSymbol).font(.system(size: size * 0.42, weight: .medium)).foregroundStyle(.white)
        }
    }

    private func ownerStack(_ owners: [String]) -> some View {
        HStack(spacing: -6) {
            ForEach(Array(owners.prefix(3).enumerated()), id: \.offset) { _, name in
                Text(String(name.prefix(1)).uppercased())
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 20, height: 20)
                    .background(ownerColor(name), in: Circle())
                    .overlay(Circle().stroke(Color(nsColor: .controlBackgroundColor), lineWidth: 1.5))
            }
            if owners.count > 3 {
                Text("+\(owners.count - 3)")
                    .font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .background(VaelenUI.mediumFill(for: colorScheme), in: Circle())
            }
        }
        .accessibilityLabel(owners.isEmpty ? "" : "Used by \(owners.joined(separator: ", "))")
    }

    private func ownerColor(_ name: String) -> Color {
        let palette: [Color] = [Color(red: 0.93, green: 0.36, blue: 0.28), Color(red: 0.24, green: 0.49, blue: 0.72), Color(red: 0.43, green: 0.64, blue: 0.38), Color(red: 0.55, green: 0.36, blue: 0.72), Color(red: 0.85, green: 0.55, blue: 0.18)]
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[abs(sum) % palette.count]
    }

    private var observation: (RouterStatus?, DNSStatus?, TLSStatus?, MySQLStatus?, MailpitStatus?) {
        if case .running(_, _, _, let routing, let dns, let tls, _, let mysql, let mailpit) = model.state {
            return (routing, dns, tls, mysql, mailpit)
        }
        return (nil, nil, nil, nil, nil)
    }

    private var routerStatus: RouterStatus? { observation.0 }
    private var dnsStatus: DNSStatus? { observation.1 }
    private var tlsStatus: TLSStatus? { observation.2 }
    private var mysqlStatus: MySQLStatus? { observation.3 }
    private var mailpitStatus: MailpitStatus? { observation.4 }

    private var rows: [ServiceRowData] {
        var result: [ServiceRowData] = []
        if let router = routerStatus {
            let state = routerStateText(router)
            result.append(ServiceRowData(id: "caddy", name: "Web server", kind: "Web server", version: router.providerVersion.map { "Caddy \($0)" }, statusText: state.text, isRunning: state.running, isBusy: state.busy, core: true, tileColor: Color(red: 0.22, green: 0.48, blue: 0.65), tileSymbol: "globe", owners: []))
        }
        result.append(ServiceRowData(id: "dns", name: "DNS", kind: "DNS", version: nil, statusText: dnsStateText(), isRunning: dnsStatus?.responderState == .ownedRunning, isBusy: false, core: true, tileColor: Color(red: 0.30, green: 0.55, blue: 0.48), tileSymbol: "antenna.radiowaves.left.and.right", owners: []))
        if let mysql = mysqlStatus {
            result.append(ServiceRowData(id: "mysql", name: "MySQL", kind: "Databases", version: mysql.installedVersion, statusText: scaleText(state: mysql.state.rawValue, health: mysql.health, port: mysql.port), isRunning: mysql.state == .running, isBusy: mysql.state == .starting, core: false, tileColor: Color(red: 0.18, green: 0.43, blue: 0.62), tileSymbol: "cylinder.split.1x2", owners: owners(forKind: .mysql)))
        }
        if let entry = primaryInstance(kind: .postgresql) {
            result.append(instanceRow(entry, id: "postgresql", name: "PostgreSQL", kind: "Databases", color: Color(red: 0.24, green: 0.42, blue: 0.60)))
        }
        if let entry = primaryInstance(kind: .valkey) {
            result.append(instanceRow(entry, id: "valkey", name: "Valkey", kind: "Cache and queues", color: Color(red: 0.76, green: 0.27, blue: 0.23)))
        }
        if let meilisearch = model.meilisearchStatus {
            result.append(ServiceRowData(id: "meilisearch", name: "Meilisearch", kind: "Search", version: meilisearch.installedVersion, statusText: scaleText(state: meilisearch.state.rawValue, health: meilisearch.health, port: meilisearch.port), isRunning: meilisearch.state == .running, isBusy: false, core: false, tileColor: Color(red: 0.93, green: 0.45, blue: 0.55), tileSymbol: "magnifyingglass", owners: []))
        }
        if let mailpit = mailpitStatus {
            result.append(ServiceRowData(id: "mailpit", name: "Mailpit", kind: "Mail", version: mailpit.installedVersion, statusText: scaleText(state: mailpit.state.rawValue, health: mailpit.health, port: mailpit.smtpPort), isRunning: mailpit.state == .running, isBusy: mailpit.state == .starting, core: false, tileColor: Color(red: 0.85, green: 0.48, blue: 0.16), tileSymbol: "envelope.fill", owners: owners(forKind: .mailpit)))
        }
        return result
    }

    private func instanceRow(_ entry: ServiceInstanceInventoryEntryWire, id: String, name: String, kind: String, color: Color) -> ServiceRowData {
        let port = endpointPort(entry.instance.endpoint)
        let running = entry.assessedHealth == "healthy"
        let text = running ? "Running · \(port)" : entry.assessedHealth == "stopped" ? "Stopped" : (entry.assessedHealth ?? "Stopped")
        return ServiceRowData(id: id, name: name, kind: kind, version: entry.instance.packageIdentifier, statusText: text, isRunning: running, isBusy: false, core: false, tileColor: color, tileSymbol: id == "valkey" ? "bolt.fill" : "cylinder.split.1x2", owners: owners(forEntries: [entry]))
    }

    private func primaryInstance(kind: ProjectServiceKind) -> ServiceInstanceInventoryEntryWire? {
        guard let inventory = model.popoverServiceInstanceInventory else { return nil }
        return inventory.entries.first { $0.instance.kind == kind }
    }

    private func owners(forKind kind: ProjectServiceKind) -> [String] {
        var names: [String] = []
        for report in model.projectReports {
            if let bindings = report.serviceBindings, bindings.contains(where: { $0.binding.kind == kind }), !names.contains(report.identity.name) {
                names.append(report.identity.name)
            }
        }
        if kind == .mailpit {
            for report in model.projectReports where report.desired.mailpit == true {
                if !names.contains(report.identity.name) { names.append(report.identity.name) }
            }
        }
        return names
    }

    private func owners(forEntries entries: [ServiceInstanceInventoryEntryWire]) -> [String] {
        var names: [String] = []
        for entry in entries {
            for owner in entry.owners {
                if case .project(let id, _, _) = owner, let project = model.projects.first(where: { $0.id == id.rawValue }), !names.contains(project.name) {
                    names.append(project.name)
                }
            }
        }
        if names.isEmpty, let kind = entries.first?.instance.kind {
            names = owners(forKind: kind)
        }
        return names
    }

    private func endpointPort(_ endpoint: ServiceInstanceEndpointWire) -> Int {
        switch endpoint {
        case .mysql(let port), .postgresql(let port), .redis(let port), .valkey(let port): port
        case .mailpit(let smtpPort, _): smtpPort
        }
    }

    private func routerStateText(_ router: RouterStatus) -> (text: String, running: Bool, busy: Bool) {
        switch router.state {
        case .running: ("Running · \(VaelenNetworkPorts.standardHTTP) · \(VaelenNetworkPorts.standardHTTPS)", true, false)
        case .degraded: ("Degraded", false, false)
        case .stopped: ("Stopped", false, false)
        @unknown default: ("Stopped", false, false)
        }
    }

    private func dnsStateText() -> String {
        guard let dns = dnsStatus else { return "Not configured" }
        switch dns.state {
        case .installed: return dns.responderState == .ownedRunning ? ".test resolver · Running · \(dns.port)" : "Stopped"
        case .notInstalled, .unavailable: return "Not configured"
        case .unhealthy: return "Unhealthy"
        case .installing, .removing: return "Working…"
        case .conflict: return "Conflict"
        @unknown default: return "Not configured"
        }
    }

    private func tlsStateText() -> String {
        switch tlsStatus?.state {
        case .trusted: "Running"
        case .absent: "Not configured"
        case .createdButUntrusted: "Not trusted"
        case .unhealthy: "Unhealthy"
        case .ownershipMismatch: "Ownership mismatch"
        case .none: "Not configured"
        @unknown default: "Not configured"
        }
    }

    private func scaleText(state: String, health: String, port: Int) -> String {
        switch state {
        case "starting", "stopping": "Working…"
        case "running": health == "healthy" ? "Running · \(port)" : "Running"
        case "installed": "Stopped"
        case "notInstalled": health == "not-installed" || health.isEmpty ? "Not installed" : health
        case "unhealthy": "Unhealthy"
        case "conflict": "Conflict"
        default: health.isEmpty ? "Stopped" : health
        }
    }

    private func detailStateWord(_ row: ServiceRowData) -> String {
        if row.isRunning { return "Running" }
        if row.isBusy { return "Working" }
        if row.statusText.hasPrefix("Not") { return row.statusText }
        if row.statusText.hasPrefix("Failed") { return "Failed" }
        if row.statusText.hasPrefix("Error") { return "Error" }
        if row.statusText.hasPrefix("Stopped") { return "Stopped" }
        return row.statusText
    }

    private func detailStatusText(_ row: ServiceRowData) -> String {
        if let port = detailPort(row), row.isRunning { return "Running · \(port)" }
        return detailStateWord(row)
    }

    private func detailPort(_ row: ServiceRowData) -> Int? {
        let value: Int?
        switch row.id {
        case "mysql": value = mysqlStatus?.port
        case "mailpit": value = mailpitStatus?.smtpPort
        case "meilisearch": value = model.meilisearchStatus?.port
        case "dns": value = dnsStatus?.port
        case "postgresql": value = primaryInstance(kind: .postgresql).map { endpointPort($0.instance.endpoint) }
        case "valkey": value = primaryInstance(kind: .valkey).map { endpointPort($0.instance.endpoint) }
        default: value = nil
        }
        return value
    }

    private struct DetailItem {
        var title: String
        var value: String
        var action: (title: String, body: () -> Void)?
    }

    private func detailRows(_ row: ServiceRowData) -> [DetailItem] {
        switch row.id {
        case "caddy":
            guard let router = routerStatus else { return [] }
            return [
                DetailItem(title: "Version", value: router.providerVersion ?? "—", action: nil),
                DetailItem(title: "Provider", value: router.provider, action: nil),
                DetailItem(title: "Routes", value: "\(router.routeCount)", action: nil)
            ]
        case "dns":
            let dns = dnsStatus
            return [
                DetailItem(title: "Port", value: dns.map { "\($0.port)" } ?? "—", action: nil),
                DetailItem(title: "Ownership", value: dns?.ownership.rawValue ?? "—", action: nil),
                DetailItem(title: "Resolver", value: dns?.resolverContent ?? "—", action: nil)
            ]
        case "tls":
            return [DetailItem(title: "State", value: tlsStateText(), action: nil)]
        case "mysql":
            guard let mysql = mysqlStatus else { return [] }
            var items = [DetailItem(title: "Version", value: mysql.installedVersion ?? "—", action: nil)]
            if !mysql.datadir.isEmpty {
                items.append(DetailItem(title: "Data directory", value: mysql.datadir, action: ("Reveal Data…", { reveal(URL(fileURLWithPath: mysql.datadir)) })))
                items.append(DetailItem(title: "Log", value: mysqlLogPath(mysql.datadir), action: ("Reveal Log", { reveal(URL(fileURLWithPath: mysqlLogPath(mysql.datadir))) })))
            }
            if !mysql.socket.isEmpty { items.append(DetailItem(title: "Socket", value: mysql.socket, action: nil)) }
            items.append(DetailItem(title: "PID", value: mysql.pid.map { "\($0)" } ?? "—", action: nil))
            if let uptime = mysql.uptime {
                let started = Date().addingTimeInterval(-TimeInterval(uptime))
                let formatter = DateFormatter()
                formatter.locale = Locale(identifier: "en_US_POSIX")
                formatter.dateFormat = Calendar.current.isDateInToday(started) ? "'Today' HH:mm" : "d MMM HH:mm"
                items.append(DetailItem(title: "Started at", value: formatter.string(from: started), action: nil))
            } else {
                items.append(DetailItem(title: "Uptime", value: "—", action: nil))
            }
            return items
        case "postgresql", "valkey":
            guard let entry = primaryInstance(kind: row.id == "postgresql" ? .postgresql : .valkey) else { return [] }
            var items = [
                DetailItem(title: "Version", value: entry.instance.packageIdentifier, action: nil),
                DetailItem(title: "Instance", value: entry.instance.name.value, action: nil),
                DetailItem(title: "Endpoint", value: "127.0.0.1:\(endpointPort(entry.instance.endpoint))", action: nil),
                DetailItem(title: "Data directory", value: entry.instance.dataDirectory, action: ("Reveal Data…", { reveal(URL(fileURLWithPath: entry.instance.dataDirectory)) }))
            ]
            return items
        case "mailpit":
            guard let mailpit = mailpitStatus else { return [] }
            return [
                DetailItem(title: "Version", value: mailpit.installedVersion ?? "—", action: nil),
                DetailItem(title: "SMTP", value: "127.0.0.1:\(mailpit.smtpPort)", action: ("Copy SMTP", { copySMTP() })),
                DetailItem(title: "HTTP", value: mailpit.uiEndpoint ?? "—", action: nil),
                DetailItem(title: "Database", value: mailpit.database, action: nil),
                DetailItem(title: "PID", value: mailpit.pid.map { "\($0)" } ?? "—", action: nil)
            ]
        case "meilisearch":
            guard let meilisearch = model.meilisearchStatus else { return [] }
            return [
                DetailItem(title: "Version", value: meilisearch.installedVersion ?? "—", action: nil),
                DetailItem(title: "Endpoint", value: meilisearch.endpoint, action: nil),
                DetailItem(title: "Data directory", value: meilisearch.dataDirectory, action: ("Reveal Data…", { reveal(URL(fileURLWithPath: meilisearch.dataDirectory)) })),
                DetailItem(title: "PID", value: meilisearch.pid.map { "\($0)" } ?? "—", action: nil)
            ]
        default:
            return []
        }
    }

    private func mysqlLogPath(_ datadir: String) -> String {
        let root = URL(fileURLWithPath: datadir).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return root.appendingPathComponent("logs/modules/mysql/mysql.log").path
    }

    private func copySMTP() {
        guard let mailpit = mailpitStatus else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("smtp://127.0.0.1:\(mailpit.smtpPort)", forType: .string)
    }

    private func reveal(_ url: URL) {
        let target = FileManager.default.fileExists(atPath: url.path) ? url : url.deletingLastPathComponent()
        NSWorkspace.shared.activateFileViewerSelecting([target])
    }

    private func setRunning(_ id: String, _ running: Bool) {
        switch id {
        case "mysql":
            if running {
                if mysqlStatus?.health == "not-initialized" { confirmation = .initializeMySQL }
                else { Task { await model.startMySQL() } }
            } else { confirmation = .stopMySQL }
        case "mailpit":
            if running { Task { await model.startMailpit() } } else { confirmation = .stopMailpit }
        case "meilisearch":
            if running { Task { await model.startMeilisearch() } } else { confirmation = .stopMeilisearch }
        case "postgresql":
            if let entry = primaryInstance(kind: .postgresql) { Task { await model.setPopoverServiceInstanceRunning(entry, running: running) } }
        case "valkey":
            if let entry = primaryInstance(kind: .valkey) { Task { await model.setPopoverServiceInstanceRunning(entry, running: running) } }
        default: break
        }
    }

    private func restart(_ id: String) {
        switch id {
        case "mysql": Task { await model.stopMySQL(); await model.startMySQL() }
        case "mailpit": Task { await model.stopMailpit(); await model.startMailpit() }
        case "meilisearch": Task { await model.stopMeilisearch(); await model.startMeilisearch() }
        case "postgresql", "valkey":
            if let entry = primaryInstance(kind: id == "postgresql" ? .postgresql : .valkey) {
                Task { await model.setPopoverServiceInstanceRunning(entry, running: false); await model.setPopoverServiceInstanceRunning(entry, running: true) }
            }
        default: break
        }
    }

    private func perform(_ confirmation: ServiceConfirmation) {
        switch confirmation {
        case .stopMySQL: Task { await model.stopMySQL() }
        case .initializeMySQL: Task { await model.startMySQL() }
        case .stopMailpit: Task { await model.stopMailpit() }
        case .stopMeilisearch: Task { await model.stopMeilisearch() }
        }
        self.confirmation = nil
    }

    private func openServicesSettings() {
        SettingsWindowActivation.openSettings { openSettingsScene() }
    }
}
