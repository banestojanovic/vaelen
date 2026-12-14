import Foundation
import Observation
import VaelenCore

public protocol ManagedLogsClient: Sendable {
    func catalog() async throws -> [CoreLogEntry]
    func tail(id: String, lines: Int) async throws -> CoreLogTail
    func projects() async throws -> [ProjectWire]
    func projectSources(projectPath: String) async throws -> [CoreLogEntry]
    func projectSource(projectPath: String, relativePath: String) async throws -> CoreLogEntry
    func projectTail(projectPath: String, relativePath: String, lines: Int) async throws -> CoreLogTail
    func follow(id: String, lines: Int, cursor: CoreLogCursor?) async throws -> CoreLogTail
    func projectFollow(projectPath: String, relativePath: String, lines: Int, cursor: CoreLogCursor?) async throws -> CoreLogTail
}

public extension ManagedLogsClient {
    func projects() async throws -> [ProjectWire] { [] }
    func projectSources(projectPath: String) async throws -> [CoreLogEntry] { [] }
    func projectSource(projectPath: String, relativePath: String) async throws -> CoreLogEntry { throw CoreClientError.invalidResponse }
    func projectTail(projectPath: String, relativePath: String, lines: Int) async throws -> CoreLogTail { try await tail(id: relativePath, lines: lines) }
    func follow(id: String, lines: Int, cursor: CoreLogCursor?) async throws -> CoreLogTail { try await tail(id: id, lines: lines) }
    func projectFollow(projectPath: String, relativePath: String, lines: Int, cursor: CoreLogCursor?) async throws -> CoreLogTail { try await projectTail(projectPath: projectPath, relativePath: relativePath, lines: lines) }
}

public struct CoreManagedLogsClient: ManagedLogsClient {
    private let makeClient: @Sendable () -> VaelenCoreClient

    public init() {
        makeClient = {
            VaelenCoreClient(
                transport: UnixSocketTransport(path: CoreEndpointPaths().socketPath),
                identity: ClientIdentity(name: "Vaelen.app.logs", version: VaelenBuildInfo.version, schemaCompatibilityVersion: VaelenBuildInfo.schemaCompatibilityVersion, buildIdentity: VaelenBuildInfo.buildIdentity)
            )
        }
    }

    public func catalog() async throws -> [CoreLogEntry] {
        try await withClient { try await $0.logsCatalog() }
    }

    public func tail(id: String, lines: Int) async throws -> CoreLogTail {
        try await withClient { try await $0.logsTail(id: id, lines: lines) }
    }

    public func projects() async throws -> [ProjectWire] {
        try await withClient { try await $0.projectList() }
    }

    public func projectSources(projectPath: String) async throws -> [CoreLogEntry] {
        try await withClient { try await $0.logsProjectSources(projectPath: projectPath) }
    }

    public func projectSource(projectPath: String, relativePath: String) async throws -> CoreLogEntry {
        try await withClient { try await $0.logsProjectSource(projectPath: projectPath, relativePath: relativePath) }
    }

    public func projectTail(projectPath: String, relativePath: String, lines: Int) async throws -> CoreLogTail {
        try await withClient { try await $0.logsProjectTail(projectPath: projectPath, relativePath: relativePath, lines: lines) }
    }

    public func follow(id: String, lines: Int, cursor: CoreLogCursor?) async throws -> CoreLogTail {
        try await withClient { try await $0.logsFollow(id: id, lines: lines, cursor: cursor) }
    }

    public func projectFollow(projectPath: String, relativePath: String, lines: Int, cursor: CoreLogCursor?) async throws -> CoreLogTail {
        try await withClient { try await $0.logsProjectFollow(projectPath: projectPath, relativePath: relativePath, lines: lines, cursor: cursor) }
    }

    private func withClient<T: Sendable>(_ operation: (VaelenCoreClient) async throws -> T) async throws -> T {
        let client = makeClient()
        do {
            try await client.connect()
            let result = try await operation(client)
            await client.disconnect()
            return result
        } catch {
            await client.disconnect()
            throw error
        }
    }
}

public enum ManagedLogCatalogState: Equatable, Sendable {
    case idle
    case loading
    case loaded
    case disconnected
    case failed(String)
}

