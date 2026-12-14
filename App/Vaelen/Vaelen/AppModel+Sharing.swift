import SwiftUI
import AppKit
import Observation
import ServiceManagement
import UniformTypeIdentifiers
import os
import VaelenIPC

import VaelenCore

extension AppModel {
    func startCloudflareTunnel(project: ProjectWire, route: RouteIntent, allowedEmails: [String]) async {
        if isSettingsFixture {
            if settingsFixtureMode == "project-sharing" {
                let scheme = route.route.tls == .local ? "https" : "http"
                cloudflareTunnelStatus = CloudflareTunnelStatus(state: .running, projectPath: project.path, originURL: "\(scheme)://\(route.route.hostname)", publicURL: "https://fixture.trycloudflare.com", allowedEmails: allowedEmails, pid: 4242, logPath: "/fixture/cloudflare-tunnel.log")
                cloudflareTunnelError = nil
            } else {
                cloudflareTunnelError = "Cloudflare sharing is simulated in this fixture."
            }
            return
        }
        guard !cloudflareTunnelInFlight, let client else {
            return
        }
        cloudflareTunnelInFlight = true
        cloudflareTunnelError = nil
        let scheme = route.route.tls == .local ? "https" : "http"
        cloudflareTunnelStatus = CloudflareTunnelStatus(state: .starting, projectPath: project.path, originURL: "\(scheme)://\(route.route.hostname)", publicURL: nil, allowedEmails: allowedEmails, pid: nil, logPath: "")
        defer { cloudflareTunnelInFlight = false }
        do { cloudflareTunnelStatus = try await client.cloudflareTunnelStart(projectPath: project.path, routeID: route.route.id, allowedEmails: allowedEmails) }
        catch {
            cloudflareTunnelStatus = try? await client.cloudflareTunnelStatus()
            cloudflareTunnelError = error.localizedDescription
        }
    }

    func stopCloudflareTunnel() async {
        if isSettingsFixture {
            cloudflareTunnelStatus = nil
            return
        }
        guard !cloudflareTunnelInFlight, let client else {
            return
        }
        cloudflareTunnelInFlight = true
        cloudflareTunnelError = nil
        defer { cloudflareTunnelInFlight = false }
        do {
            cloudflareTunnelStatus = try await client.cloudflareTunnelStop()
            if cloudflareTunnelStatus?.state == .stopped { cloudflareTunnelStatus = nil }
        }
        catch { cloudflareTunnelError = error.localizedDescription }
    }

    func refreshCloudflareTunnelStatus() async {
        guard !isSettingsFixture, !cloudflareTunnelInFlight, let client else { return }
        do {
            cloudflareTunnelStatus = try await client.cloudflareTunnelStatus()
            cloudflareTunnelError = cloudflareTunnelStatus?.state == .failed ? "The tunnel stopped unexpectedly. Start it again to create a new link." : nil
        } catch {
            cloudflareTunnelError = error.localizedDescription
        }
    }

    func copyCloudflareTunnelURL() {
        guard let value = cloudflareTunnelStatus?.publicURL else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
    }

    func openProjectRoute(_ route: RouteIntent) {
        guard let url = projectRouteURL(route) else { return }
        NSWorkspace.shared.open(url)
    }

func projectRouteURL(_ route: RouteIntent) -> URL? {
        let scheme = route.route.tls == .local ? "https" : "http"
        return URL(string: "\(scheme)://\(route.route.hostname)")
    }

    func copyProjectRouteURL(_ route: RouteIntent) {
        guard let url = projectRouteURL(route) else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    func localProxyRoute(_ proxy: LocalProxyWire) -> RouteIntent? {
        configuredRoutes?.first { $0.route.id.description == proxy.routeID }
    }

    func addLocalProxy(hostname: String, upstreamURL: String) async {
        do {
            guard let client else { throw CoreClientError.coreUnavailable }
            _ = try await client.localProxyAdd(hostname: hostname, upstreamURL: upstreamURL)
            await refresh()
        } catch {
            localProxiesError = error.localizedDescription
        }
    }

    func removeLocalProxy(hostname: String) async {
        do {
            guard let client else { throw CoreClientError.coreUnavailable }
            _ = try await client.localProxyRemove(hostname: hostname)
            await refresh()
        } catch {
            localProxiesError = error.localizedDescription
        }
    }
}
