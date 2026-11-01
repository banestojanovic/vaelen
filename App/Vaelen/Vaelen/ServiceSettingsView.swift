import SwiftUI
import AppKit
import VaelenCore
import VaelenIPC

private struct LocalProxyFormValidation {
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

private struct LocalProxyHealthPresentation {
    struct Status {
        let title: String
        let tone: SettingsStateBadge.Tone
    }

    let ownershipStatus: Status?
    let routeStatus: Status?
    let upstreamStatus: Status?
    let nextStep: String?

    init(_ proxy: LocalProxyWire) {
        switch proxy.ownershipPhase {
        case .prepared:
            ownershipStatus = Status(title: "Preparing", tone: .pending)
            routeStatus = nil
            upstreamStatus = nil
            nextStep = nil
        case .deleting:
            ownershipStatus = Status(title: "Removing", tone: .pending)
            routeStatus = nil
            upstreamStatus = nil
            nextStep = nil
        case .active:
            ownershipStatus = nil
            switch proxy.caddyObservation {
            case .observed:
                routeStatus = Status(title: "Route active", tone: .healthy)
            case .notObserved:
                routeStatus = Status(title: "Route missing", tone: .attention)
            case .unavailable:
                routeStatus = Status(title: "Route unavailable", tone: .neutral)
            }
            switch proxy.upstreamReachability {
            case .reachable:
                upstreamStatus = Status(title: "Upstream reachable", tone: .healthy)
                nextStep = nil
            case .unreachable:
                upstreamStatus = Status(title: "Upstream unreachable", tone: .attention)
                nextStep = "Start the local server at the upstream URL above. Vaelen routes traffic but does not start it."
            case .unknown:
                upstreamStatus = Status(title: "Upstream unknown", tone: .neutral)
                nextStep = nil
            }
        }
    }
}

private enum ManagedSettingsService: String, CaseIterable, Identifiable, Hashable {
    case mysql = "MySQL", mailpit = "Mailpit", meilisearch = "Meilisearch", mariaDB = "MariaDB", minio = "MinIO", typesense = "Typesense", mongoDB = "MongoDB", caddy = "Caddy", dns = ".test Domains", https = "Local HTTPS", ports = "Standard Ports", serviceData = "Service Data"
    var id: String { rawValue }
    var symbol: String {
        switch self { case .mysql: "cylinder.split.1x2.fill"; case .mailpit: "envelope.fill"; case .meilisearch: "magnifyingglass"; case .mariaDB: "cylinder.split.1x2"; case .minio: "externaldrive.fill"; case .typesense: "magnifyingglass.circle.fill"; case .mongoDB: "cylinder.split.1x2"; case .caddy: "globe"; case .dns: "network"; case .https: "lock.shield"; case .ports: "cable.connector"; case .serviceData: "externaldrive.badge.timemachine" }
    }
}

struct ServicesSettingsView: View {
    let model: AppModel
    @Environment(\.openWindow) private var openWindow
    @State private var selected: ManagedSettingsService = .mysql
    @State private var available = false
    @State private var preserveSelectionOnTabChange = false
    @State private var confirmation: ServiceConfirmation?
    @State private var trustDetails: TLSTrustManagementDetails?
    @State private var showingTrustDetails = false
    @State private var selectedBackupInstanceID: String?
    @State private var backupDestinationFolder: URL?
    @State private var restoreBundleURL: URL?
    @State private var scoutSettingsCopied = false
    @State private var typesenseSettingsCopied = false
    @State private var mongoDBSettingsCopied = false
    @State private var minioSettingsCopied = false