public enum ManagedLogContentState: Equatable, Sendable {
    case idle
    case loading
    case empty
    case text(String, truncated: Bool, linesReturned: Int)
    case missing
    case unreadable
    case unsafePath
    case disconnected
    case failed(String)
    case removedFromCatalog(String)
}

public struct ManagedLogEvent: Identifiable, Equatable, Sendable {
    public let id: Int
    public let timestamp: String?
    public let level: String?
    public let message: String
    public let stackTrace: String?
    public let raw: String
    public var isParsed: Bool { level != nil }
}

@MainActor @Observable
public final class ManagedLogViewerModel {
    public static let lineChoices = [50, 100, 500]

    public private(set) var catalog: [CoreLogEntry] = []
    public private(set) var catalogState: ManagedLogCatalogState = .idle
    public private(set) var selectedID: String?
    public private(set) var lineCount = 100
    public private(set) var content: ManagedLogContentState = .idle
    public private(set) var projects: [ProjectWire] = []
    public private(set) var selectedProjectPath: String?
    public var searchText = ""
    public private(set) var isFollowing = false
    public var initiallyExpandedFirstEvent = false
    public var fixturePreselectProjectPath: String?

    private let client: any ManagedLogsClient
    private var catalogRevision = 0
    private var tailRevision = 0
    private var additionalProjectSources: [String: [CoreLogEntry]] = [:]
    private var readCursor: CoreLogCursor?

    public init(client: any ManagedLogsClient) {
        self.client = client
    }

    public var selectedLog: CoreLogEntry? {
        guard let selectedID else { return nil }
        return catalog.first { $0.id == selectedID }
    }

    public var selectedProject: ProjectWire? {
        guard let selectedProjectPath else { return nil }
        return projects.first { $0.path == selectedProjectPath }
    }

    public var copyText: String? {
        guard case .text(let text, _, _) = content else { return nil }
        return text
    }

