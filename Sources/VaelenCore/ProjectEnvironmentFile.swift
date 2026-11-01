import Foundation
import CryptoKit
import Darwin

public enum ProjectEnvironmentFileAction: String, Codable, Sendable {
    case inspect
    case save
}

public struct ProjectEnvironmentFileRequest: Codable, Equatable, Sendable {
    public let selector: String
    public let workingDirectory: String
    public let fileAction: ProjectEnvironmentFileAction
    public let contents: String?
    public let confirmed: Bool
    public let expectedRevision: String?

    public init(selector: String, workingDirectory: String, fileAction: ProjectEnvironmentFileAction = .inspect, contents: String? = nil, confirmed: Bool = false, expectedRevision: String? = nil) {
        self.selector = selector
        self.workingDirectory = workingDirectory
        self.fileAction = fileAction
        self.contents = contents
        self.confirmed = confirmed
        self.expectedRevision = expectedRevision
    }
}

public struct ProjectEnvironmentFileSnapshot: Codable, Equatable, Sendable {
    public let projectName: String
    public let projectPath: String
    public let contents: String
    public let exampleContents: String?
    public let revision: String

    public init(projectName: String, projectPath: String, contents: String, exampleContents: String?, revision: String) {
        self.projectName = projectName
        self.projectPath = projectPath
        self.contents = contents
        self.exampleContents = exampleContents
        self.revision = revision
    }
}

public enum ProjectEnvironmentFileError: Error, Equatable, Sendable, LocalizedError {
    case missing
    case unsafe
    case tooLarge
    case changed
    case confirmationRequired
    case writeFailed

    public var errorDescription: String? {
        switch self {
        case .missing: "This project has no .env file."
        case .unsafe: "The project .env file is unreadable or unsafe to edit."
        case .tooLarge: "The project .env file is larger than 2 MB."
        case .changed: "The project .env file changed. Reload it before saving."
        case .confirmationRequired: "Saving project environment changes requires confirmation and a current revision."
        case .writeFailed: "The project .env file could not be updated."
        }
    }
}

public struct ProjectEnvironmentFileResult: Codable, Equatable, Sendable {
    public let fileSnapshot: ProjectEnvironmentFileSnapshot

    public init(fileSnapshot: ProjectEnvironmentFileSnapshot) {
        self.fileSnapshot = fileSnapshot
    }
}

public struct ProjectEnvironmentFileStore: Sendable {
    public static let maximumBytes = 2_097_152

    public init() {}

    public func inspect(projectRoot: URL, projectName: String) throws -> ProjectEnvironmentFileSnapshot {
        let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let file = root.appendingPathComponent(".env")
        let contents = try read(file, root: root)
        let exampleURL = root.appendingPathComponent(".env.example")
        let exampleContents = try? read(exampleURL, root: root)
        return ProjectEnvironmentFileSnapshot(projectName: projectName, projectPath: root.path, contents: contents, exampleContents: exampleContents, revision: revision(contents))
    }

    public func save(projectRoot: URL, projectName: String, contents: String, expectedRevision: String, confirmed: Bool) throws -> ProjectEnvironmentFileSnapshot {
        guard confirmed else { throw ProjectEnvironmentFileError.confirmationRequired }
        guard contents.utf8.count <= Self.maximumBytes else { throw ProjectEnvironmentFileError.tooLarge }
        let root = projectRoot.standardizedFileURL.resolvingSymlinksInPath().standardizedFileURL
        let file = root.appendingPathComponent(".env")
        let coordinator = NSFileCoordinator(filePresenter: nil)
        var coordinationError: NSError?
        var result: Result<ProjectEnvironmentFileSnapshot, Error>?
        coordinator.coordinate(writingItemAt: file, options: .forReplacing, error: &coordinationError) { coordinatedFile in
            result = Result {
                let current = try read(coordinatedFile, root: root)
                guard revision(current) == expectedRevision else { throw ProjectEnvironmentFileError.changed }
                guard let data = contents.data(using: .utf8) else { throw ProjectEnvironmentFileError.writeFailed }
                let attributes = try FileManager.default.attributesOfItem(atPath: coordinatedFile.path)
                guard let permissions = attributes[.posixPermissions] as? NSNumber else { throw ProjectEnvironmentFileError.writeFailed }
                let temporary = coordinatedFile.deletingLastPathComponent().appendingPathComponent(".env.vaelen-\(UUID().uuidString).tmp")
                defer { try? FileManager.default.removeItem(at: temporary) }
                let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, mode_t(0o600))
                guard descriptor >= 0 else { throw ProjectEnvironmentFileError.writeFailed }
                var descriptorOpen = true
                defer { if descriptorOpen { close(descriptor) } }
                try write(data, to: descriptor)
                guard fchmod(descriptor, mode_t(permissions.uint16Value)) == 0 else { throw ProjectEnvironmentFileError.writeFailed }
                let closeResult = close(descriptor)
                descriptorOpen = false
                guard closeResult == 0 else { throw ProjectEnvironmentFileError.writeFailed }
                let latest = try read(coordinatedFile, root: root)
                guard revision(latest) == expectedRevision else { throw ProjectEnvironmentFileError.changed }
                _ = try FileManager.default.replaceItemAt(coordinatedFile, withItemAt: temporary)
                return try inspect(projectRoot: root, projectName: projectName)
            }
        }
        if coordinationError != nil { throw ProjectEnvironmentFileError.writeFailed }
        guard let result else { throw ProjectEnvironmentFileError.writeFailed }
        return try result.get()
    }

    private func write(_ data: Data, to descriptor: Int32) throws {
        guard !data.isEmpty else { return }
        let succeeded = data.withUnsafeBytes { bytes in
            guard let baseAddress = bytes.baseAddress else { return false }
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(descriptor, baseAddress.advanced(by: offset), bytes.count - offset)
                if count < 0, errno == EINTR { continue }
                guard count > 0 else { return false }
                offset += count
            }
            return true
        }
        guard succeeded else { throw ProjectEnvironmentFileError.writeFailed }
    }

    private func read(_ file: URL, root: URL) throws -> String {
        guard file.deletingLastPathComponent().standardizedFileURL.path == root.path else {
            throw ProjectEnvironmentFileError.unsafe
        }
        let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW)
        guard descriptor >= 0 else {
            if errno == ENOENT { throw ProjectEnvironmentFileError.missing }
            throw ProjectEnvironmentFileError.unsafe
        }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw ProjectEnvironmentFileError.unsafe }
        guard info.st_size >= 0, info.st_size <= Self.maximumBytes else { throw ProjectEnvironmentFileError.tooLarge }
        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = Darwin.read(descriptor, &buffer, buffer.count)
            if count == 0 { break }
            guard count > 0 else { throw ProjectEnvironmentFileError.unsafe }
            data.append(contentsOf: buffer.prefix(count))
            guard data.count <= Self.maximumBytes else { throw ProjectEnvironmentFileError.tooLarge }
        }
        guard let contents = String(data: data, encoding: .utf8) else { throw ProjectEnvironmentFileError.unsafe }
        return contents
    }

    private func revision(_ contents: String) -> String {
        SHA256.hash(data: Data(contents.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