    private var observation: (CoreStatusResponse, PHPVersionsResult?, RouterStatus?, DNSStatus?, TLSStatus?, StandardPortsStatus?, MySQLStatus?, MailpitStatus?)? {
        if case .running(let status, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = model.state {
            return (status, php, routing, dns, tls, ports, mysql, mailpit)
        }
        return nil
    }
    private var stateLine: String {
        if case .connecting = model.state { return "Connecting to Vaelen Core…" }
        if case .unavailable = model.state { return model.coreLaunchError ?? "Vaelen Core is unavailable." }
        if case .incompatible(let reason) = model.state { return reason }
        if let error = model.refreshError { return "Showing last confirmed state · \(error)" }
        return "State reported by Vaelen Core"
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Services").font(.title2.weight(.semibold)).lineLimit(1)
                Text(available ? "Install supported Vaelen components." : "Installed includes built-in services and capabilities.").font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
                }
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                Spacer()
                Picker("Service view", selection: $available) {
                    Text("Installed (\(countLabel(for: false)))").tag(false)
                    Text("Available (\(countLabel(for: true)))").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(width: 220)
                    .accessibilityLabel("Service inventory")
                    .help("Installed includes confirmed installed packages and Vaelen built-in services and capabilities.")
                Button("View Logs", systemImage: "doc.text.magnifyingglass") {
                    openWindow(id: "service-logs")
                    DispatchQueue.main.async { SettingsWindowActivation.activateApplication() }
                }
                .controlSize(.small)
                .accessibilityLabel("View managed service logs")
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh(); if selected == .serviceData { await model.refreshServiceDataBackupInventory() } } }
                    .buttonStyle(.borderless).help("Refresh service state")
            }.padding(.horizontal, 22).padding(.top, 44).padding(.bottom, 16)
            Divider()
            HStack(spacing: 0) {
                serviceList.frame(width: 270).background(.quaternary.opacity(0.12))
                Divider()
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        Text(stateLine).font(.caption).foregroundStyle(model.refreshError == nil ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        Group { if available { availableDetail } else { installedDetail } }.id(selected)
                        if let operation = model.serviceOperation {
                            Label(operation, systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.secondary)
                        }
                        if let error = model.serviceError ?? model.trustError ?? model.startupServiceIssueMessage {
                            Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading).background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
                        }
                    }.frame(maxWidth: 650, alignment: .leading).frame(maxWidth: .infinity, alignment: .topLeading).padding(22)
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
        .sheet(isPresented: $showingTrustDetails) {
            if let details = trustDetails { LocalTrustDetailsSheet(details: details) }
        }
        .onAppear { reconcileSelectionAfterInventoryChange(); if selected == .serviceData { Task { await model.refreshServiceDataBackupInventory() } } }
        .onChange(of: selected) { _, item in
            if item == .serviceData { Task { await model.refreshServiceDataBackupInventory() } }
            else { model.clearServiceDataBackupReview(); restoreBundleURL = nil; backupDestinationFolder = nil }
        }
        .onChange(of: available) { _, _ in
            if preserveSelectionOnTabChange { preserveSelectionOnTabChange = false; return }
            if let decision = SettingsInventorySelection.manualTabChange(
                currentItemID: selected.id,
                newTab: available ? .available : .installed,
                visibleItemIDs: listServices.map(\.id)
            ), let item = ManagedSettingsService(rawValue: decision.itemID) {
                selected = item
            }
        }
        .onChange(of: inventoryKey) { _, _ in reconcileSelectionAfterInventoryChange() }
    }

    private var serviceList: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if available {
                    sectionHeading("AVAILABLE PACKAGES")
                    if availablePackages.isEmpty {
                        Text(packageInventoryKnown ? "No additional supported packages are available." : packageInventoryPending ? "Checking package availability…" : "Available package state is unknown. Use Refresh in the page header to retry.")
                            .font(.caption).foregroundStyle(packageInventoryKnown || packageInventoryPending ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.vertical, 10)
                    }
                    ForEach(availablePackages, id: \.id) { serviceRow($0) }
                    if !packageInventoryKnown && !availablePackages.isEmpty { inventoryNote }
                } else {
                    sectionHeading("INSTALLED PACKAGES")
                    if installedPackages.isEmpty {
                        Text(packageInventoryKnown ? "No managed service packages are installed." : packageInventoryPending ? "Checking installed package state…" : "No confirmed package installs; some package states are unknown. Use Refresh in the page header to retry.")
                            .font(.caption).foregroundStyle(packageInventoryKnown || packageInventoryPending ? Color.secondary : Color.orange)
                            .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.vertical, 8)
                    }
                    ForEach(installedPackages, id: \.id) { serviceRow($0) }
                    if !packageInventoryKnown && !installedPackages.isEmpty { inventoryNote }
                    if !unknownPackages.isEmpty {
                        sectionHeading("PACKAGE STATE UNKNOWN")
                        Text("Core has not confirmed these packages as installed or available. No install or removal action is offered.")
                            .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, 14).padding(.bottom, 5)
                        ForEach(unknownPackages, id: \.id) { serviceRow($0) }
                    }
                    Divider().padding(.horizontal, 12).padding(.vertical, 8)
                    sectionHeading("BUILT-IN SERVICES & CAPABILITIES")
                    Text("Managed by Vaelen Core; enabling a capability is separate from installing a package.")
                        .font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 14).padding(.bottom, 5)
                    ForEach(builtInCapabilities, id: \.id) { serviceRow($0) }
                    sectionHeading("DATA MANAGEMENT")
                    serviceRow(.serviceData)
                }
            }.padding(.bottom, 12)
        }
    }

    private var unknownPackages: [ManagedSettingsService] {
        [.mysql, .mailpit, .meilisearch, .mariaDB, .minio, .typesense, .mongoDB].filter { packageState($0) == .unknown || packageState($0) == .pending }
    }
    private var listServices: [ManagedSettingsService] {
        available ? availablePackages : installedPackages + unknownPackages + builtInCapabilities
    }

    private var installedPackages: [ManagedSettingsService] {
        [.mysql, .mailpit, .meilisearch, .mariaDB, .minio, .typesense, .mongoDB].filter { packageState($0) == .installed }
    }

    private var availablePackages: [ManagedSettingsService] {
        [.mysql, .mailpit, .meilisearch, .mariaDB, .minio, .typesense, .mongoDB].filter { packageState($0) == .available }
    }

    private var builtInCapabilities: [ManagedSettingsService] { [.caddy, .dns, .https, .ports] }
    private var packageCount: SettingsInventoryCount {
        let states = [packageState(.mysql), packageState(.mailpit), packageState(.meilisearch), packageState(.mariaDB), packageState(.minio), packageState(.typesense), packageState(.mongoDB)]
        return SettingsInventoryCount(
            confirmedInstalledPackages: states.filter { $0 == .installed }.count,
            confirmedAvailablePackages: states.filter { $0 == .available }.count,
            unknownPackages: states.filter { $0 == .unknown }.count,
            pendingPackages: states.filter { $0 == .pending }.count,
            builtInItems: builtInCapabilities.count
        )
    }
    private var packageInventoryKnown: Bool { packageCount.unknownPackages == 0 && packageCount.pendingPackages == 0 }
    private var packageInventoryPending: Bool {
        isConnecting || model.isServiceReadPending("MySQL") || model.isServiceReadPending("Mailpit") || model.isServiceReadPending("Meilisearch") || model.isServiceReadPending("MariaDB") || model.isServiceReadPending("MinIO") || model.isServiceReadPending("Typesense") || model.isServiceReadPending("MongoDB")
    }
    private var inventoryKey: String {
        "\(packageState(.mysql)):\(packageState(.mailpit)):\(packageState(.meilisearch)):\(packageState(.mariaDB)):\(packageState(.minio)):\(packageState(.typesense)):\(packageState(.mongoDB)):\(model.isServiceReadPending("MySQL")):\(model.isServiceReadPending("Mailpit")):\(model.isServiceReadPending("Meilisearch")):\(model.isServiceReadPending("MariaDB")):\(model.isServiceReadPending("MinIO")):\(model.isServiceReadPending("Typesense")):\(model.isServiceReadPending("MongoDB"))"
    }
    private func countLabel(for availableTab: Bool) -> String {
        let label = packageCount.label(for: availableTab ? .available : .installed)
        return packageInventoryPending && !label.contains("checking") ? "\(label) · checking" : label
    }
    private func reconcileSelectionAfterInventoryChange() {
        guard selected == .mysql || selected == .mailpit || selected == .meilisearch || selected == .mariaDB || selected == .minio || selected == .typesense || selected == .mongoDB else { return }
        guard !selectedPackageReadPending else { return }
        let state = packageState(selected)
        guard state == .installed || state == .available else { return }
        let decision = SettingsInventorySelection.reconcile(itemID: selected.id, currentTab: available ? .available : .installed, observedState: state)
        guard decision.tab != (available ? .available : .installed) else { return }
        preserveSelectionOnTabChange = true
        available = decision.tab == .available
    }
    private func packageState(_ service: ManagedSettingsService) -> ManagedPackageInventoryState {
        if service == .mariaDB {
            let pending = model.isServiceReadPending("MariaDB")
            return .classify(coreState: model.mariaDBStatus?.state.rawValue, installedVersion: model.mariaDBStatus?.installedVersion, readPending: pending || isConnecting)
        }
        if service == .typesense {
            let pending = model.isServiceReadPending("Typesense")
            return .classify(coreState: model.typesenseStatus?.state.rawValue, installedVersion: model.typesenseStatus?.installedVersion, readPending: pending || isConnecting)
        }
        if service == .mongoDB {
            let pending = model.isServiceReadPending("MongoDB")
            return .classify(coreState: model.mongoDBStatus?.state.rawValue, installedVersion: model.mongoDBStatus?.installedVersion, readPending: pending || isConnecting)
        }
        if service == .minio {
            let pending = model.isServiceReadPending("MinIO")
            return .classify(coreState: model.minioStatus?.state.rawValue, installedVersion: model.minioStatus?.installedVersion, readPending: pending || isConnecting)
        }
        if service == .meilisearch {
            let pending = model.isServiceReadPending("Meilisearch")
            return .classify(coreState: model.meilisearchStatus?.state.rawValue, installedVersion: model.meilisearchStatus?.installedVersion, readPending: pending || isConnecting)
        }
        let pending = model.isServiceReadPending(service == .mysql ? "MySQL" : "Mailpit")
        guard let observed = observation else { return .classify(coreState: nil, installedVersion: nil, readPending: pending || isConnecting) }
        if service == .mysql {
            return .classify(coreState: observed.6?.state.rawValue, installedVersion: observed.6?.installedVersion, readPending: pending)
        }
        return .classify(coreState: observed.7?.state.rawValue, installedVersion: observed.7?.installedVersion, readPending: pending)
    }
    private var selectedPackageReadPending: Bool {
        (selected == .mysql || selected == .mailpit || selected == .meilisearch || selected == .mariaDB || selected == .minio || selected == .typesense || selected == .mongoDB) &&
            (isConnecting || model.isServiceReadPending(readKey(selected)))
    }
    private var inventoryNote: some View {
        HStack(spacing: 6) {
            if packageInventoryPending { ProgressView().controlSize(.mini) }
            Image(systemName: packageInventoryPending ? "arrow.triangle.2.circlepath" : "questionmark.circle")
            Text(packageInventoryPending ? "Other package states are still being checked." : "Some package states are unavailable; only confirmed classifications are listed.")
        }.font(.caption2).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 14).padding(.vertical, 5)
    }
    private func sectionHeading(_ title: String) -> some View {
        Text(title).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            .padding(.horizontal, 16).padding(.top, 16).padding(.bottom, 5)
    }
    private func serviceRow(_ service: ManagedSettingsService) -> some View {
        let summary = rowSummary(service)
        let detail = rowDetail(service)
        return Button { selected = service } label: {
            HStack(spacing: 10) {
                Image(systemName: service.symbol).foregroundStyle(selected == service ? Color.accentColor : Color.secondary).frame(width: 18)
                VStack(alignment: .leading, spacing: 3) {
                    Text(service.rawValue).font(.system(size: 13, weight: .medium)).lineLimit(1)
                    Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                }.frame(maxWidth: .infinity, alignment: .leading).layoutPriority(1)
                SettingsStateDot(title: "", tone: rowTone(summary))
            }
            .padding(.horizontal, 13).padding(.vertical, 10)
            .background(selected == service ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 7)
            .accessibilityAddTraits(selected == service ? .isSelected : [])
            .help(detail ?? summary)
            .accessibilityHint(detail ?? summary)
    }

    private func rowSummary(_ service: ManagedSettingsService) -> String {
        if service == .serviceData {
            if let error = model.serviceDataBackupInventoryError { return "Inventory unavailable · \(error)" }
            let count = backupEntries.count
            return count == 0 ? "Back up or restore MySQL, PostgreSQL, and Valkey data" : "\(count) backup-supported service instances"
        }
        if service == .mysql || service == .mailpit || service == .meilisearch || service == .mariaDB || service == .minio || service == .mongoDB {
            switch packageState(service) {
            case .pending: return "Checking package state…"
            case .unknown: return "Package state unknown · no package action"
            case .installed, .available: break
            }
        }
        if model.isServiceReadPending(readKey(service)) || isConnecting { return "Checking status…" }
        guard let o = observation else {
            if model.isServiceReadPending(readKey(service)) || isConnecting { return "Checking status…" }
            return "State unavailable"
        }
        switch service {
        case .mysql: guard let s = o.6 else { return readPending("MySQL") }; return mysqlSummary(s)
        case .mailpit: guard let s = o.7 else { return readPending("Mailpit") }; return "\(s.installedVersion ?? "Mailpit") · \(s.state.rawValue)"
        case .meilisearch: guard let s = model.meilisearchStatus else { return readPending("Meilisearch") }; return "\(s.installedVersion ?? "Meilisearch") · \(s.state.rawValue)"
        case .mariaDB: guard let s = model.mariaDBStatus else { return readPending("MariaDB") }; return "\(s.installedVersion ?? "MariaDB") · \(s.state.rawValue)"
        case .minio: guard let s = model.minioStatus else { return readPending("MinIO") }; return "\(s.installedVersion ?? "MinIO") · \(s.state.rawValue)"
        case .typesense: guard let s = model.typesenseStatus else { return readPending("Typesense") }; return "\(s.installedVersion ?? "Typesense") · \(s.state.rawValue)"
        case .mongoDB: guard let s = model.mongoDBStatus else { return readPending("MongoDB") }; return "\(s.installedVersion ?? "MongoDB") · \(s.state.rawValue)"
        case .caddy: guard let s = o.2 else { return readPending("routing") }; return "\(s.providerVersion ?? "Caddy") · \(s.state == .running && s.health == .healthy ? "Running" : s.state == .stopped ? "Stopped" : "Needs attention")"
        case .dns: guard let s = o.3 else { return readPending("DNS") }; return "Capability · \(dnsPresentation(s).title)"
        case .https: guard let s = o.4 else { return readPending("TLS") }; return "Capability · \(TLSTrustControlPresentation(s).title)"
        case .ports: guard let s = o.5 else { return readPending("standard-ports") }; return "Capability · \(portsPresentation(s).title)"
        case .serviceData: return "Back up or restore a stopped named service instance"
        }
    }
    private var isConnecting: Bool { ifConnecting(model.state) }
    private func rowDetail(_ service: ManagedSettingsService) -> String? {
        guard !model.isServiceReadPending(readKey(service)) else { return nil }
        guard let o = observation else { return nil }
        switch service {
        case .dns: return o.3.flatMap { dnsPresentation($0).detail }
        case .ports: return o.5.flatMap { portsPresentation($0).detail }
        case .serviceData: return "Verified bundles, explicit restore preview, and recovery copy"
        default: return nil
        }
    }
    private func ifConnecting(_ state: AppModel.State) -> Bool { if case .connecting = state { true } else { false } }
    private func readKey(_ service: ManagedSettingsService) -> String {
        switch service { case .mysql: "MySQL"; case .mailpit: "Mailpit"; case .meilisearch: "Meilisearch"; case .mariaDB: "MariaDB"; case .minio: "MinIO"; case .typesense: "Typesense"; case .mongoDB: "MongoDB"; case .caddy: "routing"; case .dns: "DNS"; case .https: "TLS"; case .ports: "standard-ports"; case .serviceData: "service-data-backup" }
    }
    private func readPending(_ key: String) -> String { model.isServiceReadPending(key) || isConnecting ? "Checking status…" : "State unavailable" }
    private func mysqlSummary(_ s: MySQLStatus) -> String {
        switch s.state { case .running where s.health == "healthy": return "\(s.selectedVersion ?? s.installedVersion ?? "MySQL") · Running"; case .running: return "Needs attention · \(s.health)"; case .notInstalled: return "Not installed"; case .stopped, .installed: return "\(s.selectedVersion ?? s.installedVersion ?? "MySQL") · Stopped"; default: return "Needs attention · \(s.health)" }
    }

    @ViewBuilder private var installedDetail: some View {
        if selected == .serviceData {
            serviceDataBackupDetail
        } else if selectedPackageReadPending || ((selected == .mysql || selected == .mailpit || selected == .meilisearch || selected == .mariaDB || selected == .minio || selected == .typesense || selected == .mongoDB) && packageState(selected) == .pending) {
            inventoryDetail(title: selected.rawValue, pending: true)
        } else if (selected == .mysql || selected == .mailpit || selected == .meilisearch || selected == .mariaDB || selected == .minio || selected == .typesense || selected == .mongoDB), packageState(selected) == .unknown {
            inventoryDetail(title: selected.rawValue, pending: false)
        } else if let o = observation, !model.isServiceReadPending(readKey(selected)), !isConnecting {
            switch selected {
            case .mysql: if let s = o.6 { mysqlDetail(s) } else { unavailableDetail("MySQL") }
            case .mailpit: if let s = o.7 { mailpitDetail(s) } else { unavailableDetail("Mailpit") }
            case .meilisearch: if let s = model.meilisearchStatus { meilisearchDetail(s) } else { unavailableDetail("Meilisearch") }
            case .mariaDB: if let s = model.mariaDBStatus { mariaDBDetail(s) } else { unavailableDetail("MariaDB") }
            case .minio: if let s = model.minioStatus { minioDetail(s) } else { unavailableDetail("MinIO") }
            case .typesense: if let s = model.typesenseStatus { typesenseDetail(s) } else { unavailableDetail("Typesense") }
            case .mongoDB: if let s = model.mongoDBStatus { mongoDBDetail(s) } else { unavailableDetail("MongoDB") }
            case .caddy: if let s = o.2 { caddyDetail(s) } else { unavailableDetail("Caddy") }
            case .dns: if let s = o.3 { dnsDetail(s) } else { unavailableDetail("DNS") }
            case .https: if let s = o.4 { tlsDetail(s) } else { unavailableDetail("Local HTTPS") }
            case .ports: if let s = o.5 { portsDetail(s) } else { unavailableDetail("Standard Ports") }
            case .serviceData: Text("Choose Service Data from Installed to manage a named-instance backup.")
            }
        } else {
            let pending = isConnecting || model.isServiceReadPending(readKey(selected))
            VStack(alignment: .leading, spacing: 10) {
                Label(pending ? "Checking \(selected.rawValue) status…" : "\(selected.rawValue) status unavailable", systemImage: pending ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle")
                    .font(.headline).foregroundStyle(pending ? Color.secondary : Color.orange)
                if pending { ProgressView().controlSize(.small) }
                Text(pending ? "Waiting for Core to confirm observed package and service state." : "Core did not provide an authoritative report. No healthy or stopped state is inferred.")
                    .font(.subheadline).foregroundStyle(.secondary)
                if !pending { Text("Use Refresh in the page header to retry.").font(.caption).foregroundStyle(.secondary) }
            }
        }
    }

    @ViewBuilder private var availableDetail: some View {
        if selected == .serviceData {
            Text("Service data backup and recovery are available from the Installed tab.").font(.subheadline).foregroundStyle(.secondary)
        } else if selectedPackageReadPending {
            inventoryDetail(title: selected.rawValue, pending: true)
        } else if !listServices.contains(selected) {
            if packageInventoryPending {
                VStack(alignment: .leading, spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Checking Core package observations…").font(.subheadline).foregroundStyle(.secondary)
                }
            } else if !packageInventoryKnown {
                VStack(alignment: .leading, spacing: 10) {
                    Label("Package state partially unavailable", systemImage: "exclamationmark.triangle").font(.headline).foregroundStyle(.orange)
                    Text("Unknown packages are listed separately under Installed. Core must confirm a package as not installed before it is offered here. Use Refresh in the page header to retry.").font(.subheadline).foregroundStyle(.secondary)
                }
            } else if availablePackages.isEmpty {
                Text("No additional supported packages are available. Built-in capabilities are managed under Installed.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text("Choose a supported component to install.").font(.subheadline).foregroundStyle(.secondary)
            }
        } else {
            serviceHeader(selected, state: "Available")
            Text(availableDescription(selected))
                .foregroundStyle(.secondary)
            SettingsInsetCard {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Install details").font(.headline)
                    detailRows(availableInstallRows(selected))
                }
            }
            Button("Install \(selected.rawValue)", systemImage: "arrow.down.circle.fill") {
                switch selected {
                case .mysql: Task { await model.installMySQL() }
                case .mailpit: Task { await model.installMailpit() }
                case .meilisearch: Task { await model.installMeilisearch() }
                case .mariaDB: Task { await model.installMariaDB() }
                case .minio: Task { await model.installMinIO() }
                case .typesense: Task { await model.installTypesense() }
                case .mongoDB: Task { await model.installMongoDB() }
                default: break
                }
            }.buttonStyle(.borderedProminent).tint(.accentColor).disabled(model.serviceOperation != nil)
            Text("Only the package is installed. Starting the service is a separate action; existing project data is preserved.").font(.caption).foregroundStyle(.secondary)
            if selected == .minio {
                Label("The MinIO Community source repository is archived. This pinned release does not receive upstream security updates; use it for local development only.", systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func availableDescription(_ service: ManagedSettingsService) -> String {
        switch service {
        case .mysql: "Install a managed MySQL server for local project databases."
        case .mailpit: "Capture local development email without sending it externally."
        case .meilisearch: "Install Meilisearch for Laravel Scout and local full-text search."
        case .mariaDB: "Install a Vaelen-managed MariaDB server for local development databases."
        case .minio: "Build the MinIO Community server from pinned source for local S3-compatible object storage."
        case .typesense: "Install Typesense for Laravel Scout and local typo-tolerant search."
        case .mongoDB: "Install MongoDB Community Server for local document database development."
        default: "Choose a supported component to install."
        }
    }

    private func availableInstallRows(_ service: ManagedSettingsService) -> [(String, String)] {
        switch service {
        case .mysql:
            [("Package", observation?.6?.selectedVersion ?? observation?.6?.installedVersion ?? "Verified MySQL release"), ("Configuration", "Managed by Vaelen Core"), ("Data", "Created only by explicit initialization; preserved across updates")]
        case .mailpit:
            [("Package", observation?.7?.installedVersion ?? "Verified Mailpit release"), ("License", "MIT"), ("Data", "Local message database; retained across restarts")]
        case .mariaDB:
            [("Package", MariaDBModule.defaultVersion), ("Architecture", "Apple silicon · macOS 15 or later"), ("Endpoint", "127.0.0.1:3307"), ("Data", "Vaelen-managed data remains when the package is removed")]
        case .meilisearch:
            [("Package", MeilisearchModule.defaultVersion), ("License", "MIT community build"), ("Endpoint", "127.0.0.1:7700"), ("Data", "Managed index data is retained when the package is removed")]
        case .typesense:
            [("Package", TypesenseModule.defaultVersion), ("License", "GPL-3.0"), ("Endpoint", "127.0.0.1:8108"), ("Data", "Managed index data is retained when the package is removed")]
        case .mongoDB:
            [("Package", MongoDBModule.defaultVersion), ("License", MongoDBModule.manifest.license), ("Architecture", "Apple silicon · macOS 14 or later"), ("Endpoint", "127.0.0.1:27017"), ("Data", "Database files and logs are retained when the package is removed")]
        case .minio:
            [("Package", MinIOModule.defaultVersion), ("Build toolchain", "Go \(MinIOManifest.community2025_10_15.goVersion) · checksum verified"), ("S3 API", "127.0.0.1:9000"), ("Console", "127.0.0.1:9001"), ("Data", "Retained when the package is removed")]
        default:
            []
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
            model.clearServiceDataBackupReview()
        })
    }
    private var serviceDataBackupDetail: some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.serviceData, state: "Manual · Core verified")
            Text("Create integrity-checked backups or restore the MySQL default instance or an exact named PostgreSQL or Valkey instance. Core requires the service to be stopped and unclaimed by projects. A restore keeps a verified recovery bundle and leaves the service stopped.")
                .font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if model.isSettingsFixture {
                Label("UI fixture · actions are simulated and write no files", systemImage: "testtube.2")
                    .font(.caption).foregroundStyle(.orange)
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
                            .disabled(model.serviceOperation != nil || model.serviceDataBackupBlockReason(for: entry) != nil || preview.token == nil)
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

    private func inventoryDetail(title: String, pending: Bool) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(pending ? "Checking \(title) package state…" : "\(title) package state unknown", systemImage: pending ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle")
                .font(.headline).foregroundStyle(pending ? Color.secondary : Color.orange)
            Text(pending ? "Showing the selected item while Core refreshes its package observation. No install or removal action is offered until the result is confirmed." : "The service observation does not prove that a package is installed or available. No package action is offered. Use Refresh in the page header to retry.")
                .font(.subheadline).foregroundStyle(.secondary)
            if pending { ProgressView().controlSize(.small) }
        }
    }

    private func mysqlDetail(_ s: MySQLStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.mysql, state: mysqlSummary(s))
            HStack(spacing: 8) {
                if s.state == .notInstalled {
                    Button("Install MySQL", systemImage: "arrow.down.circle.fill") { Task { await model.installMySQL() } }.buttonStyle(.borderedProminent)
                } else if s.state == .running {
                    Button("Stop MySQL", systemImage: "stop.fill") { confirmation = .stopMySQL }.buttonStyle(.bordered)
                } else if s.state == .stopped || s.state == .installed || s.state == .unhealthy {
                    if s.health == "not-initialized" {
                        Button("Initialize & Start…", systemImage: "play.fill") { confirmation = .initializeMySQL }.buttonStyle(.borderedProminent)
                    } else {
                        Button("Start MySQL", systemImage: "play.fill") { Task { await model.startMySQL() } }.buttonStyle(.borderedProminent)
                    }
                }
                if s.state == .running {
                    let action = MySQLDatabaseViewerAction.tablePlus(mysql: s, tablePlusInstalled: model.isTablePlusInstalled)
                    Button("Open in TablePlus", systemImage: "cylinder.split.1x2") { model.openMySQLInTablePlus(s) }.buttonStyle(.bordered).disabled(!action.isEnabled).help(action.reason)
                }
                Spacer()
                if let version = s.installedVersion, [.running, .stopped, .installed].contains(s.state) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Remove MySQL Package…", systemImage: "trash", role: .destructive) { confirmation = .removeMySQL(version) }
                            .settingsDestructiveTint()
                            .disabled(model.serviceOperation != nil)
                    }
                }
            }
            if s.state == .conflict || s.state == .unhealthy || s.health != "healthy" && s.state == .running {
                attention("MySQL is \(s.health). Check its port and process state, then retry Start when safe.")
            }
            SettingsInsetCard {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Connection").font(.headline)
                    detailRows([("Host", "127.0.0.1"), ("Port", String(s.port)), ("Socket", s.socket), ("Observed", "\(s.state.rawValue) · \(s.health)")])
                    Text("For a project-specific database, use the project’s Database action.").font(.caption).foregroundStyle(.secondary)
                }
            }
            HStack(alignment: .top, spacing: 10) {
                locationCard("Data directory", path: s.datadir, symbol: "externaldrive") { model.revealMySQLDataFiles(s) }
                locationCard("Package binaries", path: s.executablePath, symbol: "shippingbox") { model.revealMySQLBinaries(s) }
            }
            detailRows([("Installed package", s.installedVersion ?? "Not installed"), ("Selected version", s.selectedVersion ?? "Unavailable"), ("Data policy", "Preserved across package updates")])
        }
    }

    private func mailpitDetail(_ s: MailpitStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.mailpit, state: "\(s.state.rawValue) · \(s.health)")
            HStack {
                if s.state == .notInstalled { Button("Install Mailpit", systemImage: "arrow.down.circle.fill") { Task { await model.installMailpit() } }.buttonStyle(.borderedProminent) }
                else if s.state == .running {
                    Button("Stop Mailpit", systemImage: "stop.fill") { confirmation = .stopMailpit }.buttonStyle(.bordered)
                    Button("Open Mailpit", systemImage: "arrow.up.right.square") { Task { await model.openMailpit() } }.buttonStyle(.borderedProminent)
                } else { Button("Start Mailpit", systemImage: "play.fill") { Task { await model.startMailpit() } }.buttonStyle(.borderedProminent) }
                Spacer()
                if let version = s.installedVersion, [.running, .stopped, .installed].contains(s.state) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Remove Mailpit Package…", systemImage: "trash", role: .destructive) { confirmation = .removeMailpit(version) }
                            .settingsDestructiveTint()
                            .disabled(model.serviceOperation != nil)
                    }
                }
            }
            if s.state == .conflict || s.state == .unhealthy { attention("Mailpit health is \(s.health). Retry after reviewing the service status.") }
            SettingsInsetCard {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Package & local inbox").font(.headline)
                    detailRows([("Installed package", s.installedVersion ?? "Not installed"), ("Inbox URL", s.uiEndpoint), ("SMTP port", String(s.smtpPort)), ("Observed", "\(s.state.rawValue) · \(s.health)")])
                }
            }
        }
    }

    private func meilisearchDetail(_ s: MeilisearchStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.meilisearch, state: "\(s.state.rawValue) · \(s.health)")
            HStack {
                switch s.state {
                case .notInstalled:
                    Button("Install Meilisearch", systemImage: "arrow.down.circle.fill") { Task { await model.installMeilisearch() } }.buttonStyle(.borderedProminent)
                case .running:
                    Button("Stop Meilisearch", systemImage: "stop.fill") { confirmation = .stopMeilisearch }.buttonStyle(.bordered)
                case .installed, .stopped:
                    Button("Start Meilisearch", systemImage: "play.fill") { Task { await model.startMeilisearch() } }.buttonStyle(.borderedProminent)
                case .unhealthy where s.pid != nil:
                    Button("Stop Meilisearch", systemImage: "stop.fill") { confirmation = .stopMeilisearch }.buttonStyle(.bordered)
                case .unhealthy, .conflict:
                    EmptyView()
                }
                Button(scoutSettingsCopied ? "Copied Scout .env" : "Copy Scout .env", systemImage: scoutSettingsCopied ? "checkmark" : "doc.on.doc") { copyScoutSettings() }.buttonStyle(.bordered)
                Spacer()
                if let version = s.installedVersion, [.running, .stopped, .installed].contains(s.state) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Remove Meilisearch Package…", systemImage: "trash", role: .destructive) { confirmation = .removeMeilisearch(version) }
                            .settingsDestructiveTint()
                            .disabled(model.serviceOperation != nil)
                    }
                }
            }
            if s.state == .conflict || s.state == .unhealthy { attention("Meilisearch health is \(s.health). Review the local port owner before retrying.") }
            SettingsInsetCard {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Laravel Scout connection").font(.headline)
                    detailRows([("Endpoint", s.endpoint), ("Package", s.installedVersion ?? "Not installed"), ("Observed", "\(s.state.rawValue) · \(s.health)"), ("Index data", s.dataDirectory)])
                    Text("SCOUT_DRIVER=meilisearch\nMEILISEARCH_HOST=\(s.endpoint)")
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                    Text("Vaelen binds to localhost. The Meilisearch development environment does not require an API key.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func copyScoutSettings() {
        guard let status = model.meilisearchStatus else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("SCOUT_DRIVER=meilisearch\nMEILISEARCH_HOST=\(status.endpoint)", forType: .string)
        scoutSettingsCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { scoutSettingsCopied = false }
    }

    private func typesenseDetail(_ s: TypesenseStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.typesense, state: "\(s.state.rawValue) · \(s.health)")
            HStack {
                switch s.state {
                case .notInstalled: Button("Install Typesense", systemImage: "arrow.down.circle.fill") { Task { await model.installTypesense() } }.buttonStyle(.borderedProminent)
                case .running: Button("Stop Typesense", systemImage: "stop.fill") { confirmation = .stopTypesense }.buttonStyle(.bordered)
                case .installed, .stopped: Button("Start Typesense", systemImage: "play.fill") { Task { await model.startTypesense() } }.buttonStyle(.borderedProminent)
                case .unhealthy where s.pid != nil: Button("Stop Typesense", systemImage: "stop.fill") { confirmation = .stopTypesense }.buttonStyle(.bordered)
                case .unhealthy, .conflict: EmptyView()
                }
                Button(typesenseSettingsCopied ? "Copied Scout .env" : "Copy Scout .env", systemImage: typesenseSettingsCopied ? "checkmark" : "doc.on.doc") { copyTypesenseSettings(s) }.buttonStyle(.bordered)
                Spacer()
                if let version = s.installedVersion, [.running, .stopped, .installed].contains(s.state) {
                    Menu("More", systemImage: "ellipsis") { Button("Remove Typesense Package…", systemImage: "trash", role: .destructive) { confirmation = .removeTypesense(version) }.settingsDestructiveTint().disabled(model.serviceOperation != nil) }
                }
            }
            if s.state == .conflict || s.state == .unhealthy { attention("Typesense health is \(s.health). Review the local port owner before retrying.") }
            SettingsInsetCard {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Laravel Scout connection").font(.headline)
                    detailRows([("Endpoint", s.endpoint), ("Package", s.installedVersion ?? "Not installed"), ("Observed", "\(s.state.rawValue) · \(s.health)"), ("Index data", s.dataDirectory)])
                    Text(verbatim: "SCOUT_DRIVER=typesense\nTYPESENSE_API_KEY=\(s.apiKey)\nTYPESENSE_HOST=127.0.0.1\nTYPESENSE_PORT=\(s.port)\nTYPESENSE_PROTOCOL=http")
                        .font(.caption.monospaced()).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                    Text("Typesense is bound to localhost. Its generated admin key is stored with owner-only permissions.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func copyTypesenseSettings(_ status: TypesenseStatus) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("SCOUT_DRIVER=typesense\nTYPESENSE_API_KEY=\(status.apiKey)\nTYPESENSE_HOST=127.0.0.1\nTYPESENSE_PORT=\(status.port)\nTYPESENSE_PROTOCOL=http", forType: .string)
        typesenseSettingsCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { typesenseSettingsCopied = false }
    }

    private func mongoDBDetail(_ status: MongoDBStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.mongoDB, state: "\(status.state.rawValue) · \(status.health)")
            HStack {
                switch status.state {
                case .notInstalled: Button("Install MongoDB", systemImage: "arrow.down.circle.fill") { Task { await model.installMongoDB() } }.buttonStyle(.borderedProminent)
                case .running: Button("Stop MongoDB", systemImage: "stop.fill") { confirmation = .stopMongoDB }.buttonStyle(.bordered)
                case .installed, .stopped: Button("Start MongoDB", systemImage: "play.fill") { Task { await model.startMongoDB() } }.buttonStyle(.borderedProminent)
                case .unhealthy where status.pid != nil: Button("Stop MongoDB", systemImage: "stop.fill") { confirmation = .stopMongoDB }.buttonStyle(.bordered)
                case .unhealthy, .conflict: EmptyView()
                }
                if let version = status.installedVersion {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Remove MongoDB Package…", systemImage: "trash", role: .destructive) { confirmation = .removeMongoDB(version) }
                            .settingsDestructiveTint().disabled(model.serviceOperation != nil)
                    }
                }
            }.disabled(model.serviceOperation != nil)
            if status.state == .conflict || status.state == .unhealthy { attention("MongoDB health is \(status.health). Review the local port owner before retrying.") }
            SettingsInsetCard {
                VStack(alignment: .leading, spacing: 9) {
                    Text("MongoDB connection").font(.headline)
                    detailRows([("Endpoint", status.endpoint), ("Package", status.installedVersion ?? "Not installed"), ("Observed", "\(status.state.rawValue) · \(status.health)"), ("Database files", status.dataDirectory)])
                    Text(verbatim: "MONGODB_URI=\(status.endpoint)/<database>")
                        .font(.caption.monospaced()).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                    Button(mongoDBSettingsCopied ? "Copied MongoDB URI" : "Copy MongoDB URI", systemImage: mongoDBSettingsCopied ? "checkmark" : "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(status.endpoint, forType: .string)
                        mongoDBSettingsCopied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { mongoDBSettingsCopied = false }
                    }.buttonStyle(.bordered)
                    Text("Vaelen binds MongoDB to localhost without authentication for local development. Choose a database name in your application URI. Database files and logs remain when the package is removed.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func mariaDBDetail(_ s: MariaDBStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.mariaDB, state: "\(s.state.rawValue) · \(s.health)")
            HStack {
                switch s.state {
                case .notInstalled: Button("Install MariaDB", systemImage: "arrow.down.circle.fill") { Task { await model.installMariaDB() } }.buttonStyle(.borderedProminent)
                case .running: Button("Stop MariaDB", systemImage: "stop.fill") { confirmation = .stopMariaDB }.buttonStyle(.bordered)
                case .installed, .stopped: Button("Start MariaDB", systemImage: "play.fill") { Task { await model.startMariaDB() } }.buttonStyle(.borderedProminent)
                case .unhealthy where s.pid != nil: Button("Stop MariaDB", systemImage: "stop.fill") { confirmation = .stopMariaDB }.buttonStyle(.bordered)
                case .unhealthy, .conflict: EmptyView()
                }
                Spacer()
                if let version = s.installedVersion, [.running, .stopped, .installed].contains(s.state) {
                    Menu("More", systemImage: "ellipsis") { Button("Remove MariaDB Package…", systemImage: "trash", role: .destructive) { confirmation = .removeMariaDB(version) }.settingsDestructiveTint().disabled(model.serviceOperation != nil) }
                }
            }
            if s.state == .conflict || s.state == .unhealthy { attention("MariaDB health is \(s.health). Review the local port owner before retrying.") }
            SettingsInsetCard {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Local database connection").font(.headline)
                    detailRows([("Package", s.installedVersion ?? "Not installed"), ("Host", "127.0.0.1"), ("Port", String(s.port)), ("User", "root"), ("Data", s.dataDirectory), ("Log", s.logPath)])
                    Text("DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=\(String(s.port))").font(.caption.monospaced()).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading).background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                    Text("MariaDB binds to localhost. Vaelen installs and runs this package without requiring Homebrew.").font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }

    private func minioDetail(_ s: MinIOStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.minio, state: "\(s.state.rawValue) · \(s.health)")
            HStack {
                switch s.state {
                case .notInstalled:
                    Button("Build MinIO", systemImage: "hammer.fill") { Task { await model.installMinIO() } }.buttonStyle(.borderedProminent)
                case .running:
                    Button("Stop MinIO", systemImage: "stop.fill") { confirmation = .stopMinIO }.buttonStyle(.bordered)
                    Button("Open Console", systemImage: "safari") { if let url = URL(string: s.consoleURL) { NSWorkspace.shared.open(url) } }.buttonStyle(.bordered)
                case .installed, .stopped:
                    Button("Start MinIO", systemImage: "play.fill") { Task { await model.startMinIO() } }.buttonStyle(.borderedProminent)
                case .unhealthy where s.pid != nil:
                    Button("Stop MinIO", systemImage: "stop.fill") { confirmation = .stopMinIO }.buttonStyle(.bordered)
                case .unhealthy, .conflict:
                    EmptyView()
                }
                Button(minioSettingsCopied ? "Copied S3 settings" : "Copy Laravel S3 settings", systemImage: minioSettingsCopied ? "checkmark" : "doc.on.doc") { copyMinIOSettings(s) }.buttonStyle(.bordered).disabled(s.accessKey == nil || s.secretKey == nil)
                Spacer()
                if let version = s.installedVersion, [.running, .stopped, .installed].contains(s.state) {
                    Menu("More", systemImage: "ellipsis") {
                        Button("Remove MinIO Package…", systemImage: "trash", role: .destructive) { confirmation = .removeMinIO(version) }.settingsDestructiveTint().disabled(model.serviceOperation != nil)
                    }
                }
            }
            if s.state == .conflict || s.state == .unhealthy { attention("MinIO health is \(s.health). Review ports 9000 and 9001 before retrying.") }
            SettingsInsetCard {
                VStack(alignment: .leading, spacing: 9) {
                    Text("Local S3-compatible object storage").font(.headline)
                    detailRows([("S3 endpoint", s.endpoint), ("Console", s.consoleURL), ("Access key", s.accessKey ?? "Available after first start"), ("Secret key", s.secretKey ?? "Available after first start"), ("Package", s.installedVersion ?? "Not installed"), ("Object data", s.dataDirectory), ("Log", s.logPath)])
                    Text("AWS_ACCESS_KEY_ID=\(s.accessKey ?? "<access-key>")\nAWS_SECRET_ACCESS_KEY=\(s.secretKey ?? "<secret-key>")\nAWS_DEFAULT_REGION=us-east-1\nAWS_BUCKET=your-bucket\nAWS_USE_PATH_STYLE_ENDPOINT=true\nAWS_ENDPOINT=\(s.endpoint)")
                        .font(.caption.monospaced()).textSelection(.enabled).padding(10).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(nsColor: .textBackgroundColor).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                    Text("Create a bucket in the MinIO Console before using the Laravel settings. Credentials are stored in Vaelen support data with owner-only permissions. Object data and credentials remain when the package is removed.")
                        .font(.caption).foregroundStyle(.secondary)
                    Label("The MinIO Community source repository is archived. This pinned release does not receive upstream security updates; use it for local development only.", systemImage: "exclamationmark.triangle")
                        .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func copyMinIOSettings(_ status: MinIOStatus) {
        guard let accessKey = status.accessKey, let secretKey = status.secretKey else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString("AWS_ACCESS_KEY_ID=\(accessKey)\nAWS_SECRET_ACCESS_KEY=\(secretKey)\nAWS_DEFAULT_REGION=us-east-1\nAWS_BUCKET=your-bucket\nAWS_USE_PATH_STYLE_ENDPOINT=true\nAWS_ENDPOINT=\(status.endpoint)", forType: .string)
        minioSettingsCopied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { minioSettingsCopied = false }
    }

    private func caddyDetail(_ s: RouterStatus) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.caddy, state: "\(s.state) · \(s.health)")
            HStack {
                if s.state == .running { Button("Stop Caddy", systemImage: "stop.fill") { confirmation = .stopCaddy }.buttonStyle(.bordered) }
                else { Button("Start Caddy", systemImage: "play.fill") { Task { await model.startRouting() } }.buttonStyle(.borderedProminent) }
            }
            if s.health != .healthy { attention("Caddy health is \(s.health). Routing actions are available through Core; external services are not adopted.") }
            detailRows([("Observed", "\(s.state) · \(s.health)"), ("Version", s.providerVersion ?? "Unavailable"), ("Routes", "\(s.routeCount) configured")])
        }
    }

    private func dnsDetail(_ s: DNSStatus) -> some View {
        let p = dnsPresentation(s)
        return VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.dns, state: p.title)
            if let detail = p.detail { attention(detail) }
            HStack {
                switch p.action {
                case .enable: Button("Enable DNS…", systemImage: "power") { confirmation = .enableDNS }.buttonStyle(.borderedProminent)
                case .retry: Button("Retry DNS…", systemImage: "arrow.clockwise") { confirmation = .retryDNS }.buttonStyle(.borderedProminent)
                case .stop, .disable: Button("Stop DNS", systemImage: "stop.fill") { confirmation = .stopDNS }.buttonStyle(.bordered)
                case nil: EmptyView()
                }
                if p.canDisable && p.action == .retry { Button("Disable DNS…") { confirmation = .disableDNS }.buttonStyle(.borderless) }
            }
            detailRows([("Observed", "\(s.state.rawValue) · \(s.responderState.rawValue) · \(s.health)"), ("Ownership", s.ownership.rawValue), ("Port", "\(s.port)"), ("Resolver", "/etc/resolver/test")])
        }
    }

    private func tlsDetail(_ s: TLSStatus) -> some View {
        let trust = TLSTrustControlPresentation(s)
        return VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.https, state: trust.title)
            Text(s.trustObserved ? "Trust is observed in the user Keychain." : "Local HTTPS trust is not confirmed. Trust is a separate explicit Keychain operation.")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                if trust.canTrust { Button("Trust Local CA…", systemImage: "lock.shield") { confirmation = .trustCA }.buttonStyle(.borderedProminent) }
                if trust.canManageTrust { Button("Manage Trust Details…", systemImage: "info.circle") { trustDetails = trust.manageTrustDetails(caFingerprint: s.caFingerprint, certificatePath: s.caCertificatePath); showingTrustDetails = trustDetails != nil }.buttonStyle(.bordered) }
                if trust.canRemove {
                    Spacer()
                    Menu("More", systemImage: "ellipsis") {
                        Button("Remove Vaelen CA Trust…", systemImage: "lock.slash", role: .destructive) { confirmation = .removeTrust }
                            .settingsDestructiveTint()
                    }
                }
            }
            if let detail = s.detail { attention(detail) }
            detailRows([("Observed trust", s.trustObserved ? "Trusted" : "Not trusted"), ("Provenance", s.trustProvenance.rawValue), ("CA SHA-256", s.caFingerprint ?? "Unavailable"), ("Certificate", s.caCertificatePath ?? "Unavailable"), ("TLS port", "\(s.tlsPort)")])
        }
    }

    private func portsDetail(_ s: StandardPortsStatus) -> some View {
        let p = portsPresentation(s)
        return VStack(alignment: .leading, spacing: 16) {
            serviceHeader(.ports, state: p.title)
            if let detail = p.detail { attention(detail) }
            HStack {
                switch p.action {
                case .enable: Button("Enable Standard Ports…", systemImage: "power") { confirmation = .enablePorts }.buttonStyle(.borderedProminent)
                case .retry: Button("Retry Port Setup…", systemImage: "arrow.clockwise") { confirmation = .retryPorts }.buttonStyle(.borderedProminent)
                case .disable: Button("Disable Standard Ports…", systemImage: "stop.fill") { confirmation = .disablePorts }.buttonStyle(.bordered)
                case .stop: EmptyView()
                case nil: EmptyView()
                }
            }
            detailRows([("HTTP", "127.0.0.1:\(s.httpPort)"), ("HTTPS", "127.0.0.1:\(s.httpsPort)"), ("Observed", "\(s.state.rawValue) · \(s.ownership?.rawValue ?? "unknown")"), ("Details", s.detail ?? s.conflict ?? "No diagnostic reported")])
        }
    }

    private func dnsPresentation(_ s: DNSStatus) -> ServiceControlPresentation {
        ServiceControlPresentation.dns(status: s, savedOn: model.savedServiceIntents?.contains("dns"), blockedReason: model.startupIssue(for: "dns"))
    }
    private func portsPresentation(_ s: StandardPortsStatus) -> ServiceControlPresentation {
        ServiceControlPresentation.standardPorts(status: s, savedOn: model.savedServiceIntents?.contains("standard-ports"), blockedReason: model.startupIssue(for: "standard-ports"))
    }
    private func serviceHeader(_ service: ManagedSettingsService, state: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: service.symbol).font(.title2).foregroundStyle(Color.accentColor).frame(width: 34)
            VStack(alignment: .leading, spacing: 4) { Text(service.rawValue).font(.title2.weight(.semibold)); Text(serviceSubtitle(service, state: state)).font(.subheadline).foregroundStyle(.secondary) }
            Spacer()
            if model.refreshError != nil {
                SettingsStateBadge(title: "Last confirmed · \(serviceStateLabel(state))", tone: .neutral)
            } else {
                SettingsStateBadge(title: serviceStateLabel(state), tone: serviceTone(state))
            }
        }
    }
    private func serviceSubtitle(_ service: ManagedSettingsService, state: String) -> String {
        if service == .mysql, let version = state.split(separator: "·").first?.trimmingCharacters(in: .whitespaces), !version.isEmpty { return "MySQL \(version) · Managed by Vaelen" }
        return switch service {
        case .mysql, .mailpit, .meilisearch, .mariaDB, .minio, .typesense, .mongoDB: "Managed by Vaelen Core"
        case .caddy: "Local project site routing · Caddy"
        case .dns: "Owned responder · local .test domains"
        case .https: "Vaelen local certificate authority"
        case .ports: "Public local HTTP/HTTPS endpoints"
        case .serviceData: "Named service data backup and recovery"
        }
    }
    private func serviceStateLabel(_ state: String) -> String {
        let lower = state.lowercased()
        if lower.contains("unavailable") { return "Unavailable" }
        if lower.contains("conflict") || lower.contains("unhealthy") || lower.contains("attention") || lower.contains("error") { return "Needs attention" }
        if lower.contains("checking") { return "Checking" }
        if lower.contains("running") { return "Running" }
        if lower.contains("stopped") { return "Stopped" }
        if lower.contains("trusted") { return "Trusted" }
        if lower.contains("enabled") || lower == "on" { return "Enabled" }
        return state
    }
    private func serviceTone(_ value: String) -> SettingsStateBadge.Tone {
        let lower = value.lowercased()
        if lower.contains("unavailable") || lower.contains("attention") || lower.contains("conflict") || lower.contains("error") || lower.contains("unhealthy") || lower.contains("not trusted") { return .attention }
        if lower.contains("checking") { return .pending }
        if lower.contains("running") || lower.contains("healthy") || lower.contains("trusted") || lower == "on" || lower == "enabled" { return .healthy }
        return .neutral
    }
    private func rowTone(_ value: String) -> SettingsStateBadge.Tone { serviceTone(value) }
    private func locationCard(_ title: String, path: String, symbol: String, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: symbol).font(.subheadline.weight(.medium))
            Text(path).font(.caption2.monospaced()).foregroundStyle(.secondary).lineLimit(2).textSelection(.enabled)
            Button("Reveal", systemImage: "folder") { action() }.buttonStyle(.borderless).disabled(!FileManager.default.fileExists(atPath: path))
        }
        .padding(12).frame(maxWidth: .infinity, minHeight: 110, alignment: .topLeading)
        .background(Color(nsColor: .controlBackgroundColor).opacity(0.65), in: RoundedRectangle(cornerRadius: 9))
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
    private func unavailableDetail(_ name: String) -> some View {
        return VStack(alignment: .leading, spacing: 10) {
            let pending = isConnecting || model.isServiceReadPending(name == "Caddy" ? "routing" : name)
            Label(pending ? "Checking \(name) status…" : "\(name) status unavailable", systemImage: pending ? "arrow.triangle.2.circlepath" : "exclamationmark.triangle").font(.headline)
            if pending { ProgressView().controlSize(.small) }
            Text(pending ? "Core is checking this capability. The previous observed value is not presented as current." : "Core did not provide an authoritative status. No healthy or stopped state is inferred.").font(.subheadline).foregroundStyle(.secondary)
            if !pending { Text("Use Refresh in the page header to retry.").font(.caption).foregroundStyle(.secondary) }
        }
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

struct NetworkSecuritySettingsView: View {
    let model: AppModel
    @State private var action: NetworkAction?
    @State private var showingTrustDetails = false
    @State private var proxyHostname = ""
    @State private var proxyUpstreamURL = ""
    private var status: (DNSStatus?, TLSStatus?, StandardPortsStatus?) {
        if case .running(_, _, _, _, let dns, let tls, let ports, _, _) = model.state {
            return (model.isServiceReadPending("DNS") ? nil : dns,
                    model.isServiceReadPending("TLS") ? nil : tls,
                    model.isServiceReadPending("standard-ports") ? nil : ports)
        }
        return (nil, nil, nil)
    }
    var body: some View {
        VStack(spacing: 0) {
            SettingsPageHeader("Network & Security", subtitle: "Local domains, web ports, and HTTPS trust on this Mac.") {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.refresh() } }.buttonStyle(.borderless).help("Refresh network status")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let error = model.refreshError { Label("Showing last confirmed state · \(error)", systemImage: "clock.arrow.circlepath").font(.caption).foregroundStyle(.orange) }
                    capability(title: ".test Domain Resolver", symbol: "network", readKey: "DNS", description: "Resolve local .test hostnames through Vaelen-owned DNS.", status: status.0.map(dnsPresentation) ?? readState("DNS"), detail: status.0.map { "\($0.conflict ?? $0.health) · ownership \($0.ownership.rawValue) · responder \($0.responderState.rawValue) · 127.0.0.1:\($0.port)" } ?? readDetail("DNS")) {
                    if let dns = status.0 {
                        let control = ServiceControlPresentation.dns(status: dns, savedOn: model.savedServiceIntents?.contains("dns"), blockedReason: model.startupIssue(for: "dns"))
                        switch control.action {
                        case .enable: Button("Enable DNS…") { action = .dnsEnable }.buttonStyle(.borderedProminent)
                        case .retry: Button("Retry DNS…") { action = .dnsRetry }.buttonStyle(.borderedProminent)
                        case .stop, .disable: Button("Stop DNS…") { action = .dnsStop }.buttonStyle(.bordered)
                        case nil: EmptyView()
                        }
                        if control.canDisable && control.action == .retry { Button("Disable DNS…") { action = .dnsDisable }.buttonStyle(.bordered) }
                    } else if !model.isServiceReadPending("DNS") { Text("Use Refresh in the page header to retry.").font(.caption).foregroundStyle(.secondary) }
                }
                    capability(title: "Standard Ports", symbol: "cable.connector", readKey: "standard-ports", description: "Route local HTTP and HTTPS through ports 80 and 443.", status: status.2.map(portsPresentation) ?? readState("standard-ports"), detail: status.2.map { "HTTP :\($0.httpPort) · HTTPS :\($0.httpsPort) · ownership \($0.ownership?.rawValue ?? "unknown") · \($0.detail ?? $0.conflict ?? "No conflict reported.")" } ?? readDetail("standard-ports")) {
                    if let ports = status.2 {
                        let control = ServiceControlPresentation.standardPorts(status: ports, savedOn: model.savedServiceIntents?.contains("standard-ports"), blockedReason: model.startupIssue(for: "standard-ports"))
                        switch control.action {
                        case .enable: Button("Enable Standard Ports…") { action = .portsEnable }.buttonStyle(.borderedProminent)
                        case .retry: Button("Retry Port Setup…") { action = .portsRetry }.buttonStyle(.borderedProminent)
                        case .disable: Button("Disable Standard Ports…") { action = .portsDisable }.buttonStyle(.bordered)
                        case .stop: EmptyView()
                        case nil: EmptyView()
                        }
                    } else if !model.isServiceReadPending("standard-ports") { Text("Use Refresh in the page header to retry.").font(.caption).foregroundStyle(.secondary) }
                }
                    capability(title: "Local HTTPS", symbol: "lock.shield", readKey: "TLS", description: "Use Vaelen’s local certificate authority for HTTPS on .test sites.", status: status.1.map { TLSTrustControlPresentation($0).title } ?? readState("TLS"), detail: status.1.map { ["Trust: \($0.trustObserved ? "observed" : "not observed")", "Provenance: \($0.trustProvenance.rawValue)", "CA SHA-256: \($0.caFingerprint ?? "unavailable")", "Certificate: \($0.caCertificatePath ?? "path unavailable")", $0.detail ?? "Local .test certificate authority"].joined(separator: "\n") } ?? readDetail("TLS")) {
                    if let tls = status.1 {
                        let control = TLSTrustControlPresentation(tls)
                        if control.canTrust { Button("Trust Local CA…") { action = .trust }.buttonStyle(.borderedProminent) }
                        if control.canManageTrust { Button("Manage Trust Details…") { showingTrustDetails = true }.buttonStyle(.bordered) }
                        if control.canRemove {
                            Spacer()
                            Menu("More", systemImage: "ellipsis") {
                                Button("Remove Vaelen Trust…", role: .destructive) { action = .removeTrust }
                                    .settingsDestructiveTint()
                            }
                        }
                     } else if !model.isServiceReadPending("TLS") { Text("Use Refresh in the page header to retry.").font(.caption).foregroundStyle(.secondary) }
                }
                    localProxiesCard
                    if let operation = model.serviceOperation { Label(operation, systemImage: "arrow.triangle.2.circlepath").font(.caption).foregroundStyle(.secondary) }
                    if let error = model.serviceError ?? model.trustError { Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true).padding(12).background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8)) }
                }.frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .topLeading).padding(22)
            }
        }
        .confirmationDialog(action?.title ?? "Confirm", isPresented: Binding(get: { action != nil }, set: { if !$0 { action = nil } }), titleVisibility: .visible) {
            if let action { Button(action.button, role: action.destructive ? .destructive : nil) { perform(action) }.tint(action.destructive ? .red : .accentColor); Button("Cancel", role: .cancel) { self.action = nil } }
        } message: { Text(action?.message ?? "") }
        .sheet(isPresented: $showingTrustDetails) {
            if let tls = status.1, let details = TLSTrustControlPresentation(tls).manageTrustDetails(caFingerprint: tls.caFingerprint, certificatePath: tls.caCertificatePath) {
                LocalTrustDetailsSheet(details: details)
            }
        }
    }

    private var localProxiesCard: some View {
        let validation = LocalProxyFormValidation(hostname: proxyHostname, upstreamURL: proxyUpstreamURL, proxies: model.localProxies)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "arrow.left.arrow.right").foregroundStyle(Color.accentColor).frame(width: 28, height: 28).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                Text("Local Proxies").font(.headline)
                Spacer()
                if let proxies = model.localProxies { SettingsStateBadge(title: "\(proxies.count) configured", tone: .neutral) }
                else { SettingsStateBadge(title: "Unavailable", tone: .attention) }
            }
            Text("Serve a loopback development server through a local .test hostname. Vaelen does not start the upstream server.").font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Hostname").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    TextField("frontend.test", text: $proxyHostname).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("Proxy hostname")
                    if let error = validation.hostnameError {
                        Label(error, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                            .accessibilityIdentifier("Proxy hostname validation error")
                    }
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text("Upstream URL").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    TextField("http://127.0.0.1:3000", text: $proxyUpstreamURL).textFieldStyle(.roundedBorder)
                        .accessibilityLabel("HTTP loopback upstream URL")
                    if let error = validation.upstreamError {
                        Label(error, systemImage: "exclamationmark.circle.fill").font(.caption).foregroundStyle(.red)
                            .accessibilityIdentifier("Proxy upstream validation error")
                    }
                }
            }
            HStack {
                Spacer()
                Button("Add Proxy") {
                    let hostname = proxyHostname
                    let upstreamURL = proxyUpstreamURL
                    Task { await model.addLocalProxy(hostname: hostname, upstreamURL: upstreamURL) }
                }.buttonStyle(.borderedProminent).disabled(!validation.isReady)
            }
            if model.localProxies == nil {
                Label(model.localProxiesError ?? "Core has not confirmed local proxy state.", systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.orange).textSelection(.enabled)
            } else if let proxies = model.localProxies, proxies.isEmpty {
                Text("No local proxies configured.").font(.caption).foregroundStyle(.secondary)
            }
            ForEach(model.localProxies ?? [], id: \.routeID) { proxy in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text(proxy.hostname).font(.subheadline.weight(.semibold))
                        Spacer()
                        if let route = model.localProxyRoute(proxy) {
                            Button("Open", systemImage: "arrow.up.right.square") { model.openProjectRoute(route) }.buttonStyle(.borderless)
                            Button("Copy URL", systemImage: "doc.on.doc") { model.copyProjectRouteURL(route) }.buttonStyle(.borderless)
                        }
                        Menu("More", systemImage: "ellipsis") {
                            Button("Remove", systemImage: "trash", role: .destructive) { Task { await model.removeLocalProxy(hostname: proxy.hostname) } }
                                .settingsDestructiveTint()
                        }
                    }
                    Text(proxy.upstreamURL).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    let health = LocalProxyHealthPresentation(proxy)
                    HStack(spacing: 6) {
                        if let status = health.ownershipStatus {
                            SettingsStateBadge(title: status.title, tone: status.tone)
                        } else {
                            if let status = health.routeStatus {
                                SettingsStateBadge(title: status.title, tone: status.tone)
                            }
                            if let status = health.upstreamStatus {
                                SettingsStateBadge(title: status.title, tone: status.tone)
                            }
                        }
                    }
                    if let nextStep = health.nextStep {
                        Text(nextStep).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }.padding(10).background(Color(nsColor: .windowBackgroundColor).opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
            }
            if let error = model.localProxiesError, model.localProxies != nil {
                Label(error, systemImage: "exclamationmark.triangle.fill").font(.caption).foregroundStyle(.red).textSelection(.enabled)
            }
        }.padding(14).background(Color(nsColor: .controlBackgroundColor).opacity(0.62), in: RoundedRectangle(cornerRadius: 9))
    }

    private func capability<Action: View>(title: String, symbol: String, readKey: String, description: String, status: String, detail: String?, @ViewBuilder actions: () -> Action) -> some View {
        let checking = status == "Checking" || coreConnecting || model.isServiceReadPending(readKey)
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: symbol).foregroundStyle(Color.accentColor).frame(width: 28, height: 28).background(Color.accentColor.opacity(0.1), in: RoundedRectangle(cornerRadius: 7))
                Text(title).font(.headline)
                Spacer()
                if checking { ProgressView().controlSize(.small); Text("Checking").font(.caption).foregroundStyle(.secondary) }
                else if model.refreshError != nil { SettingsStateBadge(title: "Last confirmed · \(status)", tone: .neutral) }
                else { SettingsStateBadge(title: status, tone: capabilityTone(status)) }
            }
            Text(description).font(.subheadline).foregroundStyle(.secondary)
            if checking, let detail { Text("Current read is pending. Last report: \(detail)").font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            else if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 9) { if !checking { actions() } }
        }.padding(14).background(Color(nsColor: .controlBackgroundColor).opacity(0.62), in: RoundedRectangle(cornerRadius: 9))
    }
    private func readState(_ key: String) -> String {
        if case .connecting = model.state { return "Checking" }
        return model.isServiceReadPending(key) ? "Checking" : "Unavailable"
    }
    private var coreConnecting: Bool { if case .connecting = model.state { true } else { false } }
    private func readDetail(_ key: String) -> String {
        if model.isServiceReadPending(key) || coreConnecting { return "Core is checking this capability. No state is inferred while the read is pending." }
        return "Core did not provide an authoritative report. No healthy or stopped state is inferred."
    }
    private func capabilityTone(_ value: String) -> SettingsStateBadge.Tone {
        if value.localizedCaseInsensitiveContains("unavailable") || value.localizedCaseInsensitiveContains("conflict") || value.localizedCaseInsensitiveContains("attention") || value.localizedCaseInsensitiveContains("unhealthy") || value.localizedCaseInsensitiveContains("not trusted") || value.localizedCaseInsensitiveContains("failed") { return .attention }
        if value == "Checking" { return .pending }
        if value.localizedCaseInsensitiveContains("running") || value.localizedCaseInsensitiveContains("trusted") || value.localizedCaseInsensitiveContains("enabled") || value.localizedCaseInsensitiveContains("healthy") || value == "On" { return .healthy }
        return .neutral
    }
    private func dnsPresentation(_ s: DNSStatus) -> String { ServiceControlPresentation.dns(status: s, savedOn: model.savedServiceIntents?.contains("dns"), blockedReason: model.startupIssue(for: "dns")).title }
    private func portsPresentation(_ s: StandardPortsStatus) -> String { ServiceControlPresentation.standardPorts(status: s, savedOn: model.savedServiceIntents?.contains("standard-ports"), blockedReason: model.startupIssue(for: "standard-ports")).title }
    private func perform(_ action: NetworkAction) {
        self.action = nil
        switch action.id {
        case "dns-stop", "dns-disable": Task { await model.stopDNS() }
        case "dns-enable", "dns-retry": Task { await model.startDNS() }
        case "ports-disable": Task { await model.removeStandardPorts() }
        case "ports-enable", "ports-retry": Task { await model.installStandardPorts() }
        case "trust": Task { await model.trustLocalCA() }
        case "remove-trust": Task { await model.removeLocalCATrust() }
        default: break
        }
    }
}

