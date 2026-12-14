import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
func beginServiceReadinessCheck(generation: Int) {
        serviceCheckTimeoutTask?.cancel()
        let preserveReadinessOnTimeout = isShowingRunningSnapshot && serviceReadiness != .checking
        if !preserveReadinessOnTimeout { serviceReadiness = .checking }
        serviceCheckStartedAt = .now
        pendingServiceReads = []
        serviceCheckTimeoutTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            guard let self, self.refreshGeneration == generation, self.serviceCheckStartedAt != nil else { return }
            let outstanding = self.pendingServiceReads.sorted().joined(separator: ",")
            let elapsed = self.serviceCheckStartedAt.map(Self.elapsedMilliseconds(since:)) ?? 12_000
            Self.startupLogger.error("startup milestone=service-state-timeout elapsed_ms=\(elapsed) outstanding=\(outstanding, privacy: .public)")
            let unavailable = CoreServiceReadiness.resolve(serviceIssues: self.startupServiceIssues, requiredReadCount: 9, completedReadCount: 0, successfulReadCount: 0, timedOut: true)
            if !preserveReadinessOnTimeout { self.finishServiceReadinessCheck(unavailable) }
        }
    }

func finishServiceReadinessCheck(_ readiness: CoreServiceReadiness) {
        serviceCheckTimeoutTask?.cancel()
        serviceCheckTimeoutTask = nil
        serviceReadiness = readiness
        if let started = serviceCheckStartedAt {
            let result: String
            switch readiness {
            case .checking: result = "checking"
            case .ready: result = "ready"
            case .attention: result = "attention"
            case .unavailable: result = "unavailable"
            }
            Self.startupLogger.info("startup milestone=service-state-completion result=\(result, privacy: .public) elapsed_ms=\(Self.elapsedMilliseconds(since: started))")
            serviceCheckStartedAt = nil
        }
    }

func trackedServiceOperation<Value>(_ label: String, operation: () async throws -> Value) async throws -> Value {
        pendingServiceReads.insert(label)
        defer { pendingServiceReads.remove(label) }
        return try await operation()
    }

func trackedIndependentCoreRead<Value: Sendable>(_ label: String, operation: @escaping @Sendable (VaelenCoreClient) async throws -> Value) async -> Value? {
        pendingServiceReads.insert(label)
        defer { pendingServiceReads.remove(label) }
        return await independentCoreRead(label, operation: operation)
    }

func startProjectReports(_ projects: [ProjectWire], generation: Int, refreshStarted: ContinuousClock.Instant) {
        Self.startupLogger.info("startup milestone=project-reports-started count=\(projects.count) elapsed_ms=\(Self.elapsedMilliseconds(since: refreshStarted))")
        if projects.isEmpty {
            projectStartupMilestones["allFreshDetails"] = Double(Self.elapsedMilliseconds(since: refreshStarted)) / 1_000
            Self.startupLogger.info("startup milestone=all-fresh-details count=0 elapsed_ms=\(Self.elapsedMilliseconds(since: refreshStarted))")
            return
        }
        projectReportsTask = Task { @MainActor [weak self] in
            await self?.refreshProjectReports(projects, generation: generation, refreshStarted: refreshStarted)
        }
    }

func refreshProjectReports(_ projects: [ProjectWire], generation: Int, refreshStarted: ContinuousClock.Instant) async {
        let reportsStarted = ContinuousClock.now
        let snapshotID = await independentCoreRead("project-observation-snapshot") { try await $0.projectObservationSnapshot() }
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        Self.startupLogger.info("startup phase=report-snapshot elapsed_ms=\(Self.elapsedMilliseconds(since: reportsStarted)) available=\(snapshotID != nil)")
        await withTaskGroup(of: (String, ProjectEnvironmentReport?, String?).self) { group in
            var next = 0
            let concurrency = min(4, projects.count)
            func submit(_ project: ProjectWire) {
                group.addTask {
                    let report = await self.independentCoreRead("report-\(project.name)") { client in
                        try await client.projectStatus(selector: project.id?.uuidString, workingDirectory: project.path, snapshotID: snapshotID)
                    }
                    return (project.path, report, report == nil ? "Project diagnostics unavailable. Refresh to retry." : nil)
                }
            }
            while next < concurrency { submit(projects[next]); next += 1 }
            while let (path, report, reportError) = await group.next() {
                guard generation == refreshGeneration, !Task.isCancelled else { group.cancelAll(); return }
                if let report {
                    projectReports.removeAll { $0.identity.path == path }
                    projectReports.append(report)
                    projectReportErrors.removeValue(forKey: path)
                    if projectStartupMilestones["firstFreshDetail"] == nil {
                        let elapsed = Self.elapsedMilliseconds(since: refreshStarted)
                        projectStartupMilestones["firstFreshDetail"] = Double(elapsed) / 1_000
                        Self.startupLogger.info("startup milestone=first-fresh-detail elapsed_ms=\(elapsed)")
                    }
                } else if let reportError {
                    projectReportErrors[path] = reportError
                }
                if next < projects.count { submit(projects[next]); next += 1 }
            }
        }
        guard generation == refreshGeneration, !Task.isCancelled else { return }
        let reportElapsed = Self.elapsedMilliseconds(since: reportsStarted)
        if projectReports.count == projects.count {
            let elapsed = Self.elapsedMilliseconds(since: refreshStarted)
            projectStartupMilestones["allFreshDetails"] = Double(elapsed) / 1_000
            Self.startupLogger.info("startup milestone=all-fresh-details count=\(projects.count) elapsed_ms=\(elapsed)")
        }
        Self.startupLogger.info("startup phase=reports count=\(projects.count) completed=\(self.projectReports.count) failed=\(self.projectReportErrors.count) elapsed_ms=\(reportElapsed)")
        projectReportsTask = nil
    }

func markPendingProjectReportsUnavailable() {
        guard let earlyProjectList else { return }
        for project in earlyProjectList where !projectReports.contains(where: { $0.identity.path == project.path }) {
            projectReportErrors[project.path] = "Core is unavailable; project diagnostics could not be refreshed."
        }
    }

func independentCoreRead<Value: Sendable>(_ label: String, operation: @escaping @Sendable (VaelenCoreClient) async throws -> Value) async -> Value? {
        let paths = CoreEndpointPaths()
        let worker = VaelenCoreClient(
            transport: UnixSocketTransport(path: paths.socketPath),
            identity: ClientIdentity(name: "Vaelen.app.project-refresh", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
        do {
            let handshakeStarted = ContinuousClock.now
            try await worker.connect()
            Self.startupLogger.info("startup phase=ipc-handshake label=\(label, privacy: .public) elapsed_ms=\(Self.elapsedMilliseconds(since: handshakeStarted))")
            let requestStarted = ContinuousClock.now
            let value = try await operation(worker)
            Self.startupLogger.info("startup phase=ipc-request label=\(label, privacy: .public) elapsed_ms=\(Self.elapsedMilliseconds(since: requestStarted))")
            await worker.disconnect()
            return value
        } catch {
            Self.startupLogger.warning("startup phase=ipc-request-failed label=\(label, privacy: .public) error=\(error.localizedDescription, privacy: .public)")
            await worker.disconnect()
            return nil
        }
    }
}
