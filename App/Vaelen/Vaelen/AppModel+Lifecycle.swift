import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func projectLifecycleState(for project: ProjectWire) -> ProjectLifecycleState {
        projectLifecycleStates[project.path] ?? ProjectLifecycleState()
    }

    func projectAdoptionReview(for project: ProjectWire) -> ProjectAdoptionReview {
        projectAdoptionReviews[project.path] ?? ProjectAdoptionReview()
    }

    func reviewProjectAdoption(_ project: ProjectWire) async {
        guard !isSettingsFixture,
              projectReports.first(where: { $0.identity.path == project.path })?.desired.file == .absent,
              beginRelationshipMutation("Reviewing project adoption…") else { return }
        var review = ProjectAdoptionReview(isLoading: true)
        projectAdoptionReviews[project.path] = review
        let client = makeCoreClient()
        do {
            try await client.connect()
            let selector = project.id?.uuidString ?? project.path
            let current = try await client.projectStatus(selector: selector, workingDirectory: project.path)
            guard current.desired.file == .absent else {
                await client.disconnect()
                review.error = "The project declaration changed. Refresh project details before reviewing adoption."
                review.isLoading = false
                projectAdoptionReviews[project.path] = review
                finishRelationshipMutation()
                return
            }
            review.preview = try await client.projectAdoptionPreview(selector: selector, workingDirectory: project.path)
            review.inventory = try await client.serviceInstances()
            for entry in review.inventory?.entries ?? [] where entry.eligibleForProjectBinding == true {
                if let assessedHealth = entry.assessedHealth, (entry.instance.kind == .mysql || entry.instance.kind == .mailpit) {
                    review.instanceHealth["\(entry.instance.kind.rawValue):\(entry.instance.name.value)"] = assessedHealth
                    continue
                }
                do {
                    let status = try await client.serviceInstanceLifecycle(ServiceInstanceLifecycleRequest(kind: entry.instance.kind, action: .status, name: entry.instance.name.value))
                    review.instanceHealth["\(entry.instance.kind.rawValue):\(entry.instance.name.value)"] = status.health
                } catch {
                    review.instanceHealth["\(entry.instance.kind.rawValue):\(entry.instance.name.value)"] = "unavailable · \(error.localizedDescription)"
                }
            }
            await client.disconnect()
            review.isLoading = false
            projectAdoptionReviews[project.path] = review
            finishRelationshipMutation()
        } catch {
            await client.disconnect()
            review.error = error.localizedDescription
            review.isLoading = false
            projectAdoptionReviews[project.path] = review
            finishRelationshipMutation(error: error)
        }
    }

    func applyProjectAdoption(_ project: ProjectWire, spec: ProjectEnvironmentSpec, routeIDs: [RouteID], createRoute: Bool, webChoiceConfirmed: Bool) async {
        guard !isSettingsFixture,
              !projectAdoptionReview(for: project).confirmationConsumed,
              let reviewed = projectAdoptionReview(for: project).preview,
              beginRelationshipMutation("Applying reviewed project adoption…") else { return }
        var review = projectAdoptionReview(for: project)
        review.isApplying = true
        review.confirmationConsumed = true
        review.error = nil
        review.result = nil
        projectAdoptionReviews[project.path] = review
        let client = makeCoreClient()
        do {
            try await client.connect()
            let result = try await client.projectAdoptionApply(ProjectAdoptionApplyRequest(
                confirmation: reviewed.confirmation,
                selector: project.id?.uuidString ?? project.path,
                workingDirectory: project.path,
                spec: spec,
                selectedRouteIDs: routeIDs,
                createRoute: createRoute,
                webChoiceConfirmed: webChoiceConfirmed
            ))
            await client.disconnect()
            review = projectAdoptionReview(for: project)
            review.result = result
            review.isApplying = false
            projectAdoptionReviews[project.path] = review
            await refreshProjectLifecycleReport(project)
            finishRelationshipMutation()
        } catch {
            await client.disconnect()
            review = projectAdoptionReview(for: project)
            review.error = error.localizedDescription
            review.isApplying = false
            projectAdoptionReviews[project.path] = review
            await refreshProjectLifecycleReport(project)
            finishRelationshipMutation(error: error)
        }
    }

    func reviewProjectStart(_ project: ProjectWire) async {
        guard !isSettingsFixture,
              !projectLifecycleState(for: project).isMutating,
              !projectLifecycleState(for: project).isLoadingPlan,
              beginRelationshipMutation("Reviewing project start plan…") else { return }
        invalidateProjectReportRefreshes()
        var lifecycle = projectLifecycleState(for: project)
        lifecycle.isLoadingPlan = true
        lifecycle.plan = nil
        lifecycle.reviewedSpec = nil
        lifecycle.execution = nil
        lifecycle.error = nil
        lifecycle.refreshError = nil
        projectLifecycleStates[project.path] = lifecycle
        let client = makeCoreClient()
        do {
            try await client.connect()
            let selector = project.id?.uuidString ?? project.path
            let report = try await client.projectStatus(selector: selector, workingDirectory: project.path)
            let plan = try await client.projectPlan(selector: selector, workingDirectory: project.path)
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.plan = plan
            lifecycle.reviewedSpec = report.projectSpec
            lifecycle.isLoadingPlan = false
            projectLifecycleStates[project.path] = lifecycle
            finishRelationshipMutation()
        } catch {
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.isLoadingPlan = false
            lifecycle.error = error.localizedDescription
            projectLifecycleStates[project.path] = lifecycle
            finishRelationshipMutation(error: error)
        }
    }

    func activateProject(_ project: ProjectWire) async {
        await runProjectLifecycle(project, stopping: false)
    }

    func stopProject(_ project: ProjectWire) async {
        await runProjectLifecycle(project, stopping: true)
    }