private struct NetworkAction {
    let id: String; let title: String; let button: String; let message: String; var destructive = false
    static let dnsStop = Self(id: "dns-stop", title: "Stop Vaelen DNS?", button: "Stop DNS", message: ".test hostnames may stop resolving. External DNS configuration is preserved.", destructive: true)
    static let dnsDisable = Self(id: "dns-disable", title: "Disable Vaelen DNS?", button: "Disable DNS", message: "Only Vaelen-owned resolver configuration is removed. External resolver configuration is preserved.", destructive: true)
    static let dnsEnable = Self(id: "dns-enable", title: "Enable Vaelen DNS?", button: "Continue…", message: "Vaelen installs its .test resolver only if Core can safely preserve existing DNS. macOS may ask you to approve its background helper.")
    static let dnsRetry = Self(id: "dns-retry", title: "Retry Vaelen DNS setup?", button: "Retry…", message: "Core re-checks ownership before retrying. External resolver configuration remains untouched; macOS may request helper approval.")
    static let portsDisable = Self(id: "ports-disable", title: "Disable Standard Ports?", button: "Disable Ports", message: "Local sites on ports 80/443 may be unavailable. Only Vaelen-owned PF state can be removed.", destructive: true)
    static let portsEnable = Self(id: "ports-enable", title: "Enable Standard Ports?", button: "Continue…", message: "Vaelen installs fixed forwarding only after helper-confirmed ownership. macOS may request background-helper approval.")
    static let portsRetry = Self(id: "ports-retry", title: "Retry Standard Ports setup?", button: "Retry…", message: "The helper verifies current ownership before retrying. External PF configuration is not adopted or replaced.")
    static let trust = Self(id: "trust", title: "Trust Vaelen Local CA?", button: "Continue to macOS…", message: "macOS will request approval to trust Vaelen’s local CA in your user Keychain.")
    static let removeTrust = Self(id: "remove-trust", title: "Remove Vaelen CA trust?", button: "Remove Trust", message: "Core removes trust only when Vaelen has confirmed provenance.", destructive: true)
    static let manageTrust = Self(id: "manage-trust", title: "Manage Trust", button: "OK", message: "Vaelen did not create this trust override. Verify the full SHA-256 in Keychain Access; do not delete certificates or change other trust settings.")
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
