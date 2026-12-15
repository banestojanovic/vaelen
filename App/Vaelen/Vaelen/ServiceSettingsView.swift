import SwiftUI
import AppKit
import VaelenCore
import VaelenIPC

struct LocalProxyFormValidation {
    let hostnameError: String?
    let upstreamError: String?
    let isReady: Bool

    init(hostname: String, upstreamURL: String, proxies: [LocalProxyWire]?) {
        let hasBothValues = !hostname.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !upstreamURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard hasBothValues else {
            hostnameError = nil
            upstreamError = nil
            isReady = false
            return
        }

        let hostnameValidation = try? LocalProxyConfiguration(hostname: hostname, upstreamURL: "http://127.0.0.1:1")
        let duplicate = hostnameValidation.map { validated in
            (proxies ?? []).contains { $0.hostname.caseInsensitiveCompare(validated.hostname) == .orderedSame }
        } ?? false
        hostnameError = hostnameValidation == nil
            ? Self.hostnameError(hostname: hostname)
            : duplicate ? "A proxy already uses this hostname." : nil

        let upstreamValidation = try? LocalProxyConfiguration(hostname: "vaelen-validation.test", upstreamURL: upstreamURL)
        upstreamError = upstreamValidation == nil ? Self.upstreamError(upstreamURL: upstreamURL) : nil

        isReady = proxies != nil && hostnameError == nil && upstreamError == nil
            && (try? LocalProxyConfiguration(hostname: hostname, upstreamURL: upstreamURL)) != nil
    }

    private static func hostnameError(hostname: String) -> String {
        do { _ = try LocalProxyConfiguration(hostname: hostname, upstreamURL: "http://127.0.0.1:1") }
        catch LocalProxyError.invalidHostname(let message) { return message }
        catch {}
        return "Use a valid local hostname ending in .test."
    }

    private static func upstreamError(upstreamURL: String) -> String {
        do { _ = try LocalProxyConfiguration(hostname: "vaelen-validation.test", upstreamURL: upstreamURL) }
        catch LocalProxyError.invalidUpstreamURL(let message) { return message }
        catch {}
        return "Use an HTTP loopback URL with an explicit port."
    }
}

private struct ServiceDescriptor: Identifiable {
    let id: String
    let name: String
    let version: String?
    let kind: String
    let colorHex: UInt32
    let symbol: String
    let core: Bool

    var displayTitle: String { version.map { "\(name) \($0)" } ?? name }
}

private struct ServiceStatus {
    let text: String
    let dotColor: Color
    let isOn: Bool
    let switchEnabled: Bool
    let pending: Bool
    let unknown: Bool
}

struct ServicesSettingsView: View {
    let model: AppModel
    var listResetToken = 0
    @Environment(\.openWindow) private var openWindow
    @Environment(\.colorScheme) private var colorScheme
    @State private var selectedServiceID: String?
    @State private var showingBackupFlow = false
    @State private var showingAddService = false
    @State private var copiedEnvironmentID: String?
    @State private var confirmation: ServiceConfirmation?
    @State private var initialLoadComplete: Bool
    @State private var selectedBackupInstanceID: String?
    @State private var backupDestinationFolder: URL?
    @State private var restoreBundleURL: URL?
    @State private var restoreBundleWarning: String?

    init(model: AppModel, listResetToken: Int = 0) {
        self.model = model
        self.listResetToken = listResetToken
        let preselected = ProcessInfo.processInfo.environment["VAELEN_SETTINGS_SERVICE"]
        _selectedServiceID = State(initialValue: preselected?.isEmpty == false ? preselected : nil)
        _showingAddService = State(initialValue: ProcessInfo.processInfo.environment["VAELEN_SETTINGS_SHEET"] == "add")
        _initialLoadComplete = State(initialValue: model.popoverServiceInstanceInventory != nil && model.mariaDBStatus != nil && model.mongoDBStatus != nil && model.typesenseStatus != nil && model.minioStatus != nil)
    }