func runProjectLifecycle(_ project: ProjectWire, stopping: Bool) async {
        guard !isSettingsFixture else { return }
        let selector = project.id?.uuidString ?? project.path
        var lifecycle = projectLifecycleState(for: project)
        guard !lifecycle.isMutating, !lifecycle.isLoadingPlan,
              stopping || lifecycle.plan?.state == .actionable else { return }
        guard beginRelationshipMutation(stopping ? "Releasing project service claims…" : "Activating project…") else { return }
        invalidateProjectReportRefreshes()
        lifecycle.isMutating = true
        lifecycle.stopping = stopping
        lifecycle.execution = nil
        lifecycle.error = nil
        lifecycle.refreshError = nil
        projectLifecycleStates[project.path] = lifecycle
        let client = makeCoreClient()
        do {
            try await client.connect()
            if !stopping {
                guard let reviewedPlan = lifecycle.plan else {
                    await client.disconnect()
                    lifecycle.error = "Review a start plan before confirming."
                    projectLifecycleStates[project.path] = lifecycle
                    finishRelationshipMutation()
                    lifecycle.isMutating = false
                    projectLifecycleStates[project.path] = lifecycle
                    return
                }
                let currentReport = try await client.projectStatus(selector: selector, workingDirectory: project.path)
                let currentPlan = try await client.projectPlan(selector: selector, workingDirectory: project.path)
                guard lifecycle.reviewedSpec == currentReport.projectSpec,
                      Self.sameReviewedProjectPlan(reviewedPlan, currentPlan) else {
                    await client.disconnect()
                    lifecycle = projectLifecycleState(for: project)
                    lifecycle.plan = currentPlan
                    lifecycle.reviewedSpec = currentReport.projectSpec
                    lifecycle.error = "The project plan changed since review. Review the updated plan and confirm again."
                    projectLifecycleStates[project.path] = lifecycle
                    finishRelationshipMutation()
                    lifecycle.isMutating = false
                    projectLifecycleStates[project.path] = lifecycle
                    return
                }
            }
            let execution = stopping
                ? try await client.projectDown(selector: selector, workingDirectory: project.path)
                : try await client.projectActivate(selector: selector, workingDirectory: project.path)
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.execution = execution
            projectLifecycleStates[project.path] = lifecycle
            await refreshProjectLifecycleReport(project)
        } catch {
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.error = error.localizedDescription
            projectLifecycleStates[project.path] = lifecycle
            await refreshProjectLifecycleReport(project)
        }
        lifecycle = projectLifecycleState(for: project)
        lifecycle.isMutating = false
        projectLifecycleStates[project.path] = lifecycle
        finishRelationshipMutation()
    }

static func sameReviewedProjectPlan(_ lhs: ProjectReconciliationPlan, _ rhs: ProjectReconciliationPlan) -> Bool {
        lhs.identity == rhs.identity && lhs.desired == rhs.desired && lhs.operations == rhs.operations && lhs.state == rhs.state
    }

func invalidateProjectReportRefreshes() {
        refreshGeneration += 1
        projectReportsTask?.cancel()
        projectReportsTask = nil
    }

func refreshProjectLifecycleReport(_ project: ProjectWire) async {
        let selector = project.id?.uuidString ?? project.path
        var lifecycle = projectLifecycleState(for: project)
        lifecycle.isRefreshing = true
        lifecycle.refreshError = nil
        projectLifecycleStates[project.path] = lifecycle
        let client = makeCoreClient()
        do {
            try await client.connect()
            let report = try await client.projectStatus(selector: selector, workingDirectory: project.path)
            let refreshedPlan = try await client.projectPlan(selector: selector, workingDirectory: project.path)
            await client.disconnect()
            projectReports.removeAll { $0.identity.path == project.path }
            projectReports.append(report)
            projectReportErrors.removeValue(forKey: project.path)
            lifecycle = projectLifecycleState(for: project)
            lifecycle.plan = refreshedPlan
            lifecycle.reviewedSpec = report.projectSpec
            lifecycle.isRefreshing = false
            lifecycle.refreshError = nil
            projectLifecycleStates[project.path] = lifecycle
        } catch {
            await client.disconnect()
            lifecycle = projectLifecycleState(for: project)
            lifecycle.isRefreshing = false
            lifecycle.refreshError = error.localizedDescription
            projectLifecycleStates[project.path] = lifecycle
        }
    }

