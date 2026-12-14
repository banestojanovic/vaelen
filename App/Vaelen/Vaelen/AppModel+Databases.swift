import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func tablePlusAction(_ report: ProjectEnvironmentReport) -> ProjectDatabaseViewerAction {
        ProjectDatabaseViewerAction.tablePlus(report: report, tablePlusInstalled: isSettingsFixture ? true : isTablePlusInstalled)
    }

    var isTablePlusInstalled: Bool { tablePlusApplicationURL != nil }

    func openMySQLInTablePlus(_ mysql: MySQLStatus) {
        guard let applicationURL = tablePlusApplicationURL,
              let url = MySQLDatabaseViewerAction.tablePlus(mysql: mysql, tablePlusInstalled: true).url else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        Task { try? await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration) }
    }

    func openPostgreSQLInTablePlus(port: Int) {
        guard let applicationURL = tablePlusApplicationURL,
              let url = URL(string: "postgresql://postgres@127.0.0.1:\(port)") else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        Task { try? await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration) }
    }

    func openProjectDatabaseInTablePlus(_ report: ProjectEnvironmentReport) {
        let action = tablePlusAction(report)
        guard let url = action.url, let applicationURL = tablePlusApplicationURL else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        Task { try? await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration) }
    }

    func openSQLiteFileInDatabaseClient(_ fileURL: URL) {
        guard let applicationURL = databaseClientApplicationURL(for: .sqlite) else { return }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        Task { try? await NSWorkspace.shared.open([fileURL], withApplicationAt: applicationURL, configuration: configuration) }
    }

var tablePlusApplicationURL: URL? {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.tinyapp.TablePlus")
    }

    func databaseClientUnavailableReason(for driver: ProjectDatabaseDriver?) -> String? {
        ProjectDatabaseClientPolicy.unavailableReason(for: driver, installed: installedDatabaseClients)
    }

func databaseClientApplicationURL(for driver: ProjectDatabaseDriver) -> URL? {
        switch ProjectDatabaseClientPolicy.preferredClient(for: driver, installed: installedDatabaseClients) {
        case .tablePlus: tablePlusApplicationURL
        case .sequelAce: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.sequel-ace.sequel-ace")
        case nil: nil
        }
    }

var installedDatabaseClients: Set<ProjectDatabaseClient> {
        var clients = Set<ProjectDatabaseClient>()
        if tablePlusApplicationURL != nil { clients.insert(.tablePlus) }
        if NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.sequel-ace.sequel-ace") != nil { clients.insert(.sequelAce) }
        return clients
    }

    func projectDatabaseResult(for project: ProjectWire) -> ProjectDatabaseResult? { projectDatabaseResults[project.path] }

    func loadProjectDatabase(_ project: ProjectWire, action: ProjectDatabaseAction = .inspect, databaseName: String? = nil, confirmed: Bool = false, expectedRevision: String? = nil) async {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            if action == .inspect || action == .list, let result = Self.fixtureDatabaseResult(for: project) {
                projectDatabaseResults[project.path] = result
            }
            return
        }
#endif
        guard !isSettingsFixture,
              project.registration == ProjectRegistrationKind.linked.rawValue,
              project.availability == PathAvailability.available.rawValue else { return }
        projectDatabaseInFlight.insert(project.path)
        projectDatabaseErrors.removeValue(forKey: project.path)
        if let previous = projectDatabaseResults[project.path] {
            projectDatabaseResults[project.path] = ProjectDatabaseResult(snapshot: previous.snapshot)
        }
        let client = makeCoreClient()
        do {
            try await client.connect()
            var result = try await client.projectDatabase(ProjectDatabaseRequest(
                selector: project.id?.uuidString ?? project.path,
                workingDirectory: project.path,
                action: action,
                databaseName: databaseName,
                confirmed: confirmed,
                expectedRevision: expectedRevision
            ))
            if action == .switchDatabase {
                result = try await client.projectDatabase(ProjectDatabaseRequest(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, action: .inspect))
            }
            await client.disconnect()
            projectDatabaseResults[project.path] = result
        } catch {
            await client.disconnect()
            projectDatabaseErrors[project.path] = error.localizedDescription
        }
        projectDatabaseInFlight.remove(project.path)
    }

    func copyProjectDatabaseConnection(_ project: ProjectWire) async {
        await loadProjectDatabase(project, action: .copyConnection)
        guard let value = projectDatabaseResults[project.path]?.connectionURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        if let snapshot = projectDatabaseResults[project.path]?.snapshot {
            projectDatabaseResults[project.path] = ProjectDatabaseResult(snapshot: snapshot, message: "Connection URL copied.")
        }
    }

    func openProjectDatabase(_ project: ProjectWire) async {
        await loadProjectDatabase(project, action: .copyConnection)
        guard let result = projectDatabaseResults[project.path],
              let driver = result.snapshot.environment.driver,
              let value = result.connectionURL,
              let url = URL(string: value) else { return }
        guard let applicationURL = databaseClientApplicationURL(for: driver) else {
            projectDatabaseErrors[project.path] = databaseClientUnavailableReason(for: driver)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        do {
            try await NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration)
        } catch {
            projectDatabaseErrors[project.path] = error.localizedDescription
            return
        }
        if let snapshot = projectDatabaseResults[project.path]?.snapshot {
            projectDatabaseResults[project.path] = ProjectDatabaseResult(snapshot: snapshot, message: "Opened in database client.")
        }
    }

    func revealMySQLDataFiles(_ mysql: MySQLStatus) {
        guard FileManager.default.fileExists(atPath: mysql.datadir) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: mysql.datadir, isDirectory: true)])
    }

    func revealMySQLBinaries(_ mysql: MySQLStatus) {
        guard FileManager.default.fileExists(atPath: mysql.executablePath) else { return }
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: mysql.executablePath)])
    }

    func copyProjectPath(_ project: ProjectWire) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(project.path, forType: .string)
    }

    var projects: [ProjectWire] {
        guard case .running(_, let projects, _, _, _, _, _, _, _) = state else { return [] }
        return projects
    }
}
