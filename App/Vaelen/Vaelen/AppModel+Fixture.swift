import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
#if VAELEN_SETTINGS_FIXTURES
    static func settingsFixtureModel(arguments: [String]) -> AppModel? {
        guard let argument = arguments.first(where: { $0.hasPrefix("--settings-fixture=") }) else { return nil }
            let mode = String(argument.dropFirst("--settings-fixture=".count))
            let model = AppModel()
            model.isSettingsFixture = true
            model.settingsFixtureMode = mode
            model.settingsFixturePopover = arguments.contains("--settings-fixture-popover")
            model.settingsFixturePopoverAttention = arguments.contains("--settings-fixture-popover-attention")
            model.settingsFixtureReduceMotion = arguments.contains("--settings-fixture-reduce-motion")
            model.settingsFixtureReduceTransparency = arguments.contains("--settings-fixture-reduce-transparency")
            model.settingsFixtureMenu = arguments.contains("--settings-fixture-menu")
            model.settingsFixtureDark = arguments.contains("--settings-fixture-dark")
            model.settingsFixtureLight = arguments.contains("--settings-fixture-light")
            if let tabArgument = arguments.first(where: { $0.hasPrefix("--settings-fixture-popover-tab=") }) {
                model.settingsFixturePopoverTab = String(tabArgument.dropFirst("--settings-fixture-popover-tab=".count))
            }
            if let pageArgument = arguments.first(where: { $0.hasPrefix("--settings-page=") }) {
                let page = String(pageArgument.dropFirst("--settings-page=".count))
                model.settingsFixturePage = SettingsPage(rawValue: page)
                if model.settingsFixturePage == nil {
                    model.state = .unavailable
                    model.coreLaunchError = "Fixture: unsupported Settings page \(page)."
                    return model
                }
            }
            if let selectionArgument = arguments.first(where: { $0.hasPrefix("--settings-fixture-php-selection=") }) {
                model.settingsFixturePHPSelection = String(selectionArgument.dropFirst("--settings-fixture-php-selection=".count))
            }
            if let workspaceArgument = arguments.first(where: { $0.hasPrefix("--settings-fixture-workspace=") }) {
                model.settingsFixtureWorkspaceSection = String(workspaceArgument.dropFirst("--settings-fixture-workspace=".count))
            }
            if let projectArgument = arguments.first(where: { $0.hasPrefix("--settings-fixture-workspace-project=") }) {
                model.settingsFixtureWorkspaceProject = String(projectArgument.dropFirst("--settings-fixture-workspace-project=".count))
            }
            if let mailArgument = arguments.first(where: { $0.hasPrefix("--settings-fixture-mail-message=") }) {
                model.settingsFixtureMailMessageIndex = Int(String(mailArgument.dropFirst("--settings-fixture-mail-message=".count)))
            }
            model.settingsFixtureWorkspaceRelease = arguments.contains("--settings-fixture-workspace-release")
            model.settingsFixtureWorkspaceWizard = arguments.contains("--settings-fixture-workspace-wizard")
            model.mailUnreadCount = 3
            if mode == "empty" { model.serviceReadiness = .ready }
            switch mode {
            case "pending":
                model.state = .connecting
                model.lastServiceSnapshot = AppModel.ServiceSnapshot(
                    routing: RouterStatus(provider: "Caddy", providerVersion: "2.10", state: .running, health: .healthy, routeCount: 1),
                    dns: DNSStatus(state: .installed, ownership: .vaelen, resolverContent: "nameserver 127.0.0.1 port 53", port: 53, pid: 4243, responderState: .ownedRunning, health: "healthy"),
                    mysql: MySQLStatus(state: .starting, health: "starting", installedVersion: "8.4.11", selectedVersion: "8.4.11", pid: nil, port: 3306, socket: "/fixture/mysql.sock", datadir: "/fixture/mysql-data", executablePath: "/fixture/mysqld"),
                    mailpit: MailpitStatus(state: .running, health: "healthy", installedVersion: "1.21", pid: 4242, smtpPort: 1025, httpPort: 8025, database: "/fixture/mailpit.db", uiEndpoint: "http://127.0.0.1:8025", executablePath: "/fixture/mailpit"))
                model.pendingServiceReads = ["PHP", "routing", "DNS", "TLS", "standard-ports", "MySQL", "Mailpit", "Meilisearch", "MariaDB", "MinIO", "Typesense", "MongoDB"]
                model.phpCatalogReadPending = true
                model.phpConfigurationReadPending = true
            case "unavailable":
                model.state = .unavailable
                model.coreLaunchError = "Your sites are offline until Core starts again. Nothing in your projects has changed."
            case "partial", "empty", "icon-preview", "installed", "all-installed", "install-failed", "remove-failed", "php-settings", "php-settings-no-default", "php-settings-error", "php-settings-invalid", "php-settings-saving", "php-update-review", "php-update-progress", "php-update-unknown-total", "php-update-success", "php-update-failed", "php-update-checking", "php-update-check-failed", "php-release-security", "php-release-coexist", "php-release-stale", "node-settings-selected", "node-settings-unpinned", "node-settings-unavailable", "project-adoption", "project-sharing", "service-backup", "services-attention":
                model.settingsFixtureOperationFailure = mode == "install-failed" || mode == "remove-failed"
                let isPopoverSiteFixture = model.settingsFixturePopover && (mode == "project-adoption" || mode == "project-sharing")
                let mysqlState: MySQLState = mode == "services-attention" ? .conflict : model.settingsFixturePopoverAttention ? .unhealthy : mode == "node-settings-selected" || isPopoverSiteFixture ? .running : mode == "partial" ? .unhealthy : (mode == "installed" || mode == "all-installed" || mode == "remove-failed") ? .stopped : .notInstalled
                let mysqlVersion = isPopoverSiteFixture || mode == "services-attention" ? "8.4.3" : (mode == "node-settings-selected" || mode == "installed" || mode == "all-installed" || mode == "remove-failed" || model.settingsFixturePopoverAttention) ? "8.4.11" : nil
                let mysql = MySQLStatus(
                    state: mysqlState,
                    health: mysqlState == .unhealthy ? "identity-unverified" : mysqlState == .stopped ? "stopped" : mysqlState == .running ? "healthy" : "not-installed",
                    installedVersion: mysqlVersion,
                    selectedVersion: mysqlState == .running ? mysqlVersion : nil,
                    pid: mysqlState == .running ? 41207 : mysqlState == .unhealthy ? 4242 : nil,
                    port: 3306,
                    socket: "/tmp/vaelen-mysql.sock",
                    datadir: "\(NSHomeDirectory())/Library/Application Support/Vaelen/services/mysql/data",
                    executablePath: "/fixture/mysqld",
                    uptime: mysqlState == .running ? max(0, Int(Date().timeIntervalSince(Self.fixtureMailDate(10, 8, 12)))) : nil
                )
                let mailpitInstalled = mode == "all-installed" || isPopoverSiteFixture
                let mailpit = MailpitStatus(
                    state: mailpitInstalled && model.settingsFixturePopover ? .running : mailpitInstalled ? .installed : .notInstalled,
                    health: mailpitInstalled && model.settingsFixturePopover ? "healthy" : mailpitInstalled ? "stopped" : "not-installed",
                    installedVersion: mailpitInstalled ? (isPopoverSiteFixture ? "1.21" : MailpitModule.defaultVersion) : nil,
                    pid: mailpitInstalled && model.settingsFixturePopover ? 4242 : nil,
                    smtpPort: 1025,
                    httpPort: 8025,
                    database: "/fixture/mailpit.db",
                    uiEndpoint: "http://127.0.0.1:8025",
                    executablePath: "/fixture/mailpit"
                )
                let meilisearchInstalled = mode == "all-installed"
                model.meilisearchStatus = MeilisearchStatus(
                    state: meilisearchInstalled ? .installed : .notInstalled,
                    health: meilisearchInstalled ? "stopped" : "not-installed",
                    installedVersion: meilisearchInstalled ? MeilisearchModule.defaultVersion : nil,
                    pid: nil,
                    port: VaelenNetworkPorts.meilisearchHTTP,
                    endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)",
                    dataDirectory: "/fixture/meilisearch/data",
                    executablePath: "/fixture/meilisearch"
                )
                let mariaDBInstalled = mode == "all-installed"
                model.mariaDBStatus = MariaDBStatus(state: mariaDBInstalled ? .installed : .notInstalled, health: mariaDBInstalled ? "stopped" : "not-installed", installedVersion: mariaDBInstalled ? MariaDBModule.defaultVersion : nil, pid: nil, port: VaelenNetworkPorts.mariaDB, endpoint: "127.0.0.1:\(VaelenNetworkPorts.mariaDB)", dataDirectory: "/fixture/mariadb/data", logPath: "/fixture/mariadb.log", executablePath: "/fixture/mariadbd")
                let minioInstalled = mode == "all-installed"
                model.minioStatus = MinIOStatus(state: minioInstalled ? .installed : .notInstalled, health: minioInstalled ? "stopped" : "not-installed", installedVersion: minioInstalled ? MinIOModule.defaultVersion : nil, pid: nil, s3Port: VaelenNetworkPorts.minioS3, consolePort: VaelenNetworkPorts.minioConsole, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.minioS3)", consoleURL: "http://127.0.0.1:\(VaelenNetworkPorts.minioConsole)", dataDirectory: "/fixture/minio/data", logPath: "/fixture/minio.log", executablePath: "/fixture/minio", accessKey: minioInstalled ? "vaelen" : nil, secretKey: minioInstalled ? "fixture-minio-secret" : nil)
                let typesenseInstalled = mode == "all-installed"
                model.typesenseStatus = TypesenseStatus(state: typesenseInstalled ? .installed : .notInstalled, health: typesenseInstalled ? "stopped" : "not-installed", installedVersion: typesenseInstalled ? TypesenseModule.defaultVersion : nil, pid: nil, port: VaelenNetworkPorts.typesenseHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.typesenseHTTP)", dataDirectory: "/fixture/typesense/data", executablePath: "/fixture/typesense/typesense-server", apiKey: "fixture-typesense-api-key")
                let mongoDBInstalled = mode == "all-installed"
                model.mongoDBStatus = MongoDBStatus(state: mongoDBInstalled ? .installed : .notInstalled, health: mongoDBInstalled ? "stopped" : "not-installed", installedVersion: mongoDBInstalled ? MongoDBModule.defaultVersion : nil, pid: nil, port: VaelenNetworkPorts.mongoDB, endpoint: "mongodb://127.0.0.1:\(VaelenNetworkPorts.mongoDB)", dataDirectory: "/fixture/mongodb/data", executablePath: "/fixture/mongodb/mongod")
                let status = CoreStatusResponse(core: CoreRuntime(version: mode == "php-settings" ? "0.9.0" : "0.0.14-fixture", pid: 1).status, protocolVersion: 1, serviceIntents: [])
                let fixtureDNS = model.settingsFixturePopover ? DNSStatus(state: .installed, ownership: .vaelen, resolverContent: "nameserver 127.0.0.1 port 53", port: 53, pid: 4243, responderState: .ownedRunning, health: "healthy") : nil
                let fixtureRouting = RouterStatus(provider: "Caddy", providerVersion: "2.10", state: model.settingsFixturePopover ? .running : .stopped, health: model.settingsFixturePopover ? .healthy : .unknown, routeCount: model.settingsFixturePopover ? 1 : 0)
                model.state = .running(status, [], nil, fixtureRouting, fixtureDNS, nil, nil, mysql, mailpit)
                model.caddyInstalledVersions = [CaddyModule.defaultVersion]
                model.caddyPackagesLoaded = true
                model.valkeyPackageInstalled = true
                if mode == "project-sharing" {
                    model.cloudflareTunnelStatus = CloudflareTunnelStatus(state: .running, projectPath: "/fixture/projects/storefront", originURL: "http://127.0.0.1:8901", publicURL: "https://fixture.trycloudflare.com", allowedEmails: [], pid: 4242, logPath: "/fixture/tunnel.log", startedAt: Date().addingTimeInterval(-14 * 60))
                }
                if mode == "php-settings" || mode == "services-attention" || mode == "node-settings-selected" || (mode == "project-sharing" && model.settingsFixturePopover) {
                    let home = FileManager.default.homeDirectoryForCurrentUser.path
                    func fixtureProject(_ name: String, _ path: String, _ registration: String, _ framework: String) -> ProjectWire {
                        ProjectWire(id: UUID(), name: name, path: path, registration: registration, availability: "available", detectedFramework: framework)
                    }
                    let codeNames = ["Atlas", "Shopfront", "Pulse", "Blog", "Docs", "Api", "Lab", "Wiki", "Crm", "Book", "Dash", "Store"]
                    var fixtureProjects: [ProjectWire] = codeNames.enumerated().map { index, name in
                        fixtureProject(name, "\(home)/Code/\(name.lowercased())", "discovered", index == 2 ? "Go" : "Laravel 12")
                    }
                    fixtureProjects += ["Notes", "Cms", "Forum", "Gallery"].enumerated().map { index, name in
                        fixtureProject(name, "\(home)/Clients/\(name.lowercased())", "discovered", index == 0 ? "Statamic" : "Laravel 12")
                    }
                    let linkedLedger = fixtureProject("Ledger", "\(home)/Work/ledger", "linked", "Laravel Rust")
                    let linkedNotes = fixtureProject("Notes", "\(home)/Sites/notes", "linked", "Statamic")
                    fixtureProjects += [linkedLedger, linkedNotes]
                    model.parkedFolders = [ParkedPathWire(id: UUID(), path: "\(home)/Code", availability: "available"), ParkedPathWire(id: UUID(), path: "\(home)/Clients", availability: "available")]
                    model.linkedProjects = [linkedLedger, linkedNotes]
                    let openedBase = Date().timeIntervalSinceReferenceDate
                    for (index, project) in fixtureProjects.enumerated() {
                        model.siteLastOpened[project.path] = openedBase - Double(index) * 3600
                    }
                    let fixtureTrustDetails = ProcessInfo.processInfo.environment["VAELEN_SETTINGS_TRUST"] == "details"
                    let fixtureTLS = TLSStatus(state: .trusted, caFingerprint: "4F9A0123456789ABCDEF0123456789ABCDEF0123456789ABCDEFC1D2E3F4C107", caCertificatePath: "/fixture/ca.pem", trustObserved: true, ownership: .owned, trustProvenance: fixtureTrustDetails ? .none : .confirmedByVaelen, trustedAt: Calendar(identifier: .gregorian).date(from: DateComponents(year: Calendar.current.component(.year, from: Date()), month: 11, day: 2, hour: 12)))
                    let fixturePorts = StandardPortsStatus(state: .healthy, forwardingActive: true)
                    let fixtureDNSRunning = DNSStatus(state: .installed, ownership: .vaelen, resolverContent: "nameserver 127.0.0.1 port 53", port: 53, pid: 4243, responderState: .ownedRunning, health: "healthy")
                    model.state = .running(status, fixtureProjects, nil, fixtureRouting, fixtureDNSRunning, fixtureTLS, fixturePorts, mysql, mailpit)
                    let fixtureMySQL = MySQLStatus(state: .running, health: "healthy", installedVersion: "8.4.3", selectedVersion: "8.4.3", pid: 4242, port: 3306, socket: "\(home)/Library/Application Support/Vaelen/mysql/mysql.sock", datadir: "\(home)/Library/Application Support/Vaelen/mysql", executablePath: "/fixture/mysqld")
                    let fixtureRoutingRunning = RouterStatus(provider: "Caddy", providerVersion: "2.10", state: .running, health: .healthy, routeCount: fixtureProjects.count)
                    let runningMailpit = MailpitStatus(state: .running, health: "healthy", installedVersion: "1.21", pid: 4242, smtpPort: 1025, httpPort: 8025, database: "/fixture/mailpit.db", uiEndpoint: "http://127.0.0.1:8025", executablePath: "/fixture/mailpit")
                    if case .running(let fixtureStatus, let projects, let php, _, let dns, let tls, let ports, _, _) = model.state {
                        model.state = .running(fixtureStatus, projects, php, fixtureRoutingRunning, dns, tls, ports, fixtureMySQL, runningMailpit)
                    }
                    if mode == "services-attention", case .running(let fixtureStatus, let projects, let php, let routing, let dns, let tls, let ports, _, let mailpitNow) = model.state {
                        let conflictMySQL = MySQLStatus(state: .conflict, health: "port-in-use", installedVersion: "8.4.3", selectedVersion: "8.4.3", pid: 4242, port: 3306, socket: "\(home)/Library/Application Support/Vaelen/mysql/mysql.sock", datadir: "\(home)/Library/Application Support/Vaelen/mysql", executablePath: "/fixture/mysqld")
                        model.state = .running(fixtureStatus, projects, php, routing, dns, tls, ports, conflictMySQL, mailpitNow)
                    }
                    model.meilisearchStatus = MeilisearchStatus(state: .installed, health: "stopped", installedVersion: "1.12", pid: nil, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch")
                    model.popoverServiceInstanceInventory = ServiceInstanceInventoryResult(entries: [
                        ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("fixture-pg"), packageIdentifier: "postgresql-17.2", endpoint: .postgresql(port: 5432), dataDirectory: "\(home)/Library/Application Support/Vaelen/postgresql/pg/data"), owners: [.project(projectID: ProjectID(rawValue: linkedLedger.id ?? UUID()), alias: try! ProjectBindingAlias("database"), version: "postgresql-17.2")], assessedHealth: "healthy", eligibleForProjectBinding: true),
                        ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("fixture-cache"), packageIdentifier: "valkey-8.0", endpoint: .valkey(port: 6379), dataDirectory: "\(home)/Library/Application Support/Vaelen/valkey/fixture-cache/data"), owners: [.project(projectID: ProjectID(rawValue: fixtureProjects[2].id ?? UUID()), alias: try! ProjectBindingAlias("cache"), version: "valkey-8.0"), .project(projectID: ProjectID(rawValue: fixtureProjects[0].id ?? UUID()), alias: try! ProjectBindingAlias("cache"), version: "valkey-8.0")], assessedHealth: "healthy", eligibleForProjectBinding: true)
                    ])
                    func fixtureReport(for project: ProjectWire) -> ProjectEnvironmentReport {
                        let domain = Project(id: ProjectID(rawValue: project.id ?? UUID()), name: project.name, rootPath: CanonicalPath(url: URL(fileURLWithPath: project.path, isDirectory: true)), registrationKind: .discovered, availability: .available, detectedFramework: project.detectedFramework)
                        return ProjectEnvironmentReport(
                            identity: ProjectEnvironmentIdentity(project: domain),
                            desired: ProjectDesiredEnvironment(file: .valid, mysql: true, mailpit: true),
                            configured: ProjectConfiguredEnvironment(envFile: "\(project.path)/.env", envFilePresent: true, dbConnection: "mysql"),
                            observed: ProjectObservedEnvironment(
                                php: ProjectObservedPHP(installedVersions: ["8.4.14"], runningVersions: ["8.4.14"], resolvedVersion: "8.4.14", resolvedState: "running", defaultVersion: "8.4.14", overrideVersion: nil),
                                mysql: fixtureMySQL,
                                mailpit: nil,
                                route: ProjectObservedRoute(intentExists: false, routerState: .running, routerHealth: .healthy),
                                dns: fixtureDNSRunning,
                                tls: fixtureTLS,
                                standardPorts: fixturePorts
                            ),
                            derived: ProjectDerivedEnvironment(
                                framework: ProjectFrameworkInspection(framework: project.detectedFramework ?? "Laravel 12", confidence: .unknown, evidence: []),
                                phpResolution: "resolved",
                                dbEndpoint: ProjectEndpointObservation(configuredHost: nil, configuredPort: nil, expectedHost: nil, expectedPort: nil, matches: nil),
                                mailEndpoint: ProjectEndpointObservation(configuredHost: nil, configuredPort: nil, expectedHost: nil, expectedPort: nil, matches: nil),
                                mailAuthentication: ProjectMailAuthentication(requirement: .unknown),
                                routeDocumentRootMatches: nil,
                                configCache: ProjectConfigCacheObservation(state: "unknown", cachePath: "\(project.path)/bootstrap/cache/config.php")
                            ),
                            secret: ProjectSecretEnvironment(databasePassword: .unknown, mailPassword: .unknown),
                            diagnostics: []
                        )
                    }
                    model.projectReports = [fixtureReport(for: fixtureProjects[0]), fixtureReport(for: fixtureProjects[1])]
                    model.cloudflareTunnelStatus = CloudflareTunnelStatus(state: .running, projectPath: "\(home)/Code/atlas", originURL: "https://atlas.test", publicURL: "https://quiet-river-2841.trycloudflare.com", allowedEmails: [], pid: 4242, logPath: "/fixture/cloudflare-tunnel.log", startedAt: Date().addingTimeInterval(-14 * 60))
                    model.localProxies = [
                        LocalProxyWire(routeID: "fixture-proxy-vite", hostname: "vite.atlas.test", upstreamURL: "http://127.0.0.1:5173", caddyObservation: .observed, upstreamReachability: .reachable),
                        LocalProxyWire(routeID: "fixture-proxy-reverb", hostname: "reverb.test", upstreamURL: "http://127.0.0.1:8080", caddyObservation: .observed, upstreamReachability: .reachable),
                        LocalProxyWire(routeID: "fixture-proxy-docs", hostname: "docs.test", upstreamURL: "http://127.0.0.1:3000", caddyObservation: .observed, upstreamReachability: .unreachable),
                    ]
                    func fixtureNodePackage(_ version: String) -> NodePackageIdentity? {
                        let json = Data("{\"version\":\"\(version)\",\"platform\":\"darwin\",\"architecture\":\"arm64\",\"artifactSHA256\":\"fixture\",\"receiptVersion\":1}".utf8)
                        return try? JSONDecoder().decode(NodePackageIdentity.self, from: json)
                    }
                    let defaultNodePackage = fixtureNodePackage("22.11.0")
                    let secondaryNodePackage = fixtureNodePackage("20.18.1")
                    func fixtureNodeRelease(_ version: String, _ npmVersion: String) -> NodeRelease? {
                        let json = Data("{\"version\":\"\(version)\",\"architecture\":\"arm64\",\"sha256\":\"fixture\",\"npmVersion\":\"\(npmVersion)\",\"contentManifestSHA256\":\"fixture\"}".utf8)
                        return try? JSONDecoder().decode(NodeRelease.self, from: json)
                    }
                    let fixtureNodeReleases = [fixtureNodeRelease("22.11.0", "10.9.0"), fixtureNodeRelease("20.18.1", "6.14.18"), fixtureNodeRelease("23.3.0", "10.9.0")].compactMap { $0 }
                    let fixtureNodeSelections = fixtureProjects.prefix(8).enumerated().map { index, project in
                        ProjectNodeSelection(record: NodeProjectRecord(id: ProjectID(rawValue: project.id ?? UUID()), name: project.name, path: project.path, pin: try! NodeVersion(index < 6 ? "22.11.0" : "20.18.1")), runtimeAvailable: true, detail: nil)
                    }
                    model.nodeSnapshot = NodeCommandSnapshot(releases: fixtureNodeReleases, selections: fixtureNodeSelections, installedPackages: [defaultNodePackage, secondaryNodePackage].compactMap { $0 }, installedPackage: defaultNodePackage)
                }
                if mode.hasPrefix("node-settings-") || mode == "project-adoption" || mode == "project-sharing" {
                    let projectID = UUID(uuidString: "C0B8DF3A-310A-4F20-9FC5-F7F4B01CC407")!
                    let project = ProjectWire(id: projectID, name: "Storefront", path: "/fixture/projects/storefront", registration: "linked", availability: "available", detectedFramework: "Next.js")
                    let version = try! NodeVersion("24.22.1")
                    let pin = mode == "node-settings-selected" || isPopoverSiteFixture ? version : mode == "node-settings-unavailable" ? try! NodeVersion("26.12.1") : nil
                    let packageJSON = Data(#"{"version":"24.22.1","platform":"darwin","architecture":"arm64","artifactSHA256":"fixture","receiptVersion":1}"#.utf8)
                    let package = try? JSONDecoder().decode(NodePackageIdentity.self, from: packageJSON)
                    model.linkedProjects = [project]
                    if mode == "node-settings-selected" || mode == "project-adoption" || mode == "project-sharing" {
                        let projectDomain = Project(
                            id: ProjectID(rawValue: projectID),
                            name: project.name,
                            rootPath: CanonicalPath(url: URL(fileURLWithPath: project.path, isDirectory: true)),
                            registrationKind: .linked,
                            availability: .available,
                            detectedFramework: project.detectedFramework
                        )
                        let php = ProjectObservedPHP(
                            installedVersions: ["8.3.22", "8.4.24"],
                            runningVersions: [],
                            resolvedVersion: "8.3.22",
                            resolvedState: "not-running",
                            defaultVersion: "8.4.24",
                            overrideVersion: "8.3.22"
                        )
                        let sharingFixture = mode == "project-sharing"
                        let shareRoute = Route(hostname: "storefront.test", target: .staticFiles(documentRoot: project.path + "/public"), tls: .disabled)
                        let shareIntent = RouteIntent(route: shareRoute, projectID: projectID, projectPath: project.path)
                        let recentProjectID = UUID(uuidString: "F2F2B518-6CA8-4BF9-A2CA-1C3F53A7834A")!
                        let recentProject = ProjectWire(id: recentProjectID, name: "Shopfront", path: "/fixture/projects/shopfront", registration: "linked", availability: "available", detectedFramework: "Laravel 11")
                        let recentRoute = Route(hostname: "shopfront.test", target: .staticFiles(documentRoot: recentProject.path + "/public"), tls: .disabled)
                        let recentIntent = RouteIntent(route: recentRoute, projectID: recentProjectID, projectPath: recentProject.path)
                        let fixtureProjects = sharingFixture && model.settingsFixturePopover ? [project, recentProject] : [project]
                        let fixtureRoutes = sharingFixture && model.settingsFixturePopover ? [shareIntent, recentIntent] : [shareIntent]
                        if sharingFixture || model.settingsFixturePopover && mode == "project-adoption" {
                            model.configuredRoutes = fixtureRoutes
                            model.linkedProjects = fixtureProjects
                            model.state = .running(status, fixtureProjects, nil, RouterStatus(provider: "Caddy", providerVersion: "2.10", state: .running, health: .healthy, routeCount: fixtureRoutes.count), fixtureDNS, nil, nil, mysql, mailpit)
                        }
                        if sharingFixture && model.settingsFixturePopover {
                            model.cloudflareTunnelStatus = CloudflareTunnelStatus(
                                state: .running,
                                projectPath: project.path,
                                originURL: "http://\(shareRoute.hostname)",
                                publicURL: "https://fixture.trycloudflare.com",
                                allowedEmails: [],
                                pid: 4242,
                                logPath: "/fixture/cloudflare-tunnel.log"
                            )
                        }
                        let observed = ProjectObservedEnvironment(
                            php: php,
                            mysql: mysql,
                            mailpit: nil,
                            route: sharingFixture ? ProjectObservedRoute(intentExists: true, hostname: shareRoute.hostname, documentRoot: project.path + "/public", tls: .disabled, routerState: .running, routerHealth: .healthy, associationState: .durable, mutationAuthority: .allowed, runtimeRouteObserved: true, associatedRouteCount: 1) : ProjectObservedRoute(intentExists: false, routerState: .stopped, routerHealth: .unknown),
                            dns: sharingFixture ? DNSStatus(state: .installed, ownership: .vaelen, resolverContent: "nameserver 127.0.0.1 port 53", port: 53, pid: 4242, responderState: .ownedRunning, health: "healthy") : DNSStatus(state: .notInstalled, ownership: .none, health: "not-installed"),
                            tls: TLSStatus(state: .absent),
                            standardPorts: StandardPortsStatus(state: sharingFixture ? .healthy : .absent)
                        )
                        let derived = ProjectDerivedEnvironment(
                            framework: ProjectFrameworkInspection(framework: "Next.js", confidence: .unknown, evidence: []),
                            phpResolution: "resolved",
                            dbEndpoint: ProjectEndpointObservation(configuredHost: nil, configuredPort: nil, expectedHost: nil, expectedPort: nil, matches: nil),
                            mailEndpoint: ProjectEndpointObservation(configuredHost: nil, configuredPort: nil, expectedHost: nil, expectedPort: nil, matches: nil),
                            mailAuthentication: ProjectMailAuthentication(requirement: .unknown),
                            routeDocumentRootMatches: nil,
                            configCache: ProjectConfigCacheObservation(state: "unknown", cachePath: "/fixture/projects/storefront/bootstrap/cache/config.php")
                        )
                        model.projectReports = [ProjectEnvironmentReport(
                            identity: ProjectEnvironmentIdentity(project: projectDomain),
                            desired: ProjectDesiredEnvironment(file: mode == "project-adoption" ? .absent : .valid, mysql: false),
                            configured: ProjectConfiguredEnvironment(envFile: "/fixture/projects/storefront/.env", envFilePresent: true, dbConnection: "sqlite"),
                            observed: observed,
                            derived: derived,
                            secret: ProjectSecretEnvironment(databasePassword: .unknown, mailPassword: .unknown),
                            diagnostics: []
                        )]
                        if isPopoverSiteFixture {
                            model.projectDevProcesses[project.path] = Dictionary(uniqueKeysWithValues: [ProjectDevProcessCommand.vite, .queueWorker].map { command in
                                (command, ProjectDevProcessSnapshot(projectName: project.name, projectPath: project.path, command: command, commandLine: command.commandLine, workingDirectory: project.path, state: .running, processIdentifier: command == .vite ? 4244 : 4245, output: "", outputComplete: true))
                            })
                        }
                        if mode == "project-adoption", let report = model.projectReports.first {
                            let preview = ProjectAdoptionPreview(
                                identity: report.identity,
                                manifestState: .absent,
                                manifestVersion: nil,
                                php: ProjectAdoptionRequirement(state: .readyForReview, sources: [.init(source: "composer.json require.php", rawValue: "^8.3")], exactSelectorCandidate: "8.3"),
                                node: ProjectAdoptionRequirement(state: .needsChoice, sources: [.init(source: "package.json engines.node", rawValue: ">=20")]),
                                routes: [
                                    ProjectAdoptionRoute(id: RouteID(), hostname: "storefront.test", targetKind: .fastCGI, documentRoot: "public", tls: .local, liveObserved: true)
                                ],
                                liveRoutesAvailable: true,
                                liveRoutesUnavailableReason: nil,
                                database: ProjectAdoptionEndpoint(connection: "sqlite", host: nil, port: nil, secretAvailability: .missing),
                                mail: ProjectAdoptionEndpoint(connection: "smtp", host: "127.0.0.1", port: "1025", secretAvailability: .missing),
                                cache: ProjectAdoptionEndpoint(connection: "redis", host: "127.0.0.1", port: "6379", secretAvailability: .unknown),
                                herdYMLPresent: false,
                                unresolvedDecisions: ["Choose a PHP selector from discovered constraints.", "Choose a Node selector from discovered constraints.", "No route is associated; choose a reviewed route or explicitly create one."],
                                safetyBoundary: "Creates vaelen.yml and exact service claims only. No .env writes, route ownership changes, service lifecycle actions, or credential import.",
                                discoveryIssues: []
                            )
                            model.projectAdoptionReviews[project.path] = ProjectAdoptionReview(
                                preview: ProjectAdoptionPreviewResult(confirmation: UUID(), preview: preview),
                                inventory: ServiceInstanceInventoryResult(entries: [
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("fixture-pg"), packageIdentifier: "postgresql-18.6", endpoint: .postgresql(port: 15432), dataDirectory: "/fixture/vaelen/postgresql/fixture-pg/data"), owners: [], eligibleForProjectBinding: true),
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("fixture-cache"), packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: 16379), dataDirectory: "/fixture/vaelen/valkey/fixture-cache/data"), owners: [], eligibleForProjectBinding: true),
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .mysql, name: try! ProjectInstanceName("default"), packageIdentifier: "mysql-8.4.11", endpoint: .mysql(port: 13306), dataDirectory: "/fixture/vaelen/mysql/default/data"), owners: [], eligibleForProjectBinding: true),
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .mailpit, name: try! ProjectInstanceName("default"), packageIdentifier: "mailpit-1.31.1", endpoint: .mailpit(smtpPort: 11025, httpPort: 18025), dataDirectory: "/fixture/vaelen/mailpit/default"), owners: [], eligibleForProjectBinding: true),
                                    ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .redis, name: try! ProjectInstanceName("fixture-redis"), packageIdentifier: "redis-7.4", endpoint: .redis(port: 16380), dataDirectory: "/fixture/vaelen/redis/fixture-redis/data"), owners: [], eligibleForProjectBinding: false)
                                ]),
                                instanceHealth: ["postgresql:fixture-pg": "running · healthy", "valkey:fixture-cache": "stopped · stopped"]
                            )
                        }
                    }
                    let record = NodeProjectRecord(id: ProjectID(rawValue: projectID), name: project.name, path: project.path, pin: pin)
                    if mode != "node-settings-selected" {
                    model.nodeSnapshot = NodeCommandSnapshot(
                        releases: NodeRelease.reviewed,
                        selections: [ProjectNodeSelection(record: record, runtimeAvailable: mode != "node-settings-unavailable", detail: mode == "node-settings-unavailable" ? "The pinned Node package is missing." : nil)],
                        installedPackages: package.map { [$0] } ?? [],
                        installedPackage: package
                    )
                    }
                }
                if (mode == "project-sharing" || model.settingsFixturePopoverAttention), model.settingsFixturePopover {
                    func popProject(_ id: String, _ name: String, _ framework: String) -> ProjectWire {
                        ProjectWire(id: UUID(uuidString: id), name: name, path: "\(NSHomeDirectory())/Code/\(name.lowercased())", registration: "linked", availability: "available", detectedFramework: framework)
                    }
                    let atlas = popProject("AA111111-1111-4111-8111-111111111111", "Atlas", "Laravel 12")
                    let ledger = popProject("AA222222-2222-4222-8222-222222222222", "Ledger", "Laravel Rust")
                    let shopfront = popProject("AA333333-3333-4333-8333-333333333333", "Shopfront", "Laravel 11")
                    let pulse = popProject("AA444444-4444-4444-8444-444444444444", "Pulse", "Laravel Go")
                    let notes = popProject("AA555555-5555-4555-8555-555555555555", "Notes", "Statamic")
                    let popProjects = [atlas, ledger, shopfront, pulse, notes]
                    func popRouteIntent(_ project: ProjectWire) -> RouteIntent {
                        RouteIntent(route: Route(hostname: "\(project.name.lowercased()).test", target: .staticFiles(documentRoot: project.path + "/public"), tls: .disabled), projectID: project.id!, projectPath: project.path)
                    }
                    func popReport(_ project: ProjectWire, running: Bool, dbConnection: String?, phpVersion: String?, fileState: ProjectEnvironmentFileState = .valid, mailpit: Bool = false, bindings: [(String, ProjectServiceKind, String, String)] = []) -> ProjectEnvironmentReport {
                        let domain = Project(id: ProjectID(rawValue: project.id!), name: project.name, rootPath: CanonicalPath(url: URL(fileURLWithPath: project.path, isDirectory: true)), registrationKind: .linked, availability: .available, detectedFramework: project.detectedFramework)
                        let observed = ProjectObservedEnvironment(
                            php: ProjectObservedPHP(installedVersions: ["8.3.22", "8.4.14"], runningVersions: running && phpVersion != nil ? ["8.4.14"] : [], resolvedVersion: phpVersion, resolvedState: running ? "running" : "not-running", defaultVersion: "8.4.14", overrideVersion: nil),
                            mysql: mysql,
                            mailpit: nil,
                            route: ProjectObservedRoute(intentExists: true, hostname: "\(project.name.lowercased()).test", documentRoot: project.path + "/public", tls: .disabled, routerState: running ? .running : .stopped, routerHealth: running ? .healthy : .unknown, associationState: .durable, mutationAuthority: .allowed, runtimeRouteObserved: running, associatedRouteCount: 1),
                            dns: DNSStatus(state: .installed, ownership: .vaelen, resolverContent: "nameserver 127.0.0.1 port 53", port: 53, pid: 4242, responderState: .ownedRunning, health: "healthy"),
                            tls: TLSStatus(state: .absent),
                            standardPorts: StandardPortsStatus(state: .healthy)
                        )
                        let derived = ProjectDerivedEnvironment(
                            framework: ProjectFrameworkInspection(framework: project.detectedFramework ?? "Project", confidence: .unknown, evidence: []),
                            phpResolution: "resolved",
                            dbEndpoint: ProjectEndpointObservation(configuredHost: nil, configuredPort: nil, expectedHost: nil, expectedPort: nil, matches: nil),
                            mailEndpoint: ProjectEndpointObservation(configuredHost: nil, configuredPort: nil, expectedHost: nil, expectedPort: nil, matches: nil),
                            mailAuthentication: ProjectMailAuthentication(requirement: .unknown),
                            routeDocumentRootMatches: nil,
                            configCache: ProjectConfigCacheObservation(state: "unknown", cachePath: "\(project.path)/bootstrap/cache/config.php")
                        )
                        let bindingValues = bindings.map { alias, kind, instance, version in
                            try! ProjectServiceBinding(alias: try! ProjectBindingAlias(alias), kind: kind, instance: try! ProjectInstanceName(instance), version: version)
                        }
                        let observations = zip(bindingValues, bindings).map { binding, spec in
                            ProjectServiceBindingObservation(binding: binding, packageIdentifier: spec.3, endpoint: ["host": "127.0.0.1", "port": spec.1 == .mysql ? "3306" : spec.1 == .postgresql ? "5432" : "6379"], dataDirectory: "/fixture/vaelen/\(spec.1.rawValue)/\(spec.2)/data", health: "healthy", claimed: true)
                        }
                        let spec = try? ProjectEnvironmentSpec(version: 2, php: phpVersion.flatMap { try? PHPRequirement(value: $0) }, web: try? ProjectWebRequirement(host: "\(project.name.lowercased()).test", documentRoot: "public", secure: true, createRoute: false), services: bindingValues)
                        let configuredPort: String? = switch dbConnection?.lowercased() {
                        case "mysql", "mariadb": "3306"
                        case "pgsql", "postgres", "postgresql": "5432"
                        default: nil
                        }
                        let configuredUser: String? = switch dbConnection?.lowercased() {
                        case "mysql", "mariadb": "root"
                        case "pgsql", "postgres", "postgresql": "postgres"
                        default: nil
                        }
                        return ProjectEnvironmentReport(
                            identity: ProjectEnvironmentIdentity(project: domain),
                            desired: ProjectDesiredEnvironment(file: fileState, mysql: bindings.contains { $0.1 == .mysql } || dbConnection?.lowercased() == "mysql", mailpit: mailpit),
                            configured: ProjectConfiguredEnvironment(envFile: "\(project.path)/.env", envFilePresent: true, dbConnection: dbConnection, dbHost: configuredPort.map { _ in "127.0.0.1" }, dbPort: configuredPort, database: configuredPort.map { _ in project.name.lowercased() }, dbUsername: configuredUser),
                            observed: observed,
                            derived: derived,
                            secret: ProjectSecretEnvironment(databasePassword: .unknown, mailPassword: .unknown),
                            diagnostics: [],
                            projectSpec: spec,
                            serviceBindings: observations.isEmpty ? nil : observations
                        )
                    }
                    model.projectReports = [
                        popReport(atlas, running: true, dbConnection: "MySQL", phpVersion: "8.4", mailpit: true, bindings: [("primary", .mysql, "vaelen-mysql-main", "mysql-8.4.3"), ("cache", .valkey, "vaelen-valkey-cache", "valkey-8.0")]),
                        popReport(ledger, running: true, dbConnection: "pgsql", phpVersion: nil, fileState: .absent, bindings: [("primary", .postgresql, "vaelen-postgres-main", "postgresql-17.2")]),
                        popReport(shopfront, running: true, dbConnection: "mysql", phpVersion: "8.3", mailpit: true, bindings: [("primary", .mysql, "vaelen-mysql-main", "mysql-8.4.3")]),
                        popReport(pulse, running: false, dbConnection: nil, phpVersion: nil, bindings: [("primary", .valkey, "vaelen-valkey-cache", "valkey-8.0")]),
                        popReport(notes, running: false, dbConnection: nil, phpVersion: "8.4"),
                    ]
                    for project in [atlas, shopfront, ledger] {
                        if let report = model.projectReports.first(where: { $0.identity.path == project.path }) {
                            model.projectLifecycleStates[project.path] = AppModel.ProjectLifecycleState(plan: ProjectReconciliationPlan(identity: report.identity, desired: report.desired, observedAt: Date(), operations: [], state: .satisfied))
                        }
                    }
                    model.projectSiteErrors[pulse.path] = Self.fixtureSiteError(for: pulse)
                    let ledgerPreview = ProjectAdoptionPreview(
                        identity: model.projectReports.first { $0.identity.path == ledger.path }!.identity,
                        manifestState: .absent,
                        manifestVersion: nil,
                        php: ProjectAdoptionRequirement(state: .notDetected, sources: []),
                        node: ProjectAdoptionRequirement(state: .notDetected, sources: []),
                        routes: [
                            ProjectAdoptionRoute(id: RouteID(), hostname: "ledger.test", targetKind: .fastCGI, documentRoot: "public", tls: .local, liveObserved: true),
                            ProjectAdoptionRoute(id: RouteID(), hostname: "ledger.test", targetKind: .http, documentRoot: "public", tls: .disabled, liveObserved: true)
                        ],
                        liveRoutesAvailable: true,
                        liveRoutesUnavailableReason: nil,
                        database: ProjectAdoptionEndpoint(connection: "pgsql", host: "127.0.0.1", port: "5432", secretAvailability: .missing),
                        mail: ProjectAdoptionEndpoint(connection: "smtp", host: "127.0.0.1", port: "1025", secretAvailability: .missing),
                        cache: ProjectAdoptionEndpoint(connection: "redis", host: "127.0.0.1", port: "6379", secretAvailability: .unknown),
                        herdYMLPresent: false,
                        unresolvedDecisions: [],
                        safetyBoundary: "Creates vaelen.yml and exact service claims only. No .env writes, route ownership changes, service lifecycle actions, or credential import.",
                        discoveryIssues: []
                    )
                    model.projectAdoptionReviews[ledger.path] = ProjectAdoptionReview(
                        preview: ProjectAdoptionPreviewResult(confirmation: UUID(), preview: ledgerPreview),
                        inventory: ServiceInstanceInventoryResult(entries: [
                            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .mysql, name: try! ProjectInstanceName("vaelen-mysql-main"), packageIdentifier: "mysql-8.4.3", endpoint: .mysql(port: 3306), dataDirectory: "/fixture/vaelen/mysql/vaelen-mysql-main/data"), owners: [], assessedHealth: "healthy", eligibleForProjectBinding: true),
                            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("vaelen-postgres-main"), packageIdentifier: "postgresql-17.2", endpoint: .postgresql(port: 5432), dataDirectory: "/fixture/vaelen/postgresql/vaelen-postgres-main/data"), owners: [], assessedHealth: "healthy", eligibleForProjectBinding: true),
                            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("vaelen-valkey-cache"), packageIdentifier: "valkey-8.0", endpoint: .valkey(port: 6379), dataDirectory: "/fixture/vaelen/valkey/vaelen-valkey-cache/data"), owners: [], assessedHealth: "healthy", eligibleForProjectBinding: true)
                        ]),
                        instanceHealth: ["mysql:vaelen-mysql-main": "healthy", "postgresql:vaelen-postgres-main": "healthy", "valkey:vaelen-valkey-cache": "healthy"]
                    )
                    model.managedLogViewer = ManagedLogViewerModel(client: FixtureManagedLogsClient(projects: popProjects))
                    model.managedLogViewer.initiallyExpandedFirstEvent = true
                    model.managedLogViewer.fixturePreselectProjectPath = popProjects.first { $0.name == "Atlas" }?.path
                    model.configuredRoutes = popProjects.map(popRouteIntent)
                    model.linkedProjects = popProjects
                    model.state = .running(status, popProjects, nil, RouterStatus(provider: "Caddy", providerVersion: "2.10", state: .running, health: .healthy, routeCount: 3), fixtureDNS, nil, nil, mysql, mailpit)
                    model.projectDevProcesses[atlas.path] = [
                        ProjectDevProcessCommand.vite: ProjectDevProcessSnapshot(projectName: atlas.name, projectPath: atlas.path, command: .vite, commandLine: ProjectDevProcessCommand.vite.commandLine, workingDirectory: atlas.path, state: .running, processIdentifier: 4244, output: "VITE v6.0.7  ready in 412 ms\n  ➜  Local:   https://atlas.test:5173/\n  ➜  Network: use --host to expose", outputComplete: true),
                        ProjectDevProcessCommand.queueWorker: ProjectDevProcessSnapshot(projectName: atlas.name, projectPath: atlas.path, command: .queueWorker, commandLine: ProjectDevProcessCommand.queueWorker.commandLine, workingDirectory: atlas.path, state: .stopped, processIdentifier: nil, output: "", outputComplete: true)
                    ]
                    let popNodePackage = try? JSONDecoder().decode(NodePackageIdentity.self, from: Data(#"{"version":"22.11.0","platform":"darwin","architecture":"arm64","artifactSHA256":"fixture","receiptVersion":1}"#.utf8))
                    model.nodeSnapshot = NodeCommandSnapshot(
                        releases: NodeRelease.reviewed,
                        selections: [
                            ProjectNodeSelection(record: NodeProjectRecord(id: ProjectID(rawValue: atlas.id!), name: atlas.name, path: atlas.path, pin: try! NodeVersion("22.11.0")), runtimeAvailable: true, detail: nil),
                            ProjectNodeSelection(record: NodeProjectRecord(id: ProjectID(rawValue: shopfront.id!), name: shopfront.name, path: shopfront.path, pin: try! NodeVersion("20.19.0")), runtimeAvailable: true, detail: nil),
                            ProjectNodeSelection(record: NodeProjectRecord(id: ProjectID(rawValue: ledger.id!), name: ledger.name, path: ledger.path, pin: try! NodeVersion("22.11.0")), runtimeAvailable: true, detail: nil),
                            ProjectNodeSelection(record: NodeProjectRecord(id: ProjectID(rawValue: pulse.id!), name: pulse.name, path: pulse.path, pin: try! NodeVersion("22.11.0")), runtimeAvailable: true, detail: nil)
                        ],
                        installedPackages: popNodePackage.map { [$0] } ?? [],
                        installedPackage: popNodePackage
                    )
                    let popBase = Date().timeIntervalSinceReferenceDate
                    for (index, project) in popProjects.enumerated() {
                        model.siteLastOpened[project.path] = popBase - Double(index) * 3600
                    }
                }
                if mode == "service-backup" {
                    model.serviceDataBackupInventory = Self.serviceDataBackupFixtureInventory()
                }
                if isPopoverSiteFixture {
                    model.popoverServiceInstanceInventory = ServiceInstanceInventoryResult(entries: [
                        ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("default"), packageIdentifier: "17.2", endpoint: .postgresql(port: 5432), dataDirectory: "/fixture/vaelen/postgresql/pg/data"), owners: [], assessedHealth: "healthy", eligibleForProjectBinding: true),
                        ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("default"), packageIdentifier: "8.0", endpoint: .valkey(port: 6379), dataDirectory: "/fixture/vaelen/valkey/default/data"), owners: [], assessedHealth: (mode == "project-sharing" || model.settingsFixturePopoverAttention) ? "healthy" : "stopped", eligibleForProjectBinding: true)
                    ])
                    let meilisearchRunning = mode == "project-adoption" && !model.settingsFixturePopoverAttention
                    model.meilisearchStatus = MeilisearchStatus(state: meilisearchRunning ? .running : .installed, health: meilisearchRunning ? "healthy" : "stopped", installedVersion: (mode == "project-sharing" || model.settingsFixturePopoverAttention) ? "1.12" : MeilisearchModule.defaultVersion, pid: meilisearchRunning ? 4242 : nil, port: VaelenNetworkPorts.meilisearchHTTP, endpoint: "http://127.0.0.1:\(VaelenNetworkPorts.meilisearchHTTP)", dataDirectory: "/fixture/meilisearch/data", executablePath: "/fixture/meilisearch")
                    model.serviceReadiness = model.settingsFixturePopoverAttention ? .attention : .ready
                    if model.settingsFixturePopoverAttention {
                        model.serviceError = "MySQL didn’t start. Port 3306 is used by another MySQL (Homebrew). Stop it, or run Vaelen’s MySQL on 3307."
                    }
                }
                let phpUpdateFixture = mode.hasPrefix("php-update")
                let phpUpdateSuccess = mode == "php-update-success"
                let phpProjectOverrideFixture = mode == "node-settings-selected"
                let phpReleaseFixture = mode.hasPrefix("php-release")
                let phpUpdateReview = mode == "php-update-review" || phpReleaseFixture
                let phpPackageUpdateFixture = phpUpdateFixture || mode == "php-release-coexist"
                let phpFixtureSourceVersion = mode == "php-settings" ? "8.4.14" : phpUpdateReview ? "8.4.24" : "8.4.23"
                let phpFixtureTargetVersion = mode == "php-release-coexist" ? "8.4.26" : phpUpdateReview ? "8.4.27" : "8.4.25"
                let phpSettingsFixture = mode.hasPrefix("php-settings") || phpUpdateFixture || phpReleaseFixture
                let popoverRuntimeFixture = mode == "project-sharing" && model.settingsFixturePopover
                let fixtureVersions = mode == "php-settings"
                    ? [PHPRuntimeVersion(version: "8.3.27", running: false, isDefault: false, usedByProjectCount: 2), PHPRuntimeVersion(version: "8.4.14", running: true, isDefault: true, updateAvailable: true, latestVersion: "8.4.15", usedByProjectCount: 9), PHPRuntimeVersion(version: "8.5.0", running: false, isDefault: false, usedByProjectCount: 1)]
                    : phpSettingsFixture
                    ? [PHPRuntimeVersion(version: "8.3.22", running: false, isDefault: false, usedByProjectCount: mode == "php-settings" ? 2 : 0), PHPRuntimeVersion(version: phpFixtureSourceVersion, running: true, isDefault: mode != "php-settings-no-default" && !phpUpdateSuccess, updateAvailable: phpPackageUpdateFixture && !phpUpdateSuccess ? true : nil, latestVersion: phpPackageUpdateFixture && !phpUpdateSuccess ? phpFixtureTargetVersion : nil, usedByProjectCount: mode == "php-settings" ? 9 : 0), PHPRuntimeVersion(version: "8.5.0", running: false, isDefault: false, usedByProjectCount: mode == "php-settings" ? 6 : 0)] + (phpUpdateFixture ? [PHPRuntimeVersion(version: "8.4.9", running: false), PHPRuntimeVersion(version: "8.3.29", running: false)] : []) + (phpUpdateSuccess ? [PHPRuntimeVersion(version: "8.4.25", running: false, isDefault: true)] : [])
                    : popoverRuntimeFixture
                        ? [PHPRuntimeVersion(version: "8.3.22", running: false, isDefault: false), PHPRuntimeVersion(version: "8.4.14", running: true, isDefault: true, updateAvailable: true, latestVersion: "8.4.15", usedByProjectCount: 9)]
                    : phpProjectOverrideFixture
                        ? [PHPRuntimeVersion(version: "8.3.22", running: false, isDefault: false), PHPRuntimeVersion(version: "8.4.24", running: false, isDefault: true)]
                        : [PHPRuntimeVersion(version: "8.4.23", running: false, isDefault: true)]
                model.phpCatalog = PHPRuntimeCatalog(
                    availableVersions: phpReleaseFixture ? (mode == "php-release-coexist" ? ["8.4.26"] : []) : phpUpdateFixture ? (phpUpdateSuccess ? ["8.5.1"] : [phpFixtureTargetVersion, "8.5.1"]) : mode == "partial" || mode == "installed" || mode == "install-failed" || mode == "remove-failed" ? ["8.5.0"] : mode == "php-settings" ? ["8.4.15", "8.2", "8.1"] : popoverRuntimeFixture ? ["8.4.15"] : [],
                    installedVersions: phpSettingsFixture || phpProjectOverrideFixture || popoverRuntimeFixture ? fixtureVersions : mode == "partial" || mode == "installed" || mode == "install-failed" || mode == "remove-failed" ? fixtureVersions : [],
                    defaultVersion: phpUpdateSuccess ? "8.4.25" : phpSettingsFixture && mode != "php-settings-no-default" ? phpFixtureSourceVersion : popoverRuntimeFixture ? "8.4.14" : phpProjectOverrideFixture ? "8.4.24" : mode == "partial" || mode == "installed" || mode == "install-failed" || mode == "remove-failed" ? "8.4.23" : nil,
                    runningVersions: phpSettingsFixture ? [phpFixtureSourceVersion] : [],
                    availableVersionsKnown: true,
                    catalogCheckedAt: phpUpdateFixture ? Date(timeIntervalSinceNow: -3_600) : nil,
                    catalogCheckError: mode == "php-update-check-failed" ? "The catalog could not be reached; showing the last verified versions." : nil
                )
                if phpReleaseFixture {
                    let payload = Data(#"{"version":"8.4.27","date":"21 Oct 2026","tags":["security"]}"#.utf8)
                    let release = try? PHPReleaseAdvisory.parse(payload, family: "8.4")
                    let source = PHPReleaseSourceStatus(family: "8.4", release: release, lastAttemptAt: Date(), lastSuccessfulAt: Date(), error: mode == "php-release-stale" ? "Official PHP release check failed." : nil)
                    let availableVersions = model.phpCatalog?.availableVersions ?? []
                    let reports = PHPUpdateReport.project(installed: fixtureVersions, available: availableVersions, sources: [source])
                    model.phpCatalog?.updateReports = reports
                }
                if mode == "php-settings" || popoverRuntimeFixture {
                    let payload = Data(#"{"version":"8.4.15","date":"20 Nov 2025","tags":["security"]}"#.utf8)
                    let release = try? PHPReleaseAdvisory.parse(payload, family: "8.4")
                    let source = PHPReleaseSourceStatus(family: "8.4", release: release, lastAttemptAt: Date(), lastSuccessfulAt: Date(), error: nil)
                    let availableVersions = model.phpCatalog?.availableVersions ?? []
                    let reports = PHPUpdateReport.project(installed: fixtureVersions, available: availableVersions, sources: [source])
                    model.phpCatalog?.updateReports = reports
                }
                if mode == "php-update-progress" {
                    model.phpRequestInFlight = true
                    model.phpRequestTarget = "8.4.25"
                    model.phpOperation = PHPOperationState(kind: .update, targetVersion: "8.4.25", phase: .downloading, bytesTransferred: 760_000, totalBytes: 2_500_000, artifactName: "FPM", artifactIndex: 2, artifactCount: 2)
                }
                if mode == "php-update-unknown-total" {
                    model.phpRequestInFlight = true
                    model.phpRequestTarget = "8.4.25"
                    model.phpOperation = PHPOperationState(kind: .update, targetVersion: "8.4.25", phase: .downloading, bytesTransferred: 760_000, totalBytes: nil, artifactName: "FPM", artifactIndex: 2, artifactCount: 2)
                }
                if mode == "php-update-success" {
                    model.phpRequestInFlight = true
                    model.phpRequestTarget = "8.4.25"
                    model.phpOperation = PHPOperationState(kind: .update, targetVersion: "8.4.25", phase: .ready)
                }
                if mode == "php-update-checking" { model.phpCatalogCheckPending = true }
                if mode == "php-update-failed" { model.phpError = "Fixture update failed while verifying PHP 8.4.25. Your existing PHP 8.4.23 package and settings remain unchanged. Retry the update when the catalog or network is available." }
                if phpSettingsFixture || popoverRuntimeFixture {
                    let shared = mode == "php-settings" ? PHPSettingsValues(uploadLimitMB: 100, memoryLimitMB: 512, maxExecutionTimeSeconds: 60, maxInputVariables: 2_000, postLimitMB: 100) : PHPSettingsValues(uploadLimitMB: 64, memoryLimitMB: 256, maxExecutionTimeSeconds: 30, maxInputVariables: 2_000, postLimitMB: 65)
                    let overridden = PHPSettingsValues(uploadLimitMB: 128, memoryLimitMB: 512, maxExecutionTimeSeconds: 0, maxInputVariables: 4_000, postLimitMB: 129)
                    let fixtureHome = FileManager.default.homeDirectoryForCurrentUser.path
                    let configurationVersions = popoverRuntimeFixture ? [
                        PHPVersionConfiguration(version: "8.3.22", settings: shared, inheritsDefault: true, cliIniPath: "/fixture/php/8.3.22/cli.ini", fpmIniPath: "/fixture/php/8.3.22/fpm.ini", fpmConfigurationPath: "/fixture/php/8.3.22/php-fpm.conf", fpmRunning: false),
                        PHPVersionConfiguration(version: "8.4.14", settings: shared, inheritsDefault: true, cliIniPath: "/fixture/php/8.4.14/cli.ini", fpmIniPath: "/fixture/php/8.4.14/fpm.ini", fpmConfigurationPath: "/fixture/php/8.4.14/php-fpm.conf", fpmRunning: true)
                    ] : mode == "php-settings" ? [
                        PHPVersionConfiguration(version: "8.3.27", settings: shared, inheritsDefault: true, cliIniPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.3/cli.ini", fpmIniPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.3/fpm.ini", fpmConfigurationPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.3/php-fpm.conf", fpmRunning: false),
                        PHPVersionConfiguration(version: "8.4.14", settings: overridden, inheritsDefault: false, cliIniPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.4/cli.ini", fpmIniPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.4/fpm.ini", fpmConfigurationPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.4/php-fpm.conf", fpmRunning: true),
                        PHPVersionConfiguration(version: "8.5.0", settings: shared, inheritsDefault: true, cliIniPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.5/cli.ini", fpmIniPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.5/fpm.ini", fpmConfigurationPath: "\(fixtureHome)/Library/Application Support/Vaelen/php/8.5/php-fpm.conf", fpmRunning: false)
                    ] : [
                        PHPVersionConfiguration(version: "8.3.22", settings: shared, inheritsDefault: true, cliIniPath: "/fixture/php/8.3.22/cli.ini", fpmIniPath: "/fixture/php/8.3.22/fpm.ini", fpmConfigurationPath: "/fixture/php/8.3.22/php-fpm.conf", fpmRunning: false),
                        PHPVersionConfiguration(version: phpFixtureSourceVersion, settings: overridden, inheritsDefault: false, cliIniPath: "/fixture/php/\(phpFixtureSourceVersion)/cli.ini", fpmIniPath: "/fixture/php/\(phpFixtureSourceVersion)/fpm.ini", fpmConfigurationPath: "/fixture/php/\(phpFixtureSourceVersion)/php-fpm.conf", fpmRunning: true),
                        PHPVersionConfiguration(version: "8.5.0", settings: shared, inheritsDefault: true, cliIniPath: "/fixture/php/8.5.0/cli.ini", fpmIniPath: "/fixture/php/8.5.0/fpm.ini", fpmConfigurationPath: "/fixture/php/8.5.0/php-fpm.conf", fpmRunning: false)
                    ]
                    model.phpConfiguration = PHPConfigurationResult(defaultSettings: shared, versions: configurationVersions, directory: "/fixture/php")
                    model.phpConfigurationError = mode == "php-settings-error" ? "Fixture: configuration save failed." : nil
                    model.phpConfigurationSaving = mode == "php-settings-saving"
                } else { model.phpConfigurationReadPending = true }
            default:
                model.state = .unavailable
                model.coreLaunchError = "Fixture: unsupported Settings fixture \(mode)."
                return model
            }
            return model
    }

    static func fixtureSiteError(for project: ProjectWire) -> ProjectSiteError? {
        guard project.name == "Pulse" else { return nil }
        return ProjectSiteError(host: "pulse.test", timestamp: "09:38", message: "upstream prematurely closed connection — Go app exited on :8080 (exit 1)", source: "Caddy")
    }

    static func fixtureEnvironmentSnapshot(forPath path: String) -> ProjectEnvironmentFileSnapshot? {
        guard path.hasPrefix(NSHomeDirectory() + "/Code/") else { return nil }
        let leaf = URL(fileURLWithPath: path).lastPathComponent
        guard leaf == "atlas" || leaf == "shopfront" else { return nil }
        let name = leaf == "atlas" ? "Atlas" : "Shopfront"
        let contents = "APP_NAME=\(name)\nAPP_ENV=local\nAPP_DEBUG=true\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=\(leaf)\n# Local dev overrides\nMAIL_HOST=127.0.0.1\nMAIL_PORT=1025\n"
        let example = "APP_NAME=Laravel\nAPP_ENV=local\nAPP_DEBUG=true\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=laravel\nMAIL_HOST=smtp.mailtrap.io\nMAIL_PORT=2525\n"
        return ProjectEnvironmentFileSnapshot(projectName: name, projectPath: path, contents: contents, exampleContents: example, revision: "fixture-env-1")
    }

    static func fixtureDatabaseResult(for project: ProjectWire) -> ProjectDatabaseResult? {
        guard project.path.hasPrefix(NSHomeDirectory() + "/Code/") else { return nil }
        let leaf = URL(fileURLWithPath: project.path).lastPathComponent
        guard leaf == "atlas" || leaf == "shopfront" else { return nil }
        let snapshot = ProjectDatabaseSnapshot(
            projectName: project.name,
            projectPath: project.path,
            environment: ProjectDatabaseEnvironment(driver: .mysql, host: "127.0.0.1", port: 3306, database: leaf, username: "root", passwordConfigured: true, envFilePresent: true, revision: "fixture-db-1"),
            serviceInstanceName: "vaelen-mysql-main",
            serviceVersion: "8.4.3",
            serviceHealth: "healthy",
            availableDatabases: ["atlas", "shopfront", "atlas_test"]
        )
        return ProjectDatabaseResult(snapshot: snapshot, connectionURL: "mysql://root@127.0.0.1:3306/\(leaf)")
    }

    static func fixtureMailDate(_ day: Int, _ hour: Int, _ minute: Int) -> Date {
        var components = DateComponents()
        components.year = 2026
        components.month = 12
        components.day = day
        components.hour = hour
        components.minute = minute
        return Calendar(identifier: .gregorian).date(from: components) ?? Date()
    }

    static func fixtureMailMessages() -> [MailpitMessageSummary] {
        [
            MailpitMessageSummary(id: "fixture-order", isRead: false, from: MailpitAddress(name: "Atlas Orders", address: "orders@atlas.test"), to: [MailpitAddress(name: "", address: "you@atlas.test")], subject: "Order #1042 confirmed", created: fixtureMailDate(10, 9, 12), size: 946, attachmentCount: 1, snippet: "Hi, Good news - order #1042 is confirmed and being prepared."),
            MailpitMessageSummary(id: "fixture-pr", isRead: false, from: MailpitAddress(name: "GitHub", address: "notifications@github.com"), to: [MailpitAddress(name: "", address: "you@atlas.test")], subject: "[vaelen] PR #212 merged", created: fixtureMailDate(10, 8, 47), size: 612, attachmentCount: 0, snippet: "A pull request in baan/vaelen was merged."),
            MailpitMessageSummary(id: "fixture-receipt", isRead: true, from: MailpitAddress(name: "Stripe", address: "receipts@stripe.com"), to: [MailpitAddress(name: "", address: "you@atlas.test")], subject: "Your receipt from Example SaaS", created: fixtureMailDate(9, 16, 3), size: 1204, attachmentCount: 1, snippet: "Thanks for your payment of EUR 24.00."),
            MailpitMessageSummary(id: "fixture-news", isRead: true, from: MailpitAddress(name: "Laravel News", address: "newsletter@laravel-news.com"), to: [MailpitAddress(name: "", address: "you@atlas.test")], subject: "This week in Laravel", created: fixtureMailDate(9, 9, 30), size: 842, attachmentCount: 0, snippet: "Tailwind CSS v4, Eloquent in 2026, and the best hidden gems.")
        ]
    }

    static func fixtureMailMessageDetails() -> [String: MailpitMessageDetail] {
        var details: [String: MailpitMessageDetail] = [:]
        for summary in fixtureMailMessages() {
            let text: String
            var attachments: [MailpitAttachment] = []
            switch summary.id {
            case "fixture-order":
                text = "Hi,\n\nGood news - order #1042 is confirmed and being prepared.\n\nItems\n- Field Notes, 3-pack x 2\n- Brass ruler x 1\n\nTotal EUR 54.00. We will email tracking as soon as your parcel leaves the studio.\n\n- Atlas"
                attachments = [MailpitAttachment(partID: "2", fileName: "invoice-1042.pdf", contentType: "application/pdf", size: 48000)]
            case "fixture-pr":
                text = "A pull request in baan/vaelen was merged.\n\n#212 Workspace list groups by framework by bannes.\n\nView it in your browser to see the full diff."
            case "fixture-receipt":
                text = "Thanks for your payment of EUR 24.00.\n\nWe have charged your card ending in 4242. This email is your receipt; a PDF copy is attached.\n\n- Example SaaS"
                attachments = [MailpitAttachment(partID: "2", fileName: "receipt.pdf", contentType: "application/pdf", size: 62000)]
            default:
                text = "Tailwind CSS v4, Eloquent in 2026, and the best hidden gems from the framework core team - plus 14 videos and podcasts worth your coffee."
            }
            details[summary.id] = MailpitMessageDetail(id: summary.id, from: summary.from, to: summary.to, cc: [], subject: summary.subject, date: summary.created, text: text, html: "", attachments: attachments)
        }
        return details
    }

    func updateFixturePackages(mysql: MySQLStatus? = nil, mailpit: MailpitStatus? = nil, meilisearch: MeilisearchStatus? = nil, mariaDB: MariaDBStatus? = nil, minio: MinIOStatus? = nil, typesense: TypesenseStatus? = nil, mongoDB: MongoDBStatus? = nil) {
        if let meilisearch { meilisearchStatus = meilisearch }
        if let mariaDB { mariaDBStatus = mariaDB }
        if let minio { minioStatus = minio }
        if let typesense { typesenseStatus = typesense }
        if let mongoDB { mongoDBStatus = mongoDB }
        guard isSettingsFixture,
              case .running(let status, let projects, let php, let routing, let dns, let tls, let ports, let oldMySQL, let oldMailpit) = state else { return }
        state = .running(status, projects, php, routing, dns, tls, ports, mysql ?? oldMySQL, mailpit ?? oldMailpit)
    }

    static func serviceDataBackupFixtureInventory() -> ServiceInstanceInventoryResult {
        let projectID = ProjectID(rawValue: UUID(uuidString: "FC4F0F67-BB5C-4925-A3F5-A47BB40CFF92")!)
        return ServiceInstanceInventoryResult(entries: [
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .mysql, name: try! ProjectInstanceName("default"), packageIdentifier: "mysql-8.4.11", endpoint: .mysql(port: 13306), dataDirectory: "/fixture/vaelen/mysql/default/data"), owners: [], assessedHealth: "stopped", eligibleForProjectBinding: true),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("fixture-pg"), packageIdentifier: "postgresql-18.6", endpoint: .postgresql(port: 15432), dataDirectory: "/fixture/vaelen/postgresql/fixture-pg/data"), owners: [.manual], assessedHealth: "stopped", eligibleForProjectBinding: true),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("fixture-cache"), packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: 16379), dataDirectory: "/fixture/vaelen/valkey/fixture-cache/data"), owners: [.manual], assessedHealth: "recovery-required", eligibleForProjectBinding: false),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("stopped-cache"), packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: 16384), dataDirectory: "/fixture/vaelen/valkey/stopped-cache/data"), owners: [.manual], assessedHealth: "stopped", eligibleForProjectBinding: true),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .postgresql, name: try! ProjectInstanceName("project-owned"), packageIdentifier: "postgresql-18.6", endpoint: .postgresql(port: 15433), dataDirectory: "/fixture/vaelen/postgresql/project-owned/data"), owners: [.project(projectID: projectID, alias: try! ProjectBindingAlias("database"), version: "postgresql-18.6")], assessedHealth: "stopped", eligibleForProjectBinding: false),
            ServiceInstanceInventoryEntryWire(instance: ServiceInstanceRecordWire(kind: .valkey, name: try! ProjectInstanceName("running-cache"), packageIdentifier: "valkey-9.1.2", endpoint: .valkey(port: 16380), dataDirectory: "/fixture/vaelen/valkey/running-cache/data"), owners: [.manual], assessedHealth: "healthy", eligibleForProjectBinding: true)
        ])
    }

    static func serviceDataBackupFixtureInspection(for entry: ServiceInstanceInventoryEntryWire) -> ServiceDataBackupInspection {
        let manifest = ServiceDataBackupManifest(
            engine: entry.instance.kind.rawValue,
            instance: entry.instance.name.value,
            packageIdentifier: entry.instance.packageIdentifier,
            createdAt: Date(),
            dataDirectoryPermissions: 0o700,
            files: [
                ServiceDataBackupFile(path: entry.instance.kind == .postgresql ? "PG_VERSION" : "dump.rdb", bytes: 6_144, sha256: String(repeating: "a", count: 64), permissions: 0o600),
                ServiceDataBackupFile(path: "fixture-data.bin", bytes: 12_288, sha256: String(repeating: "b", count: 64), permissions: 0o600)
            ],
            directories: []
        )
        return ServiceDataBackupInspection(manifest: manifest, bundleSHA256: String(repeating: "c", count: 64), dataTreeSHA256: String(repeating: "d", count: 64))
    }

    func performPHPUpdateFixture(_ version: String, replacing source: String?) async {
        guard !phpRequestInFlight else { return }
        phpError = nil
        phpRequestInFlight = true
        phpRequestTarget = version
        for bytes in [Int64(180_000), 760_000, 1_250_000] {
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: .downloading, bytesTransferred: bytes, totalBytes: 2_500_000, artifactName: "FPM", artifactIndex: 2, artifactCount: 2)
            try? await Task.sleep(for: .milliseconds(650))
        }
        for phase in [PHPOperationPhase.verifying, .installing] {
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: phase)
            try? await Task.sleep(for: .milliseconds(700))
        }
        if settingsFixtureMode == "php-update-failed" {
            let message = "Fixture update failed while verifying PHP \(version). The existing package and settings remain unchanged. Retry the update when the catalog or network is available."
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: .failed, message: message)
            phpError = message
        } else if let catalog = phpCatalog,
                  let target = PHPVersion(version), target.isStable,
                  catalog.availableVersions.contains(version),
                  let sourceVersion = source ?? phpInstallableUpdates.first(where: { $0.to == version })?.from.version,
                  let old = catalog.installedVersions.first(where: { $0.version == sourceVersion }),
                  let installed = PHPVersion(old.version), installed.isStable,
                  installed.family == target.family, installed < target {
            let wasRunning = old.running == true || catalog.runningVersions.contains(old.version)
            let upgraded = PHPRuntimeVersion(version: version, running: wasRunning, isDefault: old.isDefault, updateAvailable: false, latestVersion: version, usedByProjectCount: old.usedByProjectCount, explicitProjectCount: old.explicitProjectCount, inheritedProjectCount: old.inheritedProjectCount)
            let versions = catalog.installedVersions.filter { $0.version != old.version } + [upgraded]
            let runningVersions = catalog.runningVersions.filter { $0 != old.version } + (wasRunning ? [version] : [])
            phpCatalog = PHPRuntimeCatalog(availableVersions: catalog.availableVersions.filter { $0 != version }, installedVersions: versions, defaultVersion: old.isDefault ? version : catalog.defaultVersion, runningVersions: runningVersions, availableVersionsKnown: catalog.availableVersionsKnown, catalogCheckedAt: catalog.catalogCheckedAt)
            if let configuration = phpConfiguration {
                let replacedConfiguration = configuration.versions.first { $0.version == old.version }
                let settings = replacedConfiguration?.settings ?? configuration.defaultSettings
                let inheritsDefault = replacedConfiguration?.inheritsDefault ?? true
                let runtimeConfiguration = PHPVersionConfiguration(
                    version: version,
                    settings: settings,
                    inheritsDefault: inheritsDefault,
                    cliIniPath: "/fixture/php/\(version)/cli.ini",
                    fpmIniPath: "/fixture/php/\(version)/fpm.ini",
                    fpmConfigurationPath: "/fixture/php/\(version)/php-fpm.conf",
                    fpmRunning: wasRunning,
                    xdebugAvailable: replacedConfiguration?.xdebugAvailable ?? false,
                    xdebugEnabled: replacedConfiguration?.xdebugEnabled ?? false
                )
                let remainingConfigurations = configuration.versions.filter { $0.version != old.version && $0.version != version }
                phpConfiguration = PHPConfigurationResult(
                    defaultSettings: configuration.defaultSettings,
                    versions: remainingConfigurations + [runtimeConfiguration],
                    directory: configuration.directory,
                    affectedVersions: configuration.affectedVersions
                )
            }
            phpSelectionRequest = version
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: .ready)
        } else {
            let message = "Fixture update could not find the installed PHP runtime being updated."
            phpOperation = PHPOperationState(kind: .update, targetVersion: version, phase: .failed, message: message)
            phpError = message
        }
        phpRequestInFlight = false
        phpRequestTarget = nil
    }