func refreshProjectRelationships() async {
        guard !isSettingsFixture else { return }
        guard !relationshipMutationInFlight else { return }

        guard !refreshInFlight else { return }
        if projectRelationshipsRefreshInFlight {
            projectRelationshipsRefreshRequested = true
            return
        }
        projectRelationshipsRefreshInFlight = true
        defer {
            projectRelationshipsRefreshInFlight = false
            if projectRelationshipsRefreshRequested && projectSettingsVisible {
                projectRelationshipsRefreshRequested = false
                Task { await refreshProjectRelationships() }
            }
        }
        relationshipSnapshotGeneration += 1
        let generation = relationshipSnapshotGeneration
        let refreshClient = makeCoreClient()
        do {
            try await refreshClient.connect()
            let projects = try await refreshClient.projectList()
            let linked = try await refreshClient.linkedProjects()
            let parked = try await refreshClient.parkedPaths()
            guard generation == relationshipSnapshotGeneration, !relationshipMutationInFlight else {
                await refreshClient.disconnect()
                return
            }
            if case .running(let status, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = state {
                state = .running(status, projects, php, routing, dns, tls, ports, mysql, mailpit)
            }
            linkedProjects = linked
            parkedFolders = parked
            projectRelationshipsRefreshError = nil
            await refreshClient.disconnect()
        } catch {
            await refreshClient.disconnect()
            if generation == relationshipSnapshotGeneration {
                projectRelationshipsRefreshError = error.localizedDescription
            }
        }
    }

func reconcileProjectRelationships(using client: VaelenCoreClient) async throws {
        let projects = try await client.projectList()
        let linked = try await client.linkedProjects()
        let parked = try await client.parkedPaths()
        relationshipSnapshotGeneration += 1
        linkedProjects = linked
        parkedFolders = parked
        projectRelationshipsRefreshError = nil
        if case .running(let status, _, let php, let routing, let dns, let tls, let ports, let mysql, let mailpit) = state {
            state = .running(status, projects, php, routing, dns, tls, ports, mysql, mailpit)
        }
    }

    func quitVaelen() async {
        guard !isQuitting else { return }
        if VaelenTestRuntimePaths.hasInvalidCoreRuntime() {
            isQuitting = true
            VaelenAppDelegate.shared?.terminateAfterCleanQuit()
            return
        }
        if isSettingsFixture {
            isQuitting = true
            VaelenAppDelegate.shared?.terminateAfterCleanQuit()
            return
        }

        guard !serviceOperationIsBusy, !relationshipMutationInFlight, !laravelProjectCreationInFlight else {
            serviceError = "Vaelen is finishing the current operation. Try Quit again when it completes."
            return
        }
        isQuitting = true
        NSLog("SHUTDOWN_TIMING GUI quit begin epoch=%.3f", Date().timeIntervalSince1970)
        serviceError = nil
        refreshGeneration += 1
        monitorTask?.cancel(); monitorTask = nil

        let shutdownClient = VaelenCoreClient(
            transport: UnixSocketTransport(path: CoreEndpointPaths().socketPath),
            identity: ClientIdentity(name: "Vaelen.app", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
        )
        let stopServices = UserDefaults.standard.object(forKey: "dev.vaelen.settings.stopServicesWhenQuitting") as? Bool ?? true
        Self.quitLogger.info("quitVaelen stopServices=\(stopServices, privacy: .public)")
        do {
            try await shutdownClient.connect()
            let result = await withTaskGroup(of: CoreShutdownResponse?.self) { group in
                group.addTask { try? await shutdownClient.shutdown(stopServices: stopServices) }
                group.addTask {
                    try? await Task.sleep(for: .seconds(10))
                    return nil
                }
                let first = await group.next()
                group.cancelAll()
                return first ?? nil
            }
            if let result {
                Self.quitLogger.info("quitVaelen shutdown response completed=\(result.completed, privacy: .public) components=\(result.components.count, privacy: .public)")
                if !result.completed {
                    let details = result.components.filter { !$0.succeeded }.map { "\($0.component): \($0.detail)" }.joined(separator: "\n")
                    NSLog("Vaelen is quitting after best-effort cleanup; remaining issues: %@", details)
                }
            } else {
                Self.quitLogger.info("quitVaelen shutdown timed out")
                NSLog("Vaelen Core shutdown timed out; exiting app and relying on Core parent-exit cleanup")
            }
        } catch {
            Self.quitLogger.info("quitVaelen shutdown failed error=\(error.localizedDescription, privacy: .public)")
            NSLog("Vaelen Core shutdown request failed; exiting app and relying on Core parent-exit cleanup: %@", error.localizedDescription)
        }
        _ = VaelenActivitySignal.markInactive()
        await shutdownClient.disconnect()
        NSLog("SHUTDOWN_TIMING GUI termination request epoch=%.3f", Date().timeIntervalSince1970)
        VaelenAppDelegate.shared?.terminateAfterCleanQuit()
    }
}
