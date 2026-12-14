import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func openProjectFolder(_ project: ProjectWire) {
        guard canOpenProjectFolder(project) else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: project.path, isDirectory: true))
    }

    func openProjectTerminal(_ project: ProjectWire) {
        guard canOpenProjectFolder(project) else {
            serviceError = "Project folder is unavailable at \(project.path)."
            return
        }
        do {
            try TerminalCommandLauncher.openShell(workingDirectory: URL(fileURLWithPath: project.path, isDirectory: true))
            serviceError = nil
        } catch {
            serviceError = "Could not open Terminal at the project root: \(error.localizedDescription)"
        }
    }

    func openProjectInEditor(_ project: ProjectWire) {
        guard canOpenProjectFolder(project) else {
            serviceError = "Project folder is unavailable at \(project.path)."
            return
        }
        do {
            guard let preference = try EditorPreferenceStore().load() else {
                serviceError = "No editor is configured. Choose an installed editor in Vaelen Settings → General."
                return
            }
            let appURL = URL(fileURLWithPath: preference.applicationPath, isDirectory: true).standardizedFileURL
            guard FileManager.default.fileExists(atPath: appURL.path),
                  Bundle(url: appURL)?.bundleIdentifier == preference.bundleIdentifier else {
                serviceError = "Configured editor is unavailable. Choose it again in Vaelen Settings → General."
                return
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.open([URL(fileURLWithPath: project.path, isDirectory: true)], withApplicationAt: appURL, configuration: configuration) { [weak self] _, error in
                if let error { Task { @MainActor in self?.serviceError = "Could not open project in editor: \(error.localizedDescription)" } }
            }
        } catch {
            serviceError = "Could not read the editor preference: \(error.localizedDescription)"
        }
    }

    func openProjectTinker(_ project: ProjectWire) {
        guard canOpenProjectFolder(project), FileManager.default.fileExists(atPath: project.path + "/artisan") else {
            serviceError = "Laravel Artisan is unavailable in \(project.path)."
            return
        }
        Task {
            let client = makeCoreClient()
            do {
                try await client.connect()
                let php = try await client.resolvePHPExecutable(workingDirectory: project.path)
                await client.disconnect()
                var command = [php.cliPath]
                if let cliIniPath = php.cliIniPath { command += ["-c", cliIniPath] }
                command += ["artisan", "tinker"]
                try TerminalCommandLauncher.open(command: command, workingDirectory: URL(fileURLWithPath: project.path, isDirectory: true))
            } catch {
                await client.disconnect()
                serviceError = "Could not open Tinker for \(project.name): \(error.localizedDescription)"
            }
        }
    }

    func projectEnvironmentFile(for project: ProjectWire) -> ProjectEnvironmentFileSnapshot? {
        projectEnvironmentFiles[project.path]
    }

    func loadProjectEnvironmentFile(_ project: ProjectWire) async -> Bool {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            guard let snapshot = Self.fixtureEnvironmentSnapshot(forPath: project.path) else { return false }
            projectEnvironmentFiles[project.path] = snapshot
            projectEnvironmentFileErrors.removeValue(forKey: project.path)
            return true
        }
#endif
        guard !isSettingsFixture,
              project.registration == ProjectRegistrationKind.linked.rawValue,
              project.availability == PathAvailability.available.rawValue else { return false }
        projectEnvironmentFileInFlight.insert(project.path)
        projectEnvironmentFileErrors.removeValue(forKey: project.path)
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectEnvironmentFile(.init(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path))
            await client.disconnect()
            projectEnvironmentFiles[project.path] = result.fileSnapshot
            projectEnvironmentFileInFlight.remove(project.path)
            return true
        } catch {
            await client.disconnect()
            projectEnvironmentFileErrors[project.path] = error.localizedDescription
            projectEnvironmentFileInFlight.remove(project.path)
            return false
        }
    }

    func saveProjectEnvironmentFile(_ project: ProjectWire, contents: String, expectedRevision: String) async -> Bool {
        guard !isSettingsFixture,
              project.registration == ProjectRegistrationKind.linked.rawValue,
              project.availability == PathAvailability.available.rawValue,
              !projectEnvironmentFileInFlight.contains(project.path) else { return false }
        projectEnvironmentFileInFlight.insert(project.path)
        projectEnvironmentFileErrors.removeValue(forKey: project.path)
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectEnvironmentFile(.init(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, fileAction: .save, contents: contents, confirmed: true, expectedRevision: expectedRevision))
            await client.disconnect()
            projectEnvironmentFiles[project.path] = result.fileSnapshot
            projectEnvironmentFileInFlight.remove(project.path)
            return true
        } catch {
            await client.disconnect()
            projectEnvironmentFileErrors[project.path] = error.localizedDescription
            projectEnvironmentFileInFlight.remove(project.path)
            return false
        }
    }

    func refreshProjectSiteError(_ project: ProjectWire, hosts: Set<String>) {
#if VAELEN_SETTINGS_FIXTURES
        if isSettingsFixture {
            projectSiteErrors[project.path] = Self.fixtureSiteError(for: project)
            projectSiteErrorMessages.removeValue(forKey: project.path)
            return
        }
#endif
        guard !projectSiteErrorInFlight.contains(project.path) else { return }
        projectSiteErrorInFlight.insert(project.path)
        projectSiteErrorMessages.removeValue(forKey: project.path)
        Task { @MainActor in
            defer { projectSiteErrorInFlight.remove(project.path) }
            let client = CoreManagedLogsClient()
            var errors: [ProjectSiteError] = []
            var failure: Error?
            do {
                let tail = try await client.tail(id: "caddy", lines: 200)
                errors += ProjectSiteErrorParser.parse(tail.text, matchingHosts: hosts)
            } catch {
                failure = error
            }
            if let host = hosts.first,
               let entry = (try? await client.projectSources(projectPath: project.path))?.first(where: { $0.relativePath == "storage/logs/laravel.log" }),
               let relativePath = entry.relativePath {
                do {
                    let tail = try await client.projectTail(projectPath: project.path, relativePath: relativePath, lines: 200)
                    errors += ProjectSiteErrorParser.parseLaravelErrors(tail.text, host: host)
                } catch {
                    if failure == nil { failure = error }
                }
            }
            if errors.isEmpty, let failure {
                projectSiteErrorMessages[project.path] = failure.localizedDescription
            } else {
                projectSiteErrors[project.path] = ProjectSiteErrorParser.mostRecent(errors)
            }
        }
    }

    func canOpenProjectFolder(_ project: ProjectWire) -> Bool {
        if isSettingsFixture { return project.availability == PathAvailability.available.rawValue }
        var isDirectory: ObjCBool = false
        return project.availability == PathAvailability.available.rawValue
            && FileManager.default.fileExists(atPath: project.path, isDirectory: &isDirectory)
            && isDirectory.boolValue
    }

    func projectSiteURL(_ report: ProjectEnvironmentReport) -> URL? {
        report.usableSiteURL
    }

    func openProjectSite(_ report: ProjectEnvironmentReport) {
        guard let url = projectSiteURL(report) else { return }
        recordSiteOpened(path: report.identity.path)
        NSWorkspace.shared.open(url)
    }

    func recordSiteOpened(path: String) {
        var opened = siteLastOpened
        opened[path] = Date().timeIntervalSinceReferenceDate
        siteLastOpened = opened
    }

    func restartCore() async {
        guard !isSettingsFixture else { return }
        do {
            try await CoreProcessManager.shared.restart()
            coreLaunchError = nil
            await refresh()
        } catch {
            coreLaunchError = "Vaelen Core could not be restarted. \(error.localizedDescription)"
        }
    }

    func refreshMailUnread() async {
        guard !isSettingsFixture, let mailpit = mailpitStatus, mailpit.state == .running,
              var components = URLComponents(string: mailpit.uiEndpoint) else {
            if !isSettingsFixture { mailUnreadCount = nil }
            return
        }
        components.path += "/api/v1/messages"
        guard let url = components.url,
              let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let unread = object["unread"] as? Int {
            mailUnreadCount = unread
        } else if let unread = object["unread_count"] as? Int {
            mailUnreadCount = unread
        } else if let messages = object["messages"] as? [[String: Any]] {
            mailUnreadCount = messages.filter { ($0["Read"] as? Bool) == false }.count
        }
    }

    func clearMail() async {
        if isSettingsFixture {
            mailUnreadCount = 0
            return
        }
        guard let mailpit = mailpitStatus, mailpit.state == .running,
              var components = URLComponents(string: mailpit.uiEndpoint) else { return }
        components.path += "/api/v1/messages"
        guard let url = components.url else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "DELETE"
        if let (_, response) = try? await URLSession.shared.data(for: request),
           (response as? HTTPURLResponse)?.statusCode == 200 {
            mailUnreadCount = 0
        }
    }
}