#endif
}
#if VAELEN_SETTINGS_FIXTURES
struct FixtureManagedLogsClient: ManagedLogsClient {
    var projects: [ProjectWire]

    static var laravelLogText: String {
        """
        [2026-12-10 09:41:07] production.ERROR: SQLSTATE[HY000] [2002] Connection refused
        [stacktrace]
        #0 vendor/laravel/framework/src/Illuminate/Database/Connection.php(829): PDO::__construct()
        #1 vendor/laravel/framework/src/Illuminate/Database/Connectors/Connector.php(67): ConnectionFactory->createPdoResolver()
        #2 app/Models/User.php(41): Model::query()
        #3 app/Http/Controllers/DashboardController.php(18): User::count()
        #4 routes/web.php(12): DashboardController->__invoke()
        [2026-12-10 09:36:52] local.ERROR: Undefined variable $cart
        [stacktrace]
        #0 app/Http/Controllers/CartController.php(24): CartController->add()
        #1 vendor/laravel/framework/src/Illuminate/Routing/ControllerDispatcher.php(46): call_user_func_array()
        #2 vendor/laravel/framework/src/Illuminate/Routing/Route.php(265): ControllerDispatcher->dispatch()
        #3 vendor/laravel/framework/src/Illuminate/Routing/Router.php(783): Route->runController()
        #4 vendor/laravel/framework/src/Illuminate/Routing/Router.php(767): Route->run()
        #5 vendor/laravel/framework/src/Illuminate/Pipeline/Pipeline.php(183): Pipeline->run()
        #6 app/Http/Middleware/VerifyCsrfToken.php(81): Pipeline->Illuminate\\Pipeline\\{closure}()
        #7 vendor/laravel/framework/src/Illuminate/Pipeline/Pipeline.php(183): Pipeline->run()
        #8 vendor/laravel/framework/src/Illuminate/Foundation/Http/Kernel.php(197): Kernel->sendRequestThroughRouter()
        #9 public/index.php(20): Kernel->handle()
        #10 server.php(23): require_once()
        #11 {main}
        [2026-12-10 09:38:12] local.INFO: Cache cleared successfully.
        [2026-12-10 09:35:03] local.WARNING: Beta feature flag "billing" is off.
        """
    }


