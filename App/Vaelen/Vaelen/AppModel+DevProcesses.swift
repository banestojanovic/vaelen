import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func projectDevProcess(_ command: ProjectDevProcessCommand, for project: ProjectWire) -> ProjectDevProcessSnapshot? {
        projectDevProcesses[project.path]?[command]
    }

    func projectDevProcessIsBusy(_ command: ProjectDevProcessCommand, for project: ProjectWire) -> Bool {
        projectDevProcessInFlight.contains(project.path + "\u{0}" + command.rawValue)
    }

    func hasActiveProjectDevProcesses(in projects: [ProjectWire]) -> Bool {
        projects.contains { project in
            projectDevProcesses[project.path]?.values.contains { $0.state == .running || $0.state == .failed || !$0.outputComplete } == true
        }
    }

    func refreshProjectDevProcesses(_ projects: [ProjectWire], includeStopped: Bool = false) async {
        guard !isSettingsFixture else { return }
        let client = makeCoreClient()
        do {
            try await client.connect()
            for project in projects where project.registration == ProjectRegistrationKind.linked.rawValue && project.availability == PathAvailability.available.rawValue {
                for command in ProjectDevProcessCommand.allCases {
                    let shouldInspect = includeStopped || projectDevProcesses[project.path]?[command].map { $0.state == .running || $0.state == .failed || !$0.outputComplete } == true
                    guard shouldInspect else { continue }
                    let snapshot = try await client.projectDevProcess(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, command: command, action: .inspect)
                    storeProjectDevProcess(snapshot)
                }
            }
            await client.disconnect()
        } catch {
            await client.disconnect()
        }
    }

    func startProjectDevProcess(_ command: ProjectDevProcessCommand, for project: ProjectWire) async {
        await performProjectDevProcess(command, action: .start, for: project)
    }

    func stopProjectDevProcess(_ command: ProjectDevProcessCommand, for project: ProjectWire) async {
        await performProjectDevProcess(command, action: .stop, for: project)
    }

func performProjectDevProcess(_ command: ProjectDevProcessCommand, action: ProjectDevProcessAction, for project: ProjectWire) async {
        guard !isSettingsFixture else { return }
        let canStart = project.registration == ProjectRegistrationKind.linked.rawValue && project.availability == PathAvailability.available.rawValue
        if action == .start && !canStart { return }
        if action == .stop && projectDevProcess(command, for: project)?.state != .running && projectDevProcess(command, for: project)?.state != .failed { return }
        let key = project.path + "\u{0}" + command.rawValue
        guard !projectDevProcessInFlight.contains(key) else { return }
        projectDevProcessInFlight.insert(key)
        projectDevProcessErrors.removeValue(forKey: key)
        let client = makeCoreClient()
        do {
            try await client.connect()
            let snapshot = try await client.projectDevProcess(selector: project.id?.uuidString ?? project.path, workingDirectory: project.path, command: command, action: action)
            await client.disconnect()
            storeProjectDevProcess(snapshot)
        } catch {
            await client.disconnect()
            projectDevProcessErrors[key] = error.localizedDescription
        }
        projectDevProcessInFlight.remove(key)
    }

func storeProjectDevProcess(_ snapshot: ProjectDevProcessSnapshot) {
        var values = projectDevProcesses[snapshot.projectPath] ?? [:]
        values[snapshot.command] = snapshot
        projectDevProcesses[snapshot.projectPath] = values
        projectDevProcessErrors.removeValue(forKey: snapshot.projectPath + "\u{0}" + snapshot.command.rawValue)
    }
}