    private var observation: (CoreStatusResponse, PHPVersionsResult?, RouterStatus?, DNSStatus?, TLSStatus?, StandardPortsStatus?, MySQLStatus?, MailpitStatus?)? {
        if case .running(let status, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = model.state {
            return (status, php, routing, dns, tls, ports, mysql, mailpit)
        }
        return nil
    }

    private var instanceEntries: [ServiceInstanceInventoryEntryWire] {
        model.popoverServiceInstanceInventory?.entries ?? []
    }

    private func instanceEntries(kind: ProjectServiceKind) -> [ServiceInstanceInventoryEntryWire] {
        instanceEntries.filter { $0.instance.kind == kind }
    }

    private func primaryInstance(kind: ProjectServiceKind) -> ServiceInstanceInventoryEntryWire? {
        let entries = instanceEntries(kind: kind)
        return entries.first { $0.assessedHealth == "healthy" } ?? entries.first
    }

    private var descriptors: [ServiceDescriptor] {
        var result: [ServiceDescriptor] = [
            ServiceDescriptor(id: "caddy", name: "Web server", version: "Caddy \(observation?.2?.providerVersion ?? "2.10")", kind: "Web", colorHex: 0x3B3F46, symbol: "macwindow", core: true),
            ServiceDescriptor(id: "dns", name: "DNS", version: ".test resolver", kind: "Web", colorHex: 0x3B3F46, symbol: "clock", core: true),
            ServiceDescriptor(id: "mysql", name: "MySQL", version: mysqlStatus?.installedVersion, kind: "Databases", colorHex: 0x2F6E9E, symbol: "cylinder.split.1x2.fill", core: false),
            ServiceDescriptor(id: "mariadb", name: "MariaDB", version: model.mariaDBStatus?.installedVersion, kind: "Databases", colorHex: 0x5E4A3A, symbol: "cylinder.split.1x2", core: false),
            ServiceDescriptor(id: "mongodb", name: "MongoDB", version: model.mongoDBStatus?.installedVersion, kind: "Databases", colorHex: 0x3A7D44, symbol: "cylinder.split.1x2", core: false),
            ServiceDescriptor(id: "meilisearch", name: "Meilisearch", version: model.meilisearchStatus?.installedVersion, kind: "Cache and search", colorHex: 0xD3456E, symbol: "magnifyingglass", core: false),
            ServiceDescriptor(id: "typesense", name: "Typesense", version: model.typesenseStatus?.installedVersion, kind: "Cache and search", colorHex: 0x4E58C9, symbol: "magnifyingglass.circle.fill", core: false),
            ServiceDescriptor(id: "minio", name: "MinIO", version: model.minioStatus?.installedVersion, kind: "Cache and search", colorHex: 0xB5354A, symbol: "externaldrive.fill", core: false),
            ServiceDescriptor(id: "mailpit", name: "Mailpit", version: model.mailpitStatus?.installedVersion, kind: "Mail", colorHex: 0x2E8C67, symbol: "envelope.fill", core: false)
        ]
        if model.postgresqlPackageInstalled || !instanceEntries(kind: .postgresql).isEmpty {
            result.insert(ServiceDescriptor(id: "postgresql", name: "PostgreSQL", version: instanceVersion(primaryInstance(kind: .postgresql)) ?? PostgreSQLServiceModule.installedVersion, kind: "Databases", colorHex: 0x3D6A99, symbol: "cylinder.split.1x2.fill", core: false), at: 3)
        }
        if !instanceEntries(kind: .valkey).isEmpty {
            let valkeyIndex = result.firstIndex { $0.id == "meilisearch" } ?? result.count
            result.insert(ServiceDescriptor(id: "valkey", name: "Valkey", version: instanceVersion(primaryInstance(kind: .valkey)), kind: "Cache and search", colorHex: 0xC2453B, symbol: "bolt.fill", core: false), at: valkeyIndex)
        }
        return result.filter { descriptor in
            switch descriptor.id {
            case "mariadb": return packageVisible(model.mariaDBStatus?.state.rawValue, installedVersion: model.mariaDBStatus?.installedVersion, readKey: "MariaDB")
            case "mongodb": return packageVisible(model.mongoDBStatus?.state.rawValue, installedVersion: model.mongoDBStatus?.installedVersion, readKey: "MongoDB")
            case "typesense": return packageVisible(model.typesenseStatus?.state.rawValue, installedVersion: model.typesenseStatus?.installedVersion, readKey: "Typesense")
            case "minio": return packageVisible(model.minioStatus?.state.rawValue, installedVersion: model.minioStatus?.installedVersion, readKey: "MinIO")
            default: return true
            }
        }
    }

    private func instanceVersion(_ entry: ServiceInstanceInventoryEntryWire?) -> String? {
        guard let entry else { return nil }
        let identifier = entry.instance.packageIdentifier
        let prefix = "\(entry.instance.kind.rawValue)-"
        return identifier.hasPrefix(prefix) ? String(identifier.dropFirst(prefix.count)) : identifier
    }

    private func packageVisible(_ state: String?, installedVersion: String?, readKey: String) -> Bool {
        if model.isServiceReadPending(readKey) { return true }
        guard let state else { return true }
        return installedVersion != nil || state != "notInstalled"
    }

    private func descriptor(id: String) -> ServiceDescriptor? {
        descriptors.first { $0.id == id }
    }

    private var mysqlStatus: MySQLStatus? { observation?.6 }
    private var mailpitStatus: MailpitStatus? { observation?.7 ?? model.mailpitStatus }

    private func busyText(for id: String) -> String? {
        ServiceControlPresentation.busyText(operation: model.serviceOperation, serviceID: id)
    }

    private func status(for id: String) -> ServiceStatus {
        let ok = Color(hex: 0x2FA84F)
        let warn = Color(hex: 0xD98A12)
        let idle = Color.secondary
        if let busy = busyText(for: id) {
            return ServiceStatus(text: busy, dotColor: .purple, isOn: id == "mysql" ? mysqlStatus?.state == .running : false, switchEnabled: false, pending: true, unknown: false)
        }
        switch id {
        case "caddy":
            guard let s = observation?.2 else { return pendingStatus("routing") }
            let portsActive = observation?.5?.forwardingActive == true
            let portText = portsActive ? "80 · 443" : "\(observation?.5?.httpPort ?? 80) · \(observation?.5?.httpsPort ?? 443)"
            if s.state == .running && s.health == .healthy { return ServiceStatus(text: "Running · \(portText)", dotColor: ok, isOn: true, switchEnabled: false, pending: false, unknown: false) }
            if s.state == .running { return ServiceStatus(text: "Needs attention", dotColor: warn, isOn: true, switchEnabled: false, pending: false, unknown: false) }
            if model.caddyPackagesLoaded && model.caddyInstalledVersions.isEmpty { return ServiceStatus(text: "Not installed", dotColor: idle, isOn: false, switchEnabled: false, pending: false, unknown: false) }
            return ServiceStatus(text: "Stopped", dotColor: idle, isOn: false, switchEnabled: false, pending: false, unknown: false)
        case "dns":
            guard let s = observation?.3 else { return pendingStatus("DNS") }
            let p = dnsPresentation(s)
            let healthy = s.responderState == .ownedRunning && s.health == "healthy"
            return ServiceStatus(text: healthy ? "Running · \(s.port)" : p.title, dotColor: healthy ? ok : warn, isOn: healthy, switchEnabled: false, pending: false, unknown: false)
        case "mysql":
            guard let s = mysqlStatus else { return pendingStatus("MySQL") }
            return packageStatus(state: s.state.rawValue, health: s.health, portText: "\(s.port)", pendingKey: "MySQL", installed: s.installedVersion != nil, pid: s.pid)
        case "mailpit":
            guard let s = mailpitStatus else { return pendingStatus("Mailpit") }
            return packageStatus(state: s.state.rawValue, health: s.health, portText: "\(s.smtpPort) · \(s.httpPort)", pendingKey: "Mailpit", installed: s.installedVersion != nil, pid: s.pid)
        case "meilisearch":
            guard let s = model.meilisearchStatus else { return pendingStatus("Meilisearch") }
            return packageStatus(state: s.state.rawValue, health: s.health, portText: "\(s.port)", pendingKey: "Meilisearch", installed: s.installedVersion != nil, pid: s.pid)
        case "mariadb":
            guard let s = model.mariaDBStatus else { return pendingStatus("MariaDB") }
            return packageStatus(state: s.state.rawValue, health: s.health, portText: "\(s.port)", pendingKey: "MariaDB", installed: s.installedVersion != nil, pid: s.pid)
        case "mongodb":
            guard let s = model.mongoDBStatus else { return pendingStatus("MongoDB") }
            return packageStatus(state: s.state.rawValue, health: s.health, portText: "\(s.port)", pendingKey: "MongoDB", installed: s.installedVersion != nil, pid: s.pid)
        case "typesense":
            guard let s = model.typesenseStatus else { return pendingStatus("Typesense") }
            return packageStatus(state: s.state.rawValue, health: s.health, portText: "\(s.port)", pendingKey: "Typesense", installed: s.installedVersion != nil, pid: s.pid)
        case "minio":
            guard let s = model.minioStatus else { return pendingStatus("MinIO") }
            return packageStatus(state: s.state.rawValue, health: s.health, portText: "\(s.s3Port)", pendingKey: "MinIO", installed: s.installedVersion != nil, pid: s.pid)
        case "postgresql", "valkey":
            let kind: ProjectServiceKind = id == "postgresql" ? .postgresql : .valkey
            guard let entry = primaryInstance(kind: kind) else { return ServiceStatus(text: (kind == .postgresql && model.postgresqlPackageInstalled) || (kind == .valkey && model.valkeyPackageInstalled) ? "Installed" : "Not installed", dotColor: idle, isOn: false, switchEnabled: false, pending: false, unknown: false) }
            let healthy = entry.assessedHealth == "healthy"
            let port = instancePort(entry)
            let health = entry.assessedHealth ?? "stopped"
            let text = healthy ? "Running · \(port)" : health == "data-directory-invalid" ? "Data missing" : health == "recovery-required" ? "Needs recovery" : health == "identity-unverified" ? "Needs attention" : "Stopped"
            let dotColor = healthy ? ok : ["data-directory-invalid", "recovery-required", "identity-unverified"].contains(health) ? warn : idle
            return ServiceStatus(text: text, dotColor: dotColor, isOn: healthy, switchEnabled: true, pending: false, unknown: false)
        default:
            return ServiceStatus(text: "Stopped", dotColor: idle, isOn: false, switchEnabled: false, pending: false, unknown: false)
        }
    }

    private func pendingStatus(_ readKey: String) -> ServiceStatus {
        let pending = model.isServiceReadPending(readKey) || isConnecting
        return ServiceStatus(text: pending ? "Checking…" : "Unavailable", dotColor: pending ? .purple : .secondary, isOn: false, switchEnabled: false, pending: pending, unknown: !pending)
    }

    private func packageStatus(state: String, health: String, portText: String, pendingKey: String, installed: Bool, pid: Int32? = nil) -> ServiceStatus {
        let ok = Color(hex: 0x2FA84F)
        let warn = Color(hex: 0xD98A12)
        if model.isServiceReadPending(pendingKey) || isConnecting {
            return ServiceStatus(text: "Checking…", dotColor: .purple, isOn: false, switchEnabled: false, pending: true, unknown: false)
        }
        switch state {
        case "running" where health == "healthy":
            return ServiceStatus(text: "Running · \(portText)", dotColor: ok, isOn: true, switchEnabled: true, pending: false, unknown: false)
        case "running":
            return ServiceStatus(text: "Needs attention", dotColor: warn, isOn: true, switchEnabled: true, pending: false, unknown: false)
        case "notInstalled":
            return ServiceStatus(text: "Not installed", dotColor: .secondary, isOn: false, switchEnabled: false, pending: false, unknown: false)
        case "installed", "stopped":
            return ServiceStatus(text: "Stopped", dotColor: .secondary, isOn: false, switchEnabled: true, pending: false, unknown: false)
        default:
            return ServiceStatus(text: "Needs attention", dotColor: warn, isOn: pid != nil, switchEnabled: installed, pending: false, unknown: false)
        }
    }

    private var isConnecting: Bool {
        if case .connecting = model.state { return true }
        return false
    }

    private func instancePort(_ entry: ServiceInstanceInventoryEntryWire) -> Int {
        switch entry.instance.endpoint {
        case .postgresql(let port): return port
        case .valkey(let port): return port
        case .mysql(let port): return port
        case .redis(let port): return port
        case .mailpit(let smtpPort, _): return smtpPort
        }
    }

    private func setServiceRunning(_ id: String, _ running: Bool) {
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
        case "mariadb":
            if running { Task { await model.startMariaDB() } } else { confirmation = .stopMariaDB }
        case "mongodb":
            if running { Task { await model.startMongoDB() } } else { confirmation = .stopMongoDB }
        case "typesense":
            if running { Task { await model.startTypesense() } } else { confirmation = .stopTypesense }
        case "minio":
            if running { Task { await model.startMinIO() } } else { confirmation = .stopMinIO }
        case "postgresql":
            if let entry = primaryInstance(kind: .postgresql) { Task { await model.setPopoverServiceInstanceRunning(entry, running: running) } }
        case "valkey":
            if let entry = primaryInstance(kind: .valkey) { Task { await model.setPopoverServiceInstanceRunning(entry, running: running) } }
        default: break
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            SettingsPageScroll {
                if let error = model.refreshError {
                    SettingsBanner(tone: .warn, symbol: "clock.arrow.circlepath", title: "Showing last confirmed state", detail: error) { EmptyView() }
                }
                if observation == nil, !isConnecting, model.coreLaunchError != nil {
                    SettingsBanner(tone: .warn, symbol: "exclamationmark.triangle", title: "Vaelen Core is unavailable", detail: model.coreLaunchError ?? "Vaelen Core is unavailable.") { EmptyView() }
                }
                if let operation = model.serviceOperation {
                    Label(operation, systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.secondary)
                }
                if let error = model.serviceError ?? model.trustError ?? model.startupServiceIssueMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                        .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                }
                if showingBackupFlow {
                    backupFlowContent
                } else if let selectedServiceID, let descriptor = descriptor(id: selectedServiceID) {
                    detailContent(descriptor)
                } else {
                    listContent
                }
            }
        }
        .confirmationDialog(confirmation?.title ?? "Confirm action", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), titleVisibility: .visible) {
            if let confirmation {
                Button(confirmation.button, role: confirmation.destructive ? .destructive : nil) { perform(confirmation) }
                    .tint(confirmation.destructive ? .red : .accentColor)
                Button("Cancel", role: .cancel) { self.confirmation = nil }
            }
        } message: { Text(confirmation?.message ?? "") }
        .overlay(alignment: .top) {
            if showingAddService {
                ZStack(alignment: .top) {
                    Color.black.opacity(0.18)
                        .contentShape(Rectangle())
                        .onTapGesture { showingAddService = false }
                    addServiceSheet
                        .padding(.top, 52)
                }
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: showingAddService)
        .task {
            await refreshAll()
            var attempts = 0
            while model.popoverServiceInstanceInventory == nil && attempts < 30 {
                attempts += 1
                try? await Task.sleep(for: .seconds(1))
                await model.refreshPopoverServiceInstanceInventory(force: true)
            }
            initialLoadComplete = true
        }
        .onChange(of: selectedServiceID) { _, _ in
            showingBackupFlow = false
            if model.serviceOperation == nil {
                model.clearServiceDataBackupReview()
                restoreBundleURL = nil
                backupDestinationFolder = nil
                restoreBundleWarning = nil
            }
        }
        .onChange(of: listResetToken) { _, _ in
            goBack()
        }
    }

    private var headerTitle: String {
        if showingBackupFlow { return "Service Data" }
        if let selectedServiceID, let descriptor = descriptor(id: selectedServiceID) { return descriptor.name }
        return "Services"
    }

    private var showsBackButton: Bool {
        showingBackupFlow || selectedServiceID != nil
    }

    private var header: some View {
        HStack(spacing: 12) {
            if showsBackButton {
                Button { goBack() } label: {
                    Image(systemName: "chevron.left").font(.system(size: 13, weight: .semibold)).foregroundStyle(.secondary).frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Back")
            }
            Text(headerTitle).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
        }
        .padding(.leading, showsBackButton ? 6 : 12)
        .padding(.trailing, 20)
        .frame(height: 52)
    }

    private func goBack() {
        if showingBackupFlow {
            showingBackupFlow = false
            if model.serviceOperation == nil {
                model.clearServiceDataBackupReview()
                restoreBundleURL = nil
                backupDestinationFolder = nil
                restoreBundleWarning = nil
            }
        } else {
            selectedServiceID = nil
        }
    }

    private func refreshAll() async {
        await model.refresh()
        await model.refreshPopoverServiceInstanceInventory(force: true)
        if showingBackupFlow {
            await model.refreshServiceDataBackupInventory()
        }
    }

    private func serviceTile(_ descriptor: ServiceDescriptor, size: CGFloat = 28) -> some View {
        Image(systemName: descriptor.symbol)
            .font(.system(size: size == 44 ? 19 : 12, weight: .medium))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(Color(hex: descriptor.colorHex), in: RoundedRectangle(cornerRadius: size == 44 ? 11 : 7, style: .continuous))
            .accessibilityHidden(true)
    }

    private var listContent: some View {
        Group {
            HStack(alignment: .center, spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(runningSummary).font(.system(size: 15, weight: .semibold))
                    Text("Each service runs only on this Mac. Turn one off and its data stays.").font(.system(size: 12)).foregroundStyle(.secondary).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 12)
                Button {
                    showingAddService = true
                } label: {
                    Label("Add Service", systemImage: "plus")
                }
                .buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
            }
            if initialLoadComplete {
                if let mysql = mysqlStatus, mysql.state == .conflict || mysql.state == .unhealthy || (mysql.state == .running && mysql.health != "healthy") {
                    SettingsBanner(tone: .warn, symbol: "exclamationmark.triangle", title: "MySQL didn't start", detail: attentionMessage(for: mysql) ?? model.startupServiceIssueMessage ?? "MySQL is \(mysql.health). Check its port and process state, then retry Start when safe.") {
                        Button("Retry MySQL") { Task { await model.startMySQL() } }
                            .buttonStyle(DaybreakPrimaryButtonStyle(size: .small))
                    }
                }
                ForEach(["Web", "Databases", "Cache and search", "Mail"], id: \.self) { kind in
                    let rows = descriptors.filter { $0.kind == kind }
                    if !rows.isEmpty {
                        SettingsGroup(kind) {
                            ForEach(Array(rows.enumerated()), id: \.element.id) { index, descriptor in
                                serviceListRow(descriptor)
                                    .settingsTopDivider(inset: 52, shows: index > 0)
                            }
                        }
                    }
                }
            } else {
                ProgressView("Loading services…")
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, minHeight: 300)
            }
        }
    }

    private var runningSummary: String {
        let all = descriptors
        let running = all.filter { status(for: $0.id).isOn }.count
        return "\(running) of \(all.count) running"
    }

    private func serviceListRow(_ descriptor: ServiceDescriptor) -> some View {
        let status = status(for: descriptor.id)
        return HStack(spacing: 12) {
            Button {
                selectedServiceID = descriptor.id
            } label: {
                HStack(spacing: 12) {
                    serviceTile(descriptor)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            Text(descriptor.name).font(.system(size: 13, weight: .medium))
                            if let version = descriptor.version {
                                Text(version).font(.system(size: 13)).foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                            }
                        }
                        .lineLimit(1)
                        HStack(spacing: 6) {
                            settingsStatusDot(color: status.dotColor)
                            Text(status.text).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer(minLength: 12)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(descriptor.displayTitle), \(status.text)")
            Toggle("", isOn: Binding(get: { status.isOn }, set: { setServiceRunning(descriptor.id, $0) }))
                .toggleStyle(SettingsPrototypeToggleStyle())
                .labelsHidden()
                .disabled(!status.switchEnabled)
                .accessibilityLabel(descriptor.name)
            Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(nsColor: .tertiaryLabelColor))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(minHeight: 44)
    }

    private struct CatalogItem {
        let name: String
        let symbol: String
        let colorHex: UInt32
        let description: String
        let installed: Bool
        let serviceID: String?
        let install: (() -> Void)?
        var packageNote: String? = nil
    }

    private func packageMissingNote(serviceID: String, installed: Bool) -> String? {
        guard !installed else { return nil }
        let kind: ProjectServiceKind?
        switch serviceID {
        case "postgresql": kind = .postgresql
        case "valkey": kind = .valkey
        case "mysql": kind = .mysql
        default: kind = nil
        }
        guard let kind else { return nil }
        let count = instanceEntries(kind: kind).count
        guard count > 0 else { return nil }
        return "Package missing · \(count) instance\(count == 1 ? "" : "s")"
    }

    private var catalogItems: [CatalogItem] {
        let mysqlInstalled = mysqlStatus.map { $0.installedVersion != nil || $0.state != .notInstalled } ?? false
        let mariaDBInstalled = model.mariaDBStatus.map { $0.installedVersion != nil || $0.state != .notInstalled } ?? false
        let mongoInstalled = model.mongoDBStatus.map { $0.installedVersion != nil || $0.state != .notInstalled } ?? false
        let meiliInstalled = model.meilisearchStatus.map { $0.installedVersion != nil || $0.state != .notInstalled } ?? false
        let typesenseInstalled = model.typesenseStatus.map { $0.installedVersion != nil || $0.state != .notInstalled } ?? false
        let minioInstalled = model.minioStatus.map { $0.installedVersion != nil || $0.state != .notInstalled } ?? false
        let mailpitInstalled = model.mailpitStatus.map { $0.installedVersion != nil || $0.state != .notInstalled } ?? false
        return [
            CatalogItem(name: "MySQL", symbol: "cylinder.split.1x2.fill", colorHex: 0x2F6E9E, description: "Relational database. Laravel default.", installed: mysqlInstalled, serviceID: "mysql", install: { Task { await model.installMySQL() } }, packageNote: packageMissingNote(serviceID: "mysql", installed: mysqlInstalled)),
            CatalogItem(name: "MariaDB", symbol: "cylinder.split.1x2", colorHex: 0x5E4A3A, description: "MySQL-compatible database.", installed: mariaDBInstalled, serviceID: "mariadb", install: { Task { await model.installMariaDB() } }),
            CatalogItem(name: "PostgreSQL", symbol: "cylinder.split.1x2.fill", colorHex: 0x3D6A99, description: "Relational database with rich types.", installed: model.postgresqlPackageInstalled, serviceID: "postgresql", install: { Task { await model.installPostgreSQL() } }, packageNote: packageMissingNote(serviceID: "postgresql", installed: model.postgresqlPackageInstalled)),
            CatalogItem(name: "MongoDB", symbol: "cylinder.split.1x2", colorHex: 0x3A7D44, description: "Document database.", installed: mongoInstalled, serviceID: "mongodb", install: { Task { await model.installMongoDB() } }),
            CatalogItem(name: "Valkey", symbol: "bolt.fill", colorHex: 0xC2453B, description: "Redis-compatible cache and queues.", installed: model.valkeyPackageInstalled, serviceID: "valkey", install: { Task { await model.installValkey() } }, packageNote: packageMissingNote(serviceID: "valkey", installed: model.valkeyPackageInstalled)),
            CatalogItem(name: "Meilisearch", symbol: "magnifyingglass", colorHex: 0xD3456E, description: "Fast search for Laravel Scout.", installed: meiliInstalled, serviceID: "meilisearch", install: { Task { await model.installMeilisearch() } }),
            CatalogItem(name: "Typesense", symbol: "magnifyingglass.circle.fill", colorHex: 0x4E58C9, description: "Typo-tolerant search engine.", installed: typesenseInstalled, serviceID: "typesense", install: { Task { await model.installTypesense() } }),
            CatalogItem(name: "MinIO", symbol: "externaldrive.fill", colorHex: 0xB5354A, description: "S3-compatible object storage.", installed: minioInstalled, serviceID: "minio", install: { Task { await model.installMinIO() } }),
            CatalogItem(name: "Mailpit", symbol: "envelope.fill", colorHex: 0x2E8C67, description: "Catches outgoing mail for inspection.", installed: mailpitInstalled, serviceID: "mailpit", install: { Task { await model.installMailpit() } })
        ]
    }

    private var addServiceSheet: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Add Service").font(.system(size: 17, weight: .semibold))
                Text("Services install into Vaelen's folder and run only on this Mac.").font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                ForEach(catalogItems, id: \.name) { item in
                    catalogTile(item)
                }
            }
            HStack {
                Spacer()
                Button("Done") { showingAddService = false }
                    .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
            }
        }
        .padding(20)
        .frame(width: 600)
        .background(VaelenUI.windowBackground(for: colorScheme), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay { RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 1) }
        .shadow(color: .black.opacity(0.25), radius: 24, y: 8)
    }

    private func catalogTile(_ item: CatalogItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                let descriptor = ServiceDescriptor(id: item.serviceID ?? item.name, name: item.name, version: nil, kind: "", colorHex: item.colorHex, symbol: item.symbol, core: false)
                serviceTile(descriptor)
                Text(item.name).font(.system(size: 13, weight: .medium)).lineLimit(1)
            }
            Text(item.description).font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true).frame(minHeight: 30, alignment: .topLeading)
            if item.installed {
                HStack(spacing: 6) {
                    settingsStatusDot(color: Color(hex: 0x2FA84F))
                    Text("Installed").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            } else if let install = item.install {
                HStack(spacing: 8) {
                    Button("Install") { install() }
                        .buttonStyle(SettingsPrimaryButtonStyle())
                        .disabled(model.serviceOperation != nil)
                    if let packageNote = item.packageNote {
                        Text(packageNote).font(.system(size: 11)).foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 6) {
                    settingsStatusDot(color: .secondary)
                    Text("Not installed").font(.system(size: 11)).foregroundStyle(.secondary)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture {
            if let serviceID = item.serviceID {
                showingAddService = false
                selectedServiceID = serviceID
            }
        }
        .accessibilityLabel(item.name)
    }

    @ViewBuilder private func detailContent(_ descriptor: ServiceDescriptor) -> some View {
        let status = status(for: descriptor.id)
        if status.pending {
            VStack(alignment: .leading, spacing: 16) {
                detailLead(descriptor, status: status)
                inventoryDetail(descriptor: descriptor, pending: true)
            }
        } else if status.unknown {
            VStack(alignment: .leading, spacing: 16) {
                detailLead(descriptor, status: status)
                inventoryDetail(descriptor: descriptor, pending: false)
            }
        } else if isNotInstalled(descriptor.id) {
            notInstalledDetail(descriptor, status: status)
        } else {
            detailLead(descriptor, status: status)
            if descriptor.id == "mysql", let mysql = mysqlStatus, attentionMessage(for: mysql) != nil {
                SettingsBanner(tone: .warn, symbol: "exclamationmark.triangle", title: "Port 3306 is in use", detail: attentionMessage(for: mysql) ?? "") { EmptyView() }
            }
            if ["postgresql", "valkey"].contains(descriptor.id), let entry = primaryInstance(kind: descriptor.id == "postgresql" ? .postgresql : .valkey), entry.assessedHealth == "data-directory-invalid" {
                SettingsBanner(tone: .warn, symbol: "exclamationmark.triangle", title: "\(descriptor.name) data is missing", detail: "The saved instance data folder no longer exists, so this instance cannot start. Reinstall the package, then remove the stale instance and create a new one.") { EmptyView() }
            }
            connectionGroup(descriptor)
            if descriptor.id == "mysql", let mysql = mysqlStatus {
                tablePlusButton(mysql)
            }
            if descriptor.id == "postgresql", let entry = primaryInstance(kind: .postgresql) {
                postgreSQLTablePlusButton(port: instancePort(entry))
            }
            usedByGroup(descriptor)
            instancesGroup(descriptor)
            if ["mysql", "postgresql", "mariadb", "mongodb"].contains(descriptor.id) {
                dataGroup(descriptor)
            }
            logsGroup()
            removeGroup(descriptor)
        }
    }

    private func isNotInstalled(_ id: String) -> Bool {
        switch id {
        case "mysql": return mysqlStatus?.state == .notInstalled
        case "mailpit": return mailpitStatus?.state == .notInstalled
        case "meilisearch": return model.meilisearchStatus?.state == .notInstalled
        case "mariadb": return model.mariaDBStatus?.state == .notInstalled
        case "mongodb": return model.mongoDBStatus?.state == .notInstalled
        case "typesense": return model.typesenseStatus?.state == .notInstalled
        case "minio": return model.minioStatus?.state == .notInstalled
        case "postgresql": return !model.postgresqlPackageInstalled && instanceEntries(kind: .postgresql).isEmpty
        default: return false
        }
    }

    private func detailLead(_ descriptor: ServiceDescriptor, status: ServiceStatus) -> some View {
        HStack(alignment: .center, spacing: 14) {
            serviceTile(descriptor, size: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text(descriptor.displayTitle).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                HStack(spacing: 6) {
                    settingsStatusDot(color: status.dotColor)
                    Text(status.text).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            leadActions(descriptor, status: status)
        }
    }

    @ViewBuilder private func leadActions(_ descriptor: ServiceDescriptor, status: ServiceStatus) -> some View {
        HStack(spacing: 8) {
            switch descriptor.id {
            case "caddy":
                if status.isOn {
                    Button("Stop") { confirmation = .stopCaddy }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
                } else if model.caddyPackagesLoaded && model.caddyInstalledVersions.isEmpty {
                    Button("Install") { Task { await model.installCaddy() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                } else {
                    Button("Start") { Task { await model.startRouting() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                }
            case "dns":
                dnsLeadActions()
            case "postgresql":
                if primaryInstance(kind: .postgresql) == nil, model.postgresqlPackageInstalled {
                    Button("Create instance") { Task { await model.createPostgreSQLInstance() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                } else {
                    instanceLeadActions(kind: .postgresql)
                }
            case "valkey":
                if primaryInstance(kind: .valkey) == nil, model.valkeyPackageInstalled {
                    Button("Create instance") { Task { await model.createValkeyInstance() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                } else if primaryInstance(kind: .valkey) == nil {
                    Button("Install") { Task { await model.installValkey() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                } else {
                    instanceLeadActions(kind: .valkey)
                }
            case "mysql":
                if isNotInstalled("mysql") {
                    Button("Install") { Task { await model.installMySQL() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                } else if mysqlStatus?.health == "not-initialized" {
                    Button("Initialize & Start…") { confirmation = .initializeMySQL }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                } else {
                    Button("Restart") { restartService("mysql") }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
                    if status.isOn {
                        Button("Stop") { confirmation = .stopMySQL }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
                    } else {
                        Button("Start") { Task { await model.startMySQL() } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                    }
                }
            case "mailpit":
                packageLeadActions(id: "mailpit", isOn: status.isOn, install: { Task { await model.installMailpit() } }, start: { Task { await model.startMailpit() } }, stopConfirmation: .stopMailpit)
            case "meilisearch":
                packageLeadActions(id: "meilisearch", isOn: status.isOn, install: { Task { await model.installMeilisearch() } }, start: { Task { await model.startMeilisearch() } }, stopConfirmation: .stopMeilisearch)
            case "mariadb":
                packageLeadActions(id: "mariadb", isOn: status.isOn, install: { Task { await model.installMariaDB() } }, start: { Task { await model.startMariaDB() } }, stopConfirmation: .stopMariaDB)
            case "mongodb":
                packageLeadActions(id: "mongodb", isOn: status.isOn, install: { Task { await model.installMongoDB() } }, start: { Task { await model.startMongoDB() } }, stopConfirmation: .stopMongoDB)
            case "typesense":
                packageLeadActions(id: "typesense", isOn: status.isOn, install: { Task { await model.installTypesense() } }, start: { Task { await model.startTypesense() } }, stopConfirmation: .stopTypesense)
            case "minio":
                packageLeadActions(id: "minio", isOn: status.isOn, install: { Task { await model.installMinIO() } }, start: { Task { await model.startMinIO() } }, stopConfirmation: .stopMinIO)
            default:
                EmptyView()
            }
        }
        .disabled(model.serviceOperation != nil && descriptor.id != "dns")
    }

    private func packageLeadActions(id: String, isOn: Bool, install: @escaping () -> Void, start: @escaping () -> Void, stopConfirmation: ServiceConfirmation) -> some View {
        Group {
            if isNotInstalled(id) {
                Button("Install") { install() }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
            } else {
                Button("Restart") { restartService(id) }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
                if isOn {
                    Button("Stop") { confirmation = stopConfirmation }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
                } else {
                    Button("Start") { start() }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                }
            }
        }
    }

    private func instanceLeadActions(kind: ProjectServiceKind) -> some View {
        Group {
            if let entry = primaryInstance(kind: kind), entry.assessedHealth == "data-directory-invalid" {
                Button("Reinstall Package") { Task { if kind == .postgresql { await model.installPostgreSQL() } else { await model.installValkey() } } }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                Button("Remove Instance…") { confirmation = .removeServiceInstance(entry) }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
            } else if let entry = primaryInstance(kind: kind) {
                Button("Restart") { restartInstance(kind: kind, entry: entry) }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
                if entry.assessedHealth == "healthy" {
                    Button("Stop") { Task { await model.setPopoverServiceInstanceRunning(entry, running: false) } }
                        .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
                } else {
                    Button("Start") { Task { await model.setPopoverServiceInstanceRunning(entry, running: true) } }
                        .buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                }
            }
        }
    }

    private func restartService(_ id: String) {
        Task {
            switch id {
            case "mysql": await model.stopMySQL(); await model.startMySQL()
            case "mailpit": await model.stopMailpit(); await model.startMailpit()
            case "meilisearch": await model.stopMeilisearch(); await model.startMeilisearch()
            case "mariadb": await model.stopMariaDB(); await model.startMariaDB()
            case "mongodb": await model.stopMongoDB(); await model.startMongoDB()
            case "typesense": await model.stopTypesense(); await model.startTypesense()
            case "minio": await model.stopMinIO(); await model.startMinIO()
            default: break
            }
        }
    }

    private func restartInstance(kind: ProjectServiceKind, entry: ServiceInstanceInventoryEntryWire) {
        Task {
            await model.setPopoverServiceInstanceRunning(entry, running: false)
            await model.setPopoverServiceInstanceRunning(entry, running: true)
        }
    }

    @ViewBuilder private func dnsLeadActions() -> some View {
        if let dns = observation?.3 {
            let p = dnsPresentation(dns)
            switch p.action {
            case .enable:
                Button("Enable DNS…") { confirmation = .enableDNS }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
            case .retry:
                Button("Retry DNS…") { confirmation = .retryDNS }.buttonStyle(SettingsPrimaryButtonStyle(height: 28, cornerRadius: 8))
                if p.canDisable {
                    Button("Disable DNS…") { confirmation = .disableDNS }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
                }
            case .stop, .disable:
                Button("Stop DNS") { confirmation = .stopDNS }.buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
            case nil:
                EmptyView()
            }
        }
    }

    private func attentionMessage(for mysql: MySQLStatus) -> String? {
        if mysql.state == .conflict || mysql.state == .unhealthy {
            return "Another MySQL holds port 3306. Stop it, then retry Start when safe. (\(mysql.health))"
        }
        if mysql.state == .running && mysql.health != "healthy" {
            return "MySQL is \(mysql.health). Check its port and process state, then retry Start when safe."
        }
        return nil
    }

    private func tablePlusButton(_ mysql: MySQLStatus) -> some View {
        let action = MySQLDatabaseViewerAction.tablePlus(mysql: mysql, tablePlusInstalled: model.isTablePlusInstalled)
        return HStack {
            Button {
                model.openMySQLInTablePlus(mysql)
            } label: {
                Label("Open in TablePlus", systemImage: "cylinder.split.1x2")
            }
            .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
            .disabled(!action.isEnabled)
            .help(action.reason)
            Spacer()
        }
    }

    private func postgreSQLTablePlusButton(port: Int) -> some View {
        HStack {
            Button {
                model.openPostgreSQLInTablePlus(port: port)
            } label: {
                Label("Open in TablePlus", systemImage: "cylinder.split.1x2")
            }
            .buttonStyle(SettingsBorderedButtonStyle(height: 28, cornerRadius: 8))
            .disabled(!model.isTablePlusInstalled)
            Spacer()
        }
    }

    private func copyRow(_ title: String, _ value: String, detail: String? = nil, showsDivider: Bool = false) -> some View {
        SettingsRow(title, detail: detail) {
            HStack(spacing: 6) {
                Text(value).font(.system(size: 12, design: .monospaced)).lineLimit(1)
                SettingsCopyButton(value: value, title: title, iconSize: 24)
            }
        }
        .settingsTopDivider(shows: showsDivider)
    }

    private func plainValueRow(_ title: String, _ value: String, detail: String? = nil, showsDivider: Bool = false, mono: Bool = false) -> some View {
        SettingsRow(title, detail: detail) {
            Text(value).font(mono ? .system(size: 12, design: .monospaced) : .system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        .settingsTopDivider(shows: showsDivider)
    }

    private func environmentBlock(for id: String) -> String? {
        switch id {
        case "mysql":
            guard let s = mysqlStatus else { return nil }
            return "DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=\(s.port)\nDB_USERNAME=root"
        case "mariadb":
            guard let s = model.mariaDBStatus else { return nil }
            return "DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=\(s.port)"
        case "postgresql":
            guard let entry = primaryInstance(kind: .postgresql) else { return nil }
            return "DB_CONNECTION=pgsql\nDB_HOST=127.0.0.1\nDB_PORT=\(instancePort(entry))\nDB_USERNAME=postgres"
        case "valkey":
            guard let entry = primaryInstance(kind: .valkey) else { return nil }
            return "REDIS_CLIENT=phpredis\nREDIS_HOST=127.0.0.1\nREDIS_PORT=\(instancePort(entry))"
        case "mailpit":
            guard let s = mailpitStatus else { return nil }
            return "MAIL_HOST=127.0.0.1\nMAIL_PORT=\(s.smtpPort)\nMAIL_MAILER=smtp"
        case "meilisearch":
            guard let s = model.meilisearchStatus else { return nil }
            return "SCOUT_DRIVER=meilisearch\nMEILISEARCH_HOST=\(s.endpoint)"
        case "typesense":
            guard let s = model.typesenseStatus else { return nil }
            return "SCOUT_DRIVER=typesense\nTYPESENSE_API_KEY=\(s.apiKey)\nTYPESENSE_HOST=127.0.0.1\nTYPESENSE_PORT=\(s.port)\nTYPESENSE_PROTOCOL=http"
        case "mongodb":
            guard let s = model.mongoDBStatus else { return nil }
            return "MONGODB_URI=\(s.endpoint)/<database>"
        case "minio":
            guard let s = model.minioStatus, let accessKey = s.accessKey, let secretKey = s.secretKey else { return nil }
            return "AWS_ACCESS_KEY_ID=\(accessKey)\nAWS_SECRET_ACCESS_KEY=\(secretKey)\nAWS_DEFAULT_REGION=us-east-1\nAWS_BUCKET=your-bucket\nAWS_USE_PATH_STYLE_ENDPOINT=true\nAWS_ENDPOINT=\(s.endpoint)"
        case "caddy":
            guard observation?.2?.state == .running else { return nil }
            return "APP_URL=http://127.0.0.1:80"
        case "dns":
            guard let dns = observation?.3, dns.responderState == .ownedRunning else { return nil }
            return "DNS_HOST=127.0.0.1\nDNS_PORT=53"
        default:
            return nil
        }
    }

    private func copyEnvironment(for descriptor: ServiceDescriptor) {
        guard let block = environmentBlock(for: descriptor.id) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(block, forType: .string)
        copiedEnvironmentID = descriptor.id
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedEnvironmentID == descriptor.id { copiedEnvironmentID = nil }
        }
    }

    private func connectionGroup(_ descriptor: ServiceDescriptor) -> some View {
        let hasEnvironment = environmentBlock(for: descriptor.id) != nil
        return SettingsGroup("Connection", headerHeight: hasEnvironment ? 24 : 0, headerTrailing: {
            if hasEnvironment {
                Button(copiedEnvironmentID == descriptor.id ? "Copied" : "Copy as .env") {
                    copyEnvironment(for: descriptor)
                }
                .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            }
        }) {
            connectionRows(descriptor)
        }
    }

    @ViewBuilder private func connectionRows(_ descriptor: ServiceDescriptor) -> some View {
        switch descriptor.id {
        case "mysql":
            if let s = mysqlStatus {
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(s.port)", showsDivider: true)
                copyRow("User", "root", showsDivider: true)
                copyRow("Password", "—", detail: "Empty by default for local use", showsDivider: true)
                copyRow("URL", "mysql://root@127.0.0.1:\(s.port)", showsDivider: true)
            }
        case "postgresql":
            if let entry = primaryInstance(kind: .postgresql) {
                let port = instancePort(entry)
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(port)", showsDivider: true)
                copyRow("User", "postgres", showsDivider: true)
                copyRow("Password", "—", detail: "Empty by default for local use", showsDivider: true)
                copyRow("URL", "postgresql://postgres@127.0.0.1:\(port)", showsDivider: true)
            }
        case "valkey":
            if let entry = primaryInstance(kind: .valkey) {
                let port = instancePort(entry)
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(port)", showsDivider: true)
                copyRow("URL", "redis://127.0.0.1:\(port)", showsDivider: true)
            }
        case "mariadb":
            if let s = model.mariaDBStatus {
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(s.port)", showsDivider: true)
                copyRow("User", "root", showsDivider: true)
                copyRow("Password", "—", detail: "Empty by default for local use", showsDivider: true)
                copyRow("URL", "mysql://root@127.0.0.1:\(s.port)", showsDivider: true)
            }
        case "mongodb":
            if let s = model.mongoDBStatus {
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(s.port)", showsDivider: true)
                copyRow("URL", "mongodb://127.0.0.1:\(s.port)", showsDivider: true)
            }
        case "meilisearch":
            if let s = model.meilisearchStatus {
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(s.port)", showsDivider: true)
                copyRow("URL", s.endpoint, showsDivider: true)

            }
        case "typesense":
            if let s = model.typesenseStatus {
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(s.port)", showsDivider: true)
                copyRow("URL", s.endpoint, showsDivider: true)

            }
        case "minio":
            if let s = model.minioStatus {
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(s.s3Port)", showsDivider: true)
                copyRow("URL", s.endpoint, showsDivider: true)
                consoleRow(s)
                copyRow("Access key", s.accessKey ?? "Available after first start", showsDivider: true)
                copyRow("Secret key", s.secretKey ?? "Available after first start", showsDivider: true)

            }
        case "mailpit":
            if let s = mailpitStatus {
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(s.smtpPort)", showsDivider: true)
                copyRow("URL", "smtp://127.0.0.1:\(s.smtpPort)", showsDivider: true)
            }
        case "caddy":
            if observation?.2 != nil {
                let httpPort = observation?.5?.forwardingActive == true ? 80 : (observation?.5?.httpPort ?? 80)
                let httpsPort = observation?.5?.forwardingActive == true ? 443 : (observation?.5?.httpsPort ?? 443)
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(httpPort)", showsDivider: true)
                copyRow("URL", "http://127.0.0.1:\(httpPort) · \(httpsPort)", showsDivider: true)
            }
        case "dns":
            if let s = observation?.3 {
                copyRow("Host", "127.0.0.1")
                copyRow("Port", "\(s.port)", showsDivider: true)
                copyRow("URL", "http://127.0.0.1:\(s.port)", showsDivider: true)
            }
        default:
            EmptyView()
        }
    }

    private func consoleRow(_ status: MinIOStatus) -> some View {
        SettingsRow("Console") {
            HStack(spacing: 6) {
                Text(status.consoleURL).font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary).lineLimit(1)
                Button("Open") {
                    if let url = URL(string: status.consoleURL) { NSWorkspace.shared.open(url) }
                }
                .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            }
        }
        .settingsTopDivider()
    }

    private func usedByProjects(for id: String) -> [ProjectWire] {
        switch id {
        case "mysql":
            return projects(fromReports: model.projectReports.filter { $0.desired.mysql == true })
        case "mailpit":
            return projects(fromReports: model.projectReports.filter { $0.desired.mailpit == true })
        case "postgresql":
            return projectOwners(instances: instanceEntries(kind: .postgresql))
        case "valkey":
            return projectOwners(instances: instanceEntries(kind: .valkey))
        default:
            return []
        }
    }

    private func projects(fromReports reports: [ProjectEnvironmentReport]) -> [ProjectWire] {
        reports.compactMap { report in
            model.projects.first { $0.id != nil && $0.id == report.identity.id?.rawValue }
                ?? model.projects.first { $0.path == report.identity.path }
        }
    }

    private func projectOwners(instances: [ServiceInstanceInventoryEntryWire]) -> [ProjectWire] {
        var seen: Set<UUID> = []
        var result: [ProjectWire] = []
        for entry in instances {
            for owner in entry.owners {
                if case .project(let projectID, _, _) = owner, !seen.contains(projectID.rawValue),
                   let project = model.projects.first(where: { $0.id == projectID.rawValue }) {
                    seen.insert(projectID.rawValue)
                    result.append(project)
                }
            }
        }
        return result
    }

    @ViewBuilder private func usedByGroup(_ descriptor: ServiceDescriptor) -> some View {
        let projects = usedByProjects(for: descriptor.id)
        if !projects.isEmpty {
            SettingsGroup("Used by") {
                ForEach(Array(projects.enumerated()), id: \.element.path) { index, project in
                    let tile = AnyView(SettingsSiteTile(letter: settingsFrameworkInitial(project.detectedFramework), color: settingsFrameworkColor(project.detectedFramework), size: 20))
                    let hostname = model.configuredRoutes?.first { $0.projectPath == project.path }?.route.hostname ?? "\(project.name.lowercased()).test"
                    SettingsRichRow(project.name, leading: tile, detail: {
                        settingsDetailText(hostname)
                    }) {
                        Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Color(nsColor: .tertiaryLabelColor))
                    }
                    .settingsTopDivider(inset: 52, shows: index > 0)
                }
            }
        }
    }

    @ViewBuilder private func instancesGroup(_ descriptor: ServiceDescriptor) -> some View {
        let kind: ProjectServiceKind? = descriptor.id == "postgresql" ? .postgresql : descriptor.id == "valkey" ? .valkey : nil
        if let kind {
            let entries = instanceEntries(kind: kind)
            if entries.count > 1 {
                SettingsGroup("Instances") {
                    ForEach(Array(entries.enumerated()), id: \.element.identity) { index, entry in
                        SettingsRichRow(entry.instance.name.value, detail: {
                            settingsDetailText("\(entry.instance.packageIdentifier) · \(instancePort(entry)) · \(entry.assessedHealth ?? "Unavailable")")
                        }) {
                            Toggle("", isOn: Binding(
                                get: { entry.assessedHealth == "healthy" },
                                set: { running in Task { await model.setPopoverServiceInstanceRunning(entry, running: running) } }
                            ))
                            .toggleStyle(SettingsPrototypeToggleStyle())
                            .labelsHidden()
                            .accessibilityLabel(entry.instance.name.value)
                        }
                        .settingsTopDivider(inset: 52, shows: index > 0)
                    }
                }
            }
        }
    }

    private func dataGroup(_ descriptor: ServiceDescriptor) -> some View {
        let location = dataLocation(for: descriptor)
        return SettingsGroup("Data") {
            if let location {
                SettingsRow("Location", detail: displayPath(location)) {
                    Button("Reveal") { revealPath(location, serviceID: descriptor.id) }
                        .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                        .disabled(!FileManager.default.fileExists(atPath: location))
                }
                if descriptor.id == "mysql", let mysql = mysqlStatus {
                    SettingsRow("Package binaries", detail: displayPath(mysql.executablePath)) {
                        Button("Reveal") { model.revealMySQLBinaries(mysql) }
                            .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
                            .disabled(!FileManager.default.fileExists(atPath: mysql.executablePath))
                    }
                    .settingsTopDivider()
                }
            }
            if ["mysql", "postgresql", "valkey"].contains(descriptor.id) {
                SettingsRow("Back up", detail: "Saves every database to a folder you choose.") {
                    Button("Back Up…") { openBackupFlow(for: descriptor) }
                        .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                        .disabled(model.serviceOperation != nil || instanceDataMissing(descriptor.id))
                }
                .settingsTopDivider(shows: location != nil)
                SettingsRow("Restore", detail: "Shows what will change before anything is replaced.") {
                    Button("Restore…") { openBackupFlow(for: descriptor) }
                        .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.primary)
                        .disabled(model.serviceOperation != nil || instanceDataMissing(descriptor.id))
                }
                .settingsTopDivider()
            }
        }
    }

    private func instanceDataMissing(_ id: String) -> Bool {
        if id == "postgresql" { return primaryInstance(kind: .postgresql)?.assessedHealth == "data-directory-invalid" }
        if id == "valkey" { return primaryInstance(kind: .valkey)?.assessedHealth == "data-directory-invalid" }
        return false
    }

    private func dataLocation(for descriptor: ServiceDescriptor) -> String? {
        switch descriptor.id {
        case "mysql": return mysqlStatus?.datadir
        case "postgresql": return primaryInstance(kind: .postgresql)?.instance.dataDirectory
        case "mariadb": return model.mariaDBStatus?.dataDirectory
        case "mongodb": return model.mongoDBStatus?.dataDirectory
        default: return nil
        }
    }

    private func revealPath(_ path: String, serviceID: String) {
        if serviceID == "mysql", let mysql = mysqlStatus {
            model.revealMySQLDataFiles(mysql)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path, isDirectory: true)])
        }
    }

    private func openBackupFlow(for descriptor: ServiceDescriptor) {
        model.clearServiceDataBackupReview()
        restoreBundleURL = nil
        backupDestinationFolder = nil
        restoreBundleWarning = nil
        showingBackupFlow = true
        Task {
            await model.refreshServiceDataBackupInventory()
            if let entry = backupPreselectEntry(for: descriptor) {
                selectedBackupInstanceID = entry.identity
            }
        }
    }

    private func backupPreselectEntry(for descriptor: ServiceDescriptor) -> ServiceInstanceInventoryEntryWire? {
        switch descriptor.id {
        case "mysql":
            return backupEntries.first { $0.instance.kind == .mysql && $0.instance.name.value == "default" }
        case "postgresql":
            if let primary = primaryInstance(kind: .postgresql),
               let match = backupEntries.first(where: { $0.instance.kind == .postgresql && $0.instance.name.value == primary.instance.name.value }) {
                return match
            }
            return backupEntries.first { $0.instance.kind == .postgresql }
        case "valkey":
            if let primary = primaryInstance(kind: .valkey),
               let match = backupEntries.first(where: { $0.instance.kind == .valkey && $0.instance.name.value == primary.instance.name.value }) {
                return match
            }
            return backupEntries.first { $0.instance.kind == .valkey }
        default:
            return nil
        }
    }

    private func logsGroup() -> some View {
        SettingsGroup("Logs") {
            SettingsRow("Service log") {
                Button("Open") { openLogs() }
                    .buttonStyle(.plain).controlSize(.small).foregroundStyle(.secondary)
            }
        }
    }

    private func openLogs() {
        openWindow(id: "service-logs")
        DispatchQueue.main.async { SettingsWindowActivation.activateApplication() }
    }

    private func cardlessGroup<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        VStack(spacing: 0) { content() }
            .background(Color.primary.opacity(0.045), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    @ViewBuilder private func removeGroup(_ descriptor: ServiceDescriptor) -> some View {
        if let version = removeVersion(for: descriptor.id) {
            cardlessGroup {
                SettingsRow("Remove \(descriptor.name)", detail: "Removes the package. You choose whether to keep the data.") {
                    Button("Remove…") { confirmation = removeConfirmation(for: descriptor.id, version: version) }
                        .buttonStyle(SettingsBorderedButtonStyle()).foregroundStyle(.red)
                        .disabled(model.serviceOperation != nil)
                }
            }
        }
    }

    private func removeVersion(for id: String) -> String? {
        switch id {
        case "mysql": return mysqlStatus.flatMap { [.running, .stopped, .installed].contains($0.state) ? $0.installedVersion : nil }
        case "mailpit": return mailpitStatus.flatMap { [.running, .stopped, .installed].contains($0.state) ? $0.installedVersion : nil }
        case "meilisearch": return model.meilisearchStatus.flatMap { [.running, .stopped, .installed].contains($0.state) ? $0.installedVersion : nil }
        case "mariadb": return model.mariaDBStatus.flatMap { [.running, .stopped, .installed].contains($0.state) ? $0.installedVersion : nil }
        case "mongodb": return model.mongoDBStatus.flatMap { [.running, .stopped, .installed].contains($0.state) ? $0.installedVersion : nil }
        case "typesense": return model.typesenseStatus.flatMap { [.running, .stopped, .installed].contains($0.state) ? $0.installedVersion : nil }
        case "minio": return model.minioStatus.flatMap { [.running, .stopped, .installed].contains($0.state) ? $0.installedVersion : nil }
        default: return nil
        }
    }

    private func removeConfirmation(for id: String, version: String) -> ServiceConfirmation {
        switch id {
        case "mysql": return .removeMySQL(version)
        case "mailpit": return .removeMailpit(version)
        case "meilisearch": return .removeMeilisearch(version)
        case "mariadb": return .removeMariaDB(version)
        case "mongodb": return .removeMongoDB(version)
        case "typesense": return .removeTypesense(version)
        case "minio": return .removeMinIO(version)
        default: return .removeMySQL(version)
        }
    }

    private func notInstalledDetail(_ descriptor: ServiceDescriptor, status: ServiceStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            detailLead(descriptor, status: status)
            Text(availableDescription(for: descriptor.id)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            cardlessGroup {
                detailRows(availableInstallRows(for: descriptor.id))
                    .padding(.horizontal, 12)
            }
            Text("Only the package is installed. Starting the service is a separate action; existing project data is preserved.").font(.caption).foregroundStyle(.secondary)
            if descriptor.id == "minio" {
                Label("The MinIO Community source repository is archived. This pinned release does not receive upstream security updates; use it for local development only.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            logsGroup()
        }
    }

    private func availableDescription(for id: String) -> String {
        switch id {
        case "mysql": "Install a managed MySQL server for local project databases."
        case "mailpit": "Capture local development email without sending it externally."
        case "meilisearch": "Install Meilisearch for Laravel Scout and local full-text search."
        case "mariadb": "Install a Vaelen-managed MariaDB server for local development databases."
        case "minio": "Build the MinIO Community server from pinned source for local S3-compatible object storage."
        case "typesense": "Install Typesense for Laravel Scout and local typo-tolerant search."
        case "mongodb": "Install MongoDB Community Server for local document database development."
        case "postgresql": "Install a managed PostgreSQL server built from pinned PostgreSQL and ICU sources on this Mac."
        default: "Choose a supported component to install."
        }
    }

    private func availableInstallRows(for id: String) -> [(String, String)] {
        switch id {
        case "mysql":
            [("Package", mysqlStatus?.selectedVersion ?? mysqlStatus?.installedVersion ?? "Verified MySQL release"), ("Configuration", "Managed by Vaelen Core"), ("Data", "Created only by explicit initialization; preserved across updates")]
        case "mailpit":
            [("Package", mailpitStatus?.installedVersion ?? "Verified Mailpit release"), ("License", "MIT"), ("Data", "Local message database; retained across restarts")]
        case "mariadb":
            [("Package", MariaDBModule.defaultVersion), ("Architecture", "Apple silicon · macOS 15 or later"), ("Endpoint", "127.0.0.1:3307"), ("Data", "Vaelen-managed data remains when the package is removed")]
        case "meilisearch":
            [("Package", MeilisearchModule.defaultVersion), ("License", "MIT community build"), ("Endpoint", "127.0.0.1:7700"), ("Data", "Managed index data is retained when the package is removed")]
        case "typesense":
            [("Package", TypesenseModule.defaultVersion), ("License", "GPL-3.0"), ("Endpoint", "127.0.0.1:8108"), ("Data", "Managed index data is retained when the package is removed")]
        case "mongodb":
            [("Package", MongoDBModule.defaultVersion), ("License", MongoDBModule.manifest.license), ("Architecture", "Apple silicon · macOS 14 or later"), ("Endpoint", "127.0.0.1:27017"), ("Data", "Database files and logs are retained when the package is removed")]
        case "minio":
            [("Package", MinIOModule.defaultVersion), ("Build toolchain", "Go \(MinIOManifest.community2025_10_15.goVersion) · checksum verified"), ("S3 API", "127.0.0.1:9000"), ("Console", "127.0.0.1:9001"), ("Data", "Retained when the package is removed")]
        case "postgresql":
            [("Package", "PostgreSQL \(PostgreSQLServiceModule.installedVersion)"), ("Build", "Built from pinned PostgreSQL and ICU sources · checksum verified"), ("Data", "Created per instance and preserved across restarts")]
        default:
            []
        }
    }

    private func inventoryDetail(descriptor: ServiceDescriptor, pending: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if pending {
                Text(pendingLine(for: descriptor)).font(.subheadline).foregroundStyle(.secondary)
                ProgressView().controlSize(.small)
            } else {
                Label("\(descriptor.name) package state unknown", systemImage: "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(Color.orange)
                Text("The service observation does not prove that a package is installed or available. No package action is offered. Use Refresh in the page header to retry.")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private func pendingLine(for descriptor: ServiceDescriptor) -> String {
        switch busyText(for: descriptor.id) {
        case "Installing…": "Installing \(descriptor.name)… This can take a minute."
        case "Removing…": "Removing \(descriptor.name)… This can take a minute."
        case "Starting": "Starting \(descriptor.name)… This can take a moment."
        case "Stopping": "Stopping \(descriptor.name)… This can take a moment."
        default: "Checking \(descriptor.name)… This can take a moment."
        }
    }

    private var backupEntries: [ServiceInstanceInventoryEntryWire] {
        (model.serviceDataBackupInventory?.entries ?? []).filter {
            $0.instance.kind == .postgresql || $0.instance.kind == .valkey || ($0.instance.kind == .mysql && $0.instance.name.value == "default")
        }
    }
    private var selectedBackupEntry: ServiceInstanceInventoryEntryWire? {
        guard let id = selectedBackupInstanceID else { return backupEntries.first }
        return backupEntries.first { $0.identity == id } ?? backupEntries.first
    }
    private var backupInstanceSelection: Binding<String> {
        Binding(get: { selectedBackupEntry?.identity ?? "" }, set: { value in
            selectedBackupInstanceID = value
            restoreBundleURL = nil
            backupDestinationFolder = nil
            restoreBundleWarning = nil
            model.clearServiceDataBackupReview()
        })
    }

    private var backupFlowContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Create integrity-checked backups or restore the MySQL default instance or an exact named PostgreSQL or Valkey instance. Core requires the service to be stopped and unclaimed by projects. A restore keeps a verified recovery bundle and leaves the service stopped.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.isSettingsFixture {
                Label("UI fixture · actions are simulated and write no files", systemImage: "testtube.2")
                    .font(.caption).foregroundStyle(.orange)
            }
            if let restoreBundleWarning {
                attention(restoreBundleWarning)
            }
            if let error = model.serviceDataBackupInventoryError {
                attention("Service instance inventory could not be confirmed: \(error)")
            } else if model.serviceDataBackupInventory == nil {
                ProgressView("Loading service instances…").controlSize(.small)
            } else if backupEntries.isEmpty {
                Text("Core has no registered MySQL default or named PostgreSQL or Valkey instances.").font(.subheadline).foregroundStyle(.secondary)
            } else if let entry = selectedBackupEntry {
                Picker("Service instance", selection: backupInstanceSelection) {
                    ForEach(backupEntries, id: \.identity) { item in
                        Text("\(backupServiceName(item.instance.kind)) · \(item.instance.name.value)").tag(item.identity)
                    }
                }.pickerStyle(.menu).disabled(model.serviceOperation != nil)
                SettingsInsetCard {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Exact instance").font(.headline)
                        detailRows([
                            ("Engine", entry.instance.kind.rawValue.capitalized),
                            ("Instance", entry.instance.name.value),
                            ("Package", entry.instance.packageIdentifier),
                            ("Observed", entry.assessedHealth ?? "Unavailable"),
                            ("Owners", backupOwnerSummary(entry.owners)),
                            ("Data directory", entry.instance.dataDirectory)
                        ])
                    }
                }
                if let reason = model.serviceDataBackupBlockReason(for: entry) {
                    attention(reason)
                } else if entry.assessedHealth == "recovery-required" {
                    Label("Valkey needs recovery. You may preserve this data or restore a verified matching bundle; Vaelen will not start it automatically.", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Choose Backup Folder…", systemImage: "folder") { chooseBackupDestination() }
                        .disabled(model.serviceOperation != nil || model.serviceDataBackupBlockReason(for: entry) != nil)
                    Button("Create Backup", systemImage: "externaldrive.badge.plus") { createBackup(for: entry) }
                        .buttonStyle(.borderedProminent)
                        .disabled(model.serviceOperation != nil || model.serviceDataBackupBlockReason(for: entry) != nil || backupDestinationFolder == nil)
                }
                if let backupDestinationFolder {
                    Text("New bundle: \(proposedBackupPath(for: entry, in: backupDestinationFolder))")
                        .font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Divider().padding(.vertical, 4)
                HStack {
                    Button("Choose Backup Bundle…", systemImage: "folder.badge.questionmark") { chooseRestoreBundle() }
                        .disabled(model.serviceOperation != nil)
                    if let restoreBundleURL {
                        Button("Verify Bundle", systemImage: "checkmark.shield") { Task { await model.verifyServiceDataBackup(at: restoreBundleURL.path, for: entry) } }
                            .disabled(model.serviceOperation != nil)
                    }
                }
                if let restoreBundleURL {
                    Text("Selected bundle: \(restoreBundleURL.path)").font(.caption2.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                if let inspection = model.serviceDataBackupInspection {
                    backupInspectionCard(inspection, target: entry)
                    if let restoreBundleURL {
                        Button("Preview Restore…", systemImage: "arrow.uturn.backward.circle") {
                            Task { await model.previewServiceDataBackupRestore(at: restoreBundleURL.path, for: entry) }
                        }
                        .buttonStyle(.bordered)
                        .disabled(model.serviceOperation != nil || model.serviceDataBackupBlockReason(for: entry) != nil || !inspectionMatches(inspection, entry: entry))
                    }
                }
                if let preview = model.serviceDataBackupPreview, let inspection = preview.backup {
                    SettingsInsetCard {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Restore preview", systemImage: "eye").font(.headline)
                            Text("This replaces all contents of the selected data directory with the verified bundle (\(inspection.manifest.files.count) files, \(backupByteCount(inspection.manifest.files)) bytes). Core first creates a verified recovery bundle of the current data. The instance remains stopped.")
                                .font(.subheadline).fixedSize(horizontal: false, vertical: true)
                            detailRows([("Target", "\(entry.instance.kind.rawValue) · \(entry.instance.name.value)"), ("Package", entry.instance.packageIdentifier), ("Recovery bundle", preview.recoveryPath ?? "Unavailable"), ("Preview expires", preview.expiresAt.map { DateFormatter.localizedString(from: $0, dateStyle: .medium, timeStyle: .short) } ?? "Unavailable")])
                            Button("Apply Restore…", systemImage: "arrow.uturn.backward", role: .destructive) {
                                confirmation = .restoreServiceData(entry: entry, path: restoreBundleURL?.path ?? "", recoveryPath: preview.recoveryPath ?? "Unavailable")
                            }
                            .settingsDestructiveTint()
                            .disabled(model.serviceOperation != nil || model.serviceDataBackupBlockReason(for: entry) != nil || preview.token == nil || !inspectionMatches(inspection, entry: entry) || (preview.expiresAt ?? .distantPast) <= Date())
                        }
                    }
                }
                if let path = model.serviceDataBackupRecoveryPath {
                    SettingsInsetCard {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Restore completed · service remains stopped", systemImage: "checkmark.circle.fill").font(.headline).foregroundStyle(.green)
                            Text("Recovery bundle: \(path)").font(.caption2.monospaced()).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if let notice = model.serviceDataBackupNotice {
                    if notice.hasPrefix("Restore completed, but old-data cleanup failed.") {
                        attention(notice)
                    } else {
                        Label(notice, systemImage: "info.circle").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func chooseBackupDestination() {
        guard let path = chooseDirectory(title: "Choose Backup Folder", prompt: "Choose Folder") else { return }
        backupDestinationFolder = URL(fileURLWithPath: path, isDirectory: true)
    }
    private func chooseRestoreBundle() {
        guard let path = chooseDirectory(title: "Choose Service Backup Bundle", prompt: "Choose Bundle") else { return }
        if let entry = selectedBackupEntry {
            let dataDirectory = (entry.instance.dataDirectory as NSString).standardizingPath
            let bundlePath = (path as NSString).standardizingPath
            if bundlePath == dataDirectory || bundlePath.hasPrefix(dataDirectory + "/") {
                restoreBundleWarning = "That bundle is inside the instance data directory. Choose a bundle stored elsewhere so restoring cannot delete it."
                return
            }
        }
        restoreBundleWarning = nil
        restoreBundleURL = URL(fileURLWithPath: path, isDirectory: true)
        model.clearServiceDataBackupReview()
    }
    private func proposedBackupPath(for entry: ServiceInstanceInventoryEntryWire, in folder: URL) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "vaelen-\(entry.instance.kind.rawValue)-\(entry.instance.name.value)-\(formatter.string(from: Date()))"
        return folder.appendingPathComponent(name, isDirectory: true).appendingPathExtension("bundle").path
    }
    private func createBackup(for entry: ServiceInstanceInventoryEntryWire) {
        guard let backupDestinationFolder else { return }
        let path = proposedBackupPath(for: entry, in: backupDestinationFolder)
        Task {
            let created = await model.createServiceDataBackup(for: entry, at: path)
            if created, selectedBackupEntry?.identity == entry.identity {
                restoreBundleURL = URL(fileURLWithPath: path, isDirectory: true)
            }
        }
    }
    private func backupOwnerSummary(_ owners: [ServiceInstanceClaimWire]) -> String {
        let summary = owners.map { owner in
            switch owner {
            case .manual: return "manual"
            case .project(let projectID, let alias, _): return "project \(projectID.description) · \(alias.value)"
            }
        }.joined(separator: ", ")
        return summary.isEmpty ? "No registered owner" : summary
    }
    private func backupServiceName(_ kind: ProjectServiceKind) -> String {
        switch kind {
        case .mysql: "MySQL"
        case .postgresql: "PostgreSQL"
        case .valkey: "Valkey"
        case .redis, .mailpit: kind.rawValue.capitalized
        }
    }
    private func inspectionMatches(_ inspection: ServiceDataBackupInspection, entry: ServiceInstanceInventoryEntryWire) -> Bool {
        inspection.manifest.engine == entry.instance.kind.rawValue && inspection.manifest.instance == entry.instance.name.value && inspection.manifest.packageIdentifier == entry.instance.packageIdentifier
    }
    private func backupInspectionCard(_ inspection: ServiceDataBackupInspection, target: ServiceInstanceInventoryEntryWire) -> some View {
        SettingsInsetCard {
            VStack(alignment: .leading, spacing: 10) {
                Label(inspectionMatches(inspection, entry: target) ? "Verified backup bundle" : "Bundle identity mismatch", systemImage: inspectionMatches(inspection, entry: target) ? "checkmark.shield.fill" : "exclamationmark.shield.fill")
                    .font(.headline).foregroundStyle(inspectionMatches(inspection, entry: target) ? Color.green : Color.orange)
                detailRows([
                    ("Engine", inspection.manifest.engine),
                    ("Instance", inspection.manifest.instance),
                    ("Package", inspection.manifest.packageIdentifier),
                    ("Created", DateFormatter.localizedString(from: inspection.manifest.createdAt, dateStyle: .medium, timeStyle: .short)),
                    ("Files", "\(inspection.manifest.files.count) files · \(backupByteCount(inspection.manifest.files)) bytes"),
                    ("Bundle SHA-256", inspection.bundleSHA256)
                ])
            }
        }
    }
    private func backupByteCount(_ files: [ServiceDataBackupFile]) -> UInt64 { files.reduce(0) { $0 + $1.bytes } }

    private func dnsPresentation(_ s: DNSStatus) -> ServiceControlPresentation {
        ServiceControlPresentation.dns(status: s, savedOn: model.savedServiceIntents?.contains("dns"), blockedReason: model.startupIssue(for: "dns"))
    }

    private func detailRows(_ rows: [(String, String)]) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                HStack(alignment: .top) {
                    Text(row.0).foregroundStyle(.secondary).frame(width: 112, alignment: .leading)
                    Text(row.1).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.caption).padding(.vertical, 8)
                if index < rows.count - 1 { Divider() }
            }
        }.padding(.vertical, 3).overlay(alignment: .top) { Divider() }.overlay(alignment: .bottom) { Divider() }
    }

    private func attention(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.orange)
            .fixedSize(horizontal: false, vertical: true).padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(.orange.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
    }

    private func perform(_ action: ServiceConfirmation) {
        confirmation = nil
        switch action.id {
        case "mysql-stop": Task { await model.stopMySQL() }
        case "mysql-remove": if let version = action.version { Task { await model.removeMySQL(version) } }
        case "mysql-initialize": Task { await model.startMySQL() }
        case "mailpit-stop": Task { await model.stopMailpit() }
        case "mailpit-remove": if let version = action.version { Task { await model.removeMailpit(version) } }
        case "meilisearch-stop": Task { await model.stopMeilisearch() }
        case "meilisearch-remove": if let version = action.version { Task { await model.removeMeilisearch(version) } }
        case "mariadb-stop": Task { await model.stopMariaDB() }
        case "mariadb-remove": if let version = action.version { Task { await model.removeMariaDB(version) } }
        case "minio-stop": Task { await model.stopMinIO() }
        case "minio-remove": if let version = action.version { Task { await model.removeMinIO(version) } }
        case "typesense-stop": Task { await model.stopTypesense() }
        case "typesense-remove": if let version = action.version { Task { await model.removeTypesense(version) } }
        case "mongodb-stop": Task { await model.stopMongoDB() }
        case "mongodb-remove": if let version = action.version { Task { await model.removeMongoDB(version) } }
        case "instance-remove": if let entry = action.backupEntry { Task { await model.removeServiceInstance(entry) } }
        case "caddy-stop": Task { await model.stopRouting() }
        case "dns-stop", "dns-disable": Task { await model.stopDNS() }
        case "ports-disable": Task { await model.removeStandardPorts() }
        case "tls-trust": Task { await model.trustLocalCA() }
        case "tls-remove": Task { await model.removeLocalCATrust() }
        case "dns-enable", "dns-retry": Task { await model.startDNS() }
        case "ports-enable", "ports-retry": Task { await model.installStandardPorts() }
        case "service-data-backup-restore":
            if let entry = action.backupEntry, let path = action.backupPath {
                Task { await model.applyServiceDataBackupRestore(at: path, for: entry) }
            }
        default: break
        }
    }

}

private struct ServiceConfirmation: Identifiable {
    let id: String
    let title: String
    let button: String
    let message: String
    var version: String?
    var backupEntry: ServiceInstanceInventoryEntryWire?
    var backupPath: String?
    var destructive = false
    static func removeServiceInstance(_ entry: ServiceInstanceInventoryEntryWire) -> Self { Self(id: "instance-remove", title: "Remove '\(entry.instance.name.value)'?", button: "Remove Instance", message: "Vaelen will remove the saved \(entry.instance.kind.rawValue) instance '\(entry.instance.name.value)' and its registration. Its data folder is already missing, so no database files are deleted by this action. This cannot be undone.", backupEntry: entry, destructive: true) }
    static func restoreServiceData(entry: ServiceInstanceInventoryEntryWire, path: String, recoveryPath: String) -> Self {
        Self(
            id: "service-data-backup-restore",
            title: "Replace this service's data?",
            button: "Replace Data",
            message: "This replaces every item in the data directory for \(entry.instance.kind.rawValue) instance ‘\(entry.instance.name.value)’ (package \(entry.instance.packageIdentifier)) with the verified bundle at \(path). Vaelen first creates and verifies a recovery bundle at \(recoveryPath). The service remains stopped. This cannot be undone from this confirmation.",
            backupEntry: entry,
            backupPath: path,
            destructive: true
        )
    }
    static func removeMySQL(_ version: String) -> Self { Self(id: "mysql-remove", title: "Remove MySQL package?", button: "Remove Package", message: "Vaelen will disable MySQL’s saved start intent, stop it safely if running, then remove only the verified Vaelen MySQL package. Your databases, configuration, and credentials are preserved.", version: version, destructive: true) }
    static func removeMailpit(_ version: String) -> Self { Self(id: "mailpit-remove", title: "Remove Mailpit package?", button: "Remove Package", message: "Vaelen will disable Mailpit’s saved start intent, stop it safely if running, then remove only the verified Vaelen Mailpit package. Your local inbox database and logs are preserved.", version: version, destructive: true) }
    static func removeMariaDB(_ version: String) -> Self { Self(id: "mariadb-remove", title: "Remove MariaDB package?", button: "Remove Package", message: "Vaelen stops its owned MariaDB process and removes only the verified package. Your databases and logs are preserved.", version: version, destructive: true) }
    static func removeMeilisearch(_ version: String) -> Self { Self(id: "meilisearch-remove", title: "Remove Meilisearch package?", button: "Remove Package", message: "Vaelen will stop its owned Meilisearch process, then remove only the verified package. Your index data and logs are preserved.", version: version, destructive: true) }
    static func removeTypesense(_ version: String) -> Self { Self(id: "typesense-remove", title: "Remove Typesense package?", button: "Remove Package", message: "Vaelen stops its owned Typesense process and removes only the verified package. Your index data, API key, and logs are preserved.", version: version, destructive: true) }
    static func removeMongoDB(_ version: String) -> Self { Self(id: "mongodb-remove", title: "Remove MongoDB package?", button: "Remove Package", message: "Vaelen stops its owned MongoDB process and removes only the verified package. Your database files and logs are preserved.", version: version, destructive: true) }
    static func removeMinIO(_ version: String) -> Self { Self(id: "minio-remove", title: "Remove MinIO package?", button: "Remove Package", message: "Vaelen will stop its owned MinIO process and remove only the verified executable. Your object data, local credentials, and logs are preserved.", version: version, destructive: true) }
    static let stopMySQL = Self(id: "mysql-stop", title: "Stop MySQL?", button: "Stop MySQL", message: "Projects depending on MySQL may lose their local database connection.", destructive: true)
    static let initializeMySQL = Self(id: "mysql-initialize", title: "Initialize MySQL data directory?", button: "Initialize & Start", message: "Core confirmed MySQL is not initialized. This creates Vaelen-managed database files at the reported data path; project files are not changed.")
    static let stopMailpit = Self(id: "mailpit-stop", title: "Stop Mailpit?", button: "Stop Mailpit", message: "The local inbox will be unavailable until Mailpit is started again.", destructive: true)
    static let stopMariaDB = Self(id: "mariadb-stop", title: "Stop MariaDB?", button: "Stop MariaDB", message: "Projects using MariaDB will lose their local database connection until it is started again.", destructive: true)
    static let stopMeilisearch = Self(id: "meilisearch-stop", title: "Stop Meilisearch?", button: "Stop Meilisearch", message: "Local search requests from Laravel Scout will fail until Meilisearch is started again.", destructive: true)
    static let stopTypesense = Self(id: "typesense-stop", title: "Stop Typesense?", button: "Stop Typesense", message: "Local search requests from Laravel Scout will fail until Typesense is started again.", destructive: true)
    static let stopMongoDB = Self(id: "mongodb-stop", title: "Stop MongoDB?", button: "Stop MongoDB", message: "Projects using this local document database will lose their MongoDB connection until it is started again.", destructive: true)
    static let stopMinIO = Self(id: "minio-stop", title: "Stop MinIO?", button: "Stop MinIO", message: "Local S3 requests from your projects will fail until MinIO is started again.", destructive: true)
    static let stopCaddy = Self(id: "caddy-stop", title: "Stop Caddy?", button: "Stop Caddy", message: "Local project sites will not be routed until Caddy is started again.", destructive: true)
    static let stopDNS = Self(id: "dns-stop", title: "Stop Vaelen DNS?", button: "Stop DNS", message: ".test hostnames may stop resolving. Externally owned resolvers will not be changed.", destructive: true)
    static let disableDNS = Self(id: "dns-disable", title: "Disable Vaelen DNS?", button: "Disable DNS", message: "Only Vaelen-owned resolver configuration is removed; external DNS is preserved.", destructive: true)
    static let enableDNS = Self(id: "dns-enable", title: "Enable Vaelen DNS?", button: "Continue…", message: "Vaelen installs its .test resolver only if Core can safely preserve existing DNS. macOS may ask you to approve its background helper.")
    static let retryDNS = Self(id: "dns-retry", title: "Retry Vaelen DNS setup?", button: "Retry…", message: "Core re-checks ownership before retrying. External resolver configuration remains untouched; macOS may request helper approval.")
    static let disablePorts = Self(id: "ports-disable", title: "Disable Standard Ports?", button: "Disable Ports", message: "Local sites on ports 80 and 443 may be unavailable. Only Vaelen-owned PF configuration is removed.", destructive: true)
    static let enablePorts = Self(id: "ports-enable", title: "Enable Standard Ports?", button: "Continue…", message: "Vaelen installs fixed forwarding only after helper-confirmed ownership. macOS may request background-helper approval.")
    static let retryPorts = Self(id: "ports-retry", title: "Retry Standard Ports setup?", button: "Retry…", message: "The helper verifies current ownership before retrying. External PF configuration is not adopted or replaced.")
    static let trustCA = Self(id: "tls-trust", title: "Trust Vaelen Local CA?", button: "Continue to macOS…", message: "macOS will request approval to trust Vaelen’s local certificate authority in your user Keychain.")
    static let removeTrust = Self(id: "tls-remove", title: "Remove Vaelen Local CA trust?", button: "Remove Trust…", message: "This asks Core to remove trust only when Vaelen has confirmed ownership of the trust setting.", destructive: true)
    static let manageTrust = Self(id: "tls-manage", title: "Manage Local CA Trust", button: "OK", message: "Automatic trust removal is unavailable because Vaelen cannot prove that it created this Keychain setting.")
}