    public var filteredText: String? {
        guard let copyText else { return nil }
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return copyText }
        if selectedLog?.projectPath != nil {
            return visibleEvents.map(\.raw).joined(separator: "\n")
        }
        return copyText.components(separatedBy: .newlines).filter { $0.localizedCaseInsensitiveContains(query) }.joined(separator: "\n")
    }

    public var visibleEvents: [ManagedLogEvent] {
        guard let copyText, selectedLog?.projectPath != nil else { return [] }
        let events = parseLaravelEvents(copyText)
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return events }
        return events.filter { event in
            [event.timestamp, event.level, event.message, event.stackTrace, event.raw]
                .compactMap { $0 }
                .contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    public func setFollowing(_ following: Bool) { isFollowing = following }

    public func followTick() async {
        guard isFollowing, let selectedID else { return }
        tailRevision += 1
        let revision = tailRevision
        let cursor = readCursor
        do {
            let result: CoreLogTail
            if let entry = catalog.first(where: { $0.id == selectedID }), let projectPath = entry.projectPath, let relativePath = entry.relativePath {
                result = try await client.projectFollow(projectPath: projectPath, relativePath: relativePath, lines: lineCount, cursor: cursor)
            } else {
                result = try await client.follow(id: selectedID, lines: lineCount, cursor: cursor)
            }
            guard revision == tailRevision, selectedID == self.selectedID else { return }
            readCursor = result.cursor
            if result.reset || cursor == nil {
                content = result.text.isEmpty ? .empty : .text(result.text, truncated: result.truncated, linesReturned: result.linesReturned)
                return
            }
            guard !result.text.isEmpty else { return }
            guard case .text(let current, let wasTruncated, _) = content else {
                content = .text(result.text, truncated: result.truncated, linesReturned: result.linesReturned)
                return
            }
            let bounded = boundedFollowText(current + result.text)
            content = .text(bounded.text, truncated: wasTruncated || result.truncated || bounded.truncated, linesReturned: bounded.lineCount)
        } catch {
            guard revision == tailRevision, selectedID == self.selectedID else { return }
            content = contentFailureState(error)
        }
    }

    public func refresh() async {
        catalogRevision += 1
        tailRevision += 1
        let requestedCatalogRevision = catalogRevision
        let requestedTailRevision = tailRevision
        catalogState = .loading
        if selectedID != nil { content = .loading }

        do {
            let result = try await client.catalog()
            guard requestedCatalogRevision == catalogRevision else { return }
            projects = try await client.projects()
            guard requestedCatalogRevision == catalogRevision else { return }
            if selectedProjectPath == nil {
                selectedProjectPath = projects.first(where: { ($0.detectedFramework?.hasPrefix("Laravel") ?? false) && $0.availability == "available" })?.path
            }
            let projectEntries = try await loadProjectSources(path: selectedProjectPath)
            guard requestedCatalogRevision == catalogRevision else { return }
            catalog = result + projectEntries
            catalogState = .loaded
            guard let selectedID else { return }
            guard catalog.contains(where: { $0.id == selectedID }) else {
                self.selectedID = nil
                tailRevision += 1
                content = .removedFromCatalog(selectedID)
                return
            }
            guard requestedTailRevision == tailRevision else { return }
            await loadTail(id: selectedID, revision: requestedTailRevision)
        } catch {
            guard requestedCatalogRevision == catalogRevision else { return }
            catalogState = catalogFailureState(error)
            guard selectedID != nil, requestedTailRevision == tailRevision else { return }
            content = contentFailureState(error)
        }
    }

    public func select(id: String?) async {
        if let id, !catalog.contains(where: { $0.id == id }) { return }
        tailRevision += 1
        readCursor = nil
        let revision = tailRevision
        selectedID = id
        guard let id else { content = .idle; return }
        content = .loading
        await loadTail(id: id, revision: revision)
    }

    public func selectProject(path: String?) async {
        guard path == nil || projects.contains(where: { $0.path == path && $0.availability == "available" }) else { return }
        guard selectedProjectPath != path else { return }
        selectedProjectPath = path
        catalogRevision += 1
        tailRevision += 1
        let revision = catalogRevision
        do {
            let managed = try await client.catalog()
            let projectEntries = try await loadProjectSources(path: path)
            guard revision == catalogRevision else { return }
            catalog = managed + projectEntries
            if let selectedID, !catalog.contains(where: { $0.id == selectedID }) {
                self.selectedID = nil
                readCursor = nil
                content = .idle
            }
        } catch {
            guard revision == catalogRevision else { return }
            catalogState = catalogFailureState(error)
        }
    }

    public func addProjectSource(relativePath: String) async throws {
        guard let selectedProjectPath else { throw CoreClientError.invalidResponse }
        let entry = try await client.projectSource(projectPath: selectedProjectPath, relativePath: relativePath)
        var sources = additionalProjectSources[selectedProjectPath, default: []]
        sources.removeAll { $0.relativePath == entry.relativePath }
        sources.append(entry)
        additionalProjectSources[selectedProjectPath] = sources
        if !catalog.contains(where: { $0.id == entry.id }) { catalog.append(entry) }
    }

    public func selectLineCount(_ value: Int) async {
        guard Self.lineChoices.contains(value), lineCount != value else { return }
        lineCount = value
        guard let selectedID else { return }
        tailRevision += 1
        let revision = tailRevision
        content = .loading
        await loadTail(id: selectedID, revision: revision)
    }

    public func invalidatePendingReads() {
        catalogRevision += 1
        tailRevision += 1
        if catalogState == .loading { catalogState = .idle }
        if content == .loading { content = .idle }
    }

    private func loadTail(id: String, revision: Int) async {
        do {
            let result: CoreLogTail
            if let entry = catalog.first(where: { $0.id == id }), let projectPath = entry.projectPath, let relativePath = entry.relativePath {
                result = try await client.projectTail(projectPath: projectPath, relativePath: relativePath, lines: lineCount)
            } else {
                result = try await client.tail(id: id, lines: lineCount)
            }
            guard revision == tailRevision, selectedID == id else { return }
            readCursor = result.cursor
            content = result.text.isEmpty
                ? .empty
                : .text(result.text, truncated: result.truncated, linesReturned: result.linesReturned)
        } catch {
            guard revision == tailRevision, selectedID == id else { return }
            content = contentFailureState(error)
        }
    }

    private func boundedFollowText(_ text: String) -> (text: String, truncated: Bool, lineCount: Int) {
        let bytes = Array(text.utf8)
        guard bytes.count > CoreLogCatalog.maxTailBytes else {
            return (text, false, text.split(separator: "\n", omittingEmptySubsequences: true).count)
        }
        var suffix = Array(bytes.suffix(CoreLogCatalog.maxTailBytes))
        if let newline = suffix.firstIndex(of: 10) { suffix.removeFirst(newline + 1) }
        let bounded = String(decoding: suffix, as: UTF8.self)
        return (bounded, true, bounded.split(separator: "\n", omittingEmptySubsequences: true).count)
    }

    private func loadProjectSources(path: String?) async throws -> [CoreLogEntry] {
        guard let path else { return [] }
        let discovered = try await client.projectSources(projectPath: path)
        var entries = discovered
        for additional in additionalProjectSources[path, default: []] where !entries.contains(where: { $0.id == additional.id }) {
            entries.append(additional)
        }
        return entries
    }

    private func jsonLogFields(_ line: String) -> (timestamp: String?, level: String?, message: String)? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("{"), let data = trimmed.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        func stringValue(_ keys: [String]) -> String? {
            for key in keys {
                if let value = object[key] as? String, !value.isEmpty { return value }
                if let value = object[key] as? NSNumber { return value.stringValue }
            }
            return nil
        }
        guard let message = stringValue(["message", "msg", "event"]) else { return nil }
        return (stringValue(["timestamp", "time", "ts", "datetime"]), stringValue(["level", "severity"])?.uppercased(), message)
    }

    private func parseLaravelEvents(_ text: String) -> [ManagedLogEvent] {
        let pattern = #"^\[([^\]]+)\]\s+[^\s]+\.(EMERGENCY|ALERT|CRITICAL|ERROR|WARNING|NOTICE|INFO|DEBUG):\s?(.*)$"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        var groups = [[String]]()
        var current = [String]()
        for line in text.components(separatedBy: "\n") {
            let range = NSRange(line.startIndex..<line.endIndex, in: line)
            let startsEvent = expression.firstMatch(in: line, range: range) != nil || jsonLogFields(line) != nil
            let isContinuation = line.isEmpty || line.first?.isWhitespace == true || line.hasPrefix("#") || line.hasPrefix("Next ") || line.hasPrefix("Stack trace:") || line.hasPrefix("[stacktrace]") || line == "\"}"
            if (startsEvent || (!current.isEmpty && !isContinuation)), !current.isEmpty {
                groups.append(current)
                current = []
            }
            current.append(line)
        }
        if !current.isEmpty { groups.append(current) }
        return groups.enumerated().map { index, lines in
            let raw = lines.joined(separator: "\n")
            let first = lines.first ?? ""
            if let fields = jsonLogFields(first) {
                let continuation = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)
                return ManagedLogEvent(id: index, timestamp: fields.timestamp, level: fields.level, message: fields.message, stackTrace: continuation.isEmpty ? nil : continuation, raw: raw)
            }
            let range = NSRange(first.startIndex..<first.endIndex, in: first)
            guard let match = expression.firstMatch(in: first, range: range),
                  let timestampRange = Range(match.range(at: 1), in: first),
                  let levelRange = Range(match.range(at: 2), in: first),
                  let messageRange = Range(match.range(at: 3), in: first) else {
                return ManagedLogEvent(id: index, timestamp: nil, level: nil, message: raw, stackTrace: nil, raw: raw)
            }
            let continuation = lines.dropFirst().joined(separator: "\n").trimmingCharacters(in: .newlines)
            return ManagedLogEvent(id: index, timestamp: String(first[timestampRange]), level: String(first[levelRange]), message: String(first[messageRange]), stackTrace: continuation.isEmpty ? nil : continuation, raw: raw)
        }
    }

    private func catalogFailureState(_ error: Error) -> ManagedLogCatalogState {
        if isDisconnected(error) { return .disconnected }
        return .failed(error.localizedDescription)
    }

    private func contentFailureState(_ error: Error) -> ManagedLogContentState {
        if isDisconnected(error) { return .disconnected }
        guard let clientError = error as? CoreClientError else { return .failed(error.localizedDescription) }
        switch clientError {
        case .remote(let payload):
            switch payload.code {
            case .logMissing: return .missing
            case .logUnreadable: return .unreadable
            case .logUnsafePath: return .unsafePath
            default: return .failed(payload.message)
            }
        default:
            return .failed(error.localizedDescription)
        }
    }

    private func isDisconnected(_ error: Error) -> Bool {
        if let clientError = error as? CoreClientError, case .coreUnavailable = clientError { return true }
        if let transportError = error as? CoreTransportError {
            switch transportError {
            case .unavailable, .notConnected: return true
            default: return false
            }
        }
        return false
    }
}