    func projects() async throws -> [ProjectWire] { projects }

    func catalog() async throws -> [CoreLogEntry] {
        [
            CoreLogEntry(id: "caddy", title: "Caddy", service: "Caddy", status: .available, sizeBytes: 4096, filePath: "/fixture/logs/caddy.log"),
            CoreLogEntry(id: "mysql", title: "MySQL", service: "MySQL", status: .available, sizeBytes: 8192, filePath: "/fixture/logs/mysql.log")
        ]
    }

    func tail(id: String, lines: Int) async throws -> CoreLogTail {
        CoreLogTail(id: id, text: "[2026-12-10 09:41:07] \(id) started\n", truncated: false, linesReturned: 1)
    }

    func projectSources(projectPath: String) async throws -> [CoreLogEntry] {
        guard let project = projects.first(where: { $0.path == projectPath }), project.name == "Atlas" else { return [] }
        return [CoreLogEntry(id: "\(projectPath)/storage/logs/laravel.log", title: "Laravel log", service: "Laravel log", status: .available, sizeBytes: 28672, filePath: "\(projectPath)/storage/logs/laravel.log", projectPath: projectPath, relativePath: "storage/logs/laravel.log")]
    }

    func projectTail(projectPath: String, relativePath: String, lines: Int) async throws -> CoreLogTail {
        CoreLogTail(id: "\(projectPath)/\(relativePath)", text: FixtureManagedLogsClient.laravelLogText, truncated: false, linesReturned: 21)
    }
}
#endif
