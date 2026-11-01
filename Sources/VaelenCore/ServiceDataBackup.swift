import Foundation
import CryptoKit
import Darwin

public enum ServiceDataBackupError: Error, Equatable, Sendable, LocalizedError {
    case invalidPath(String), unsupportedFormat(Int), invalidBundle(String), existingDestination, unsafeEntry(String), identityMismatch, targetChanged, missingTarget
    public var errorDescription: String? {
        switch self {
        case .invalidPath(let path): "The backup path is invalid: \(path)"
        case .unsupportedFormat(let version): "Service data bundle format version \(version) is unsupported."
        case .invalidBundle(let reason): "The service data bundle is invalid: \(reason)"
        case .existingDestination: "The backup destination already exists; existing data was preserved."
        case .unsafeEntry(let path): "The service data contains an unsupported or unsafe entry: \(path)"
        case .identityMismatch: "The service data bundle does not match this instance and package."
        case .targetChanged: "The service data changed since restore preview; request a new preview."
        case .missingTarget: "The registered service data directory is missing."
        }
    }
}

public struct ServiceDataBackupFile: Codable, Equatable, Sendable {
    public let path: String
    public let bytes: UInt64
    public let sha256: String
    public let permissions: UInt16
    public init(path: String, bytes: UInt64, sha256: String, permissions: UInt16) { self.path = path; self.bytes = bytes; self.sha256 = sha256; self.permissions = permissions }
}

public struct ServiceDataBackupDirectory: Codable, Equatable, Sendable {
    public let path: String
    public let permissions: UInt16
    public init(path: String, permissions: UInt16) { self.path = path; self.permissions = permissions }
}

public struct ServiceDataBackupManifest: Codable, Equatable, Sendable {
    public let formatVersion: Int
    public let engine: String
    public let instance: String
    public let packageIdentifier: String
    public let createdAt: Date
    public let dataDirectoryPermissions: UInt16
    public let files: [ServiceDataBackupFile]
    public let directories: [ServiceDataBackupDirectory]
    public init(engine: String, instance: String, packageIdentifier: String, createdAt: Date = Date(), dataDirectoryPermissions: UInt16, files: [ServiceDataBackupFile], directories: [ServiceDataBackupDirectory]) {
        self.formatVersion = 1; self.engine = engine; self.instance = instance; self.packageIdentifier = packageIdentifier; self.createdAt = createdAt; self.dataDirectoryPermissions = dataDirectoryPermissions
        self.files = files.sorted { $0.path < $1.path }; self.directories = directories.sorted { $0.path < $1.path }
    }
}

public struct ServiceDataBackupInspection: Codable, Equatable, Sendable {
    public let manifest: ServiceDataBackupManifest
    public let bundleSHA256: String
    public let dataTreeSHA256: String
    public init(manifest: ServiceDataBackupManifest, bundleSHA256: String, dataTreeSHA256: String) { self.manifest = manifest; self.bundleSHA256 = bundleSHA256; self.dataTreeSHA256 = dataTreeSHA256 }
}

public enum ServiceDataBackupStore {
    public static let chunkSize = 1024 * 1024
    private static var manager: FileManager { FileManager() }

    public static func create(from source: URL, at destination: URL, engine: String, instance: String, packageIdentifier: String) throws -> ServiceDataBackupInspection {
        try create(from: source, at: destination, engine: engine, instance: instance, packageIdentifier: packageIdentifier, onFileCreated: nil)
    }

    static func create(from source: URL, at destination: URL, engine: String, instance: String, packageIdentifier: String, onFileCreated: ((URL) -> Void)?) throws -> ServiceDataBackupInspection {
        let target = destination.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(destination.lastPathComponent, isDirectory: true)
        guard !existsAtPathIncludingBrokenSymlink(target) else { throw ServiceDataBackupError.existingDestination }
        let parent = target.deletingLastPathComponent()
        let sourceInfo = try fileInfo(source)
        guard sourceInfo.isDirectory, !pathsOverlap(source.resolvingSymlinksInPath().standardizedFileURL.path, target.path) else { throw ServiceDataBackupError.invalidPath("source and destination overlap") }
        let sourceDigestBefore = try digestTree(source)
        let staging = parent.appendingPathComponent(".\(target.lastPathComponent).staging-\(UUID().uuidString)", isDirectory: true)
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: NSNumber(value: 0o700)])
        try manager.createDirectory(at: staging.appendingPathComponent("data", isDirectory: true), withIntermediateDirectories: false, attributes: [.posixPermissions: NSNumber(value: 0o700)])
        do {
            let sourceRootInfo = sourceInfo
            var files: [ServiceDataBackupFile] = []
            var directories: [ServiceDataBackupDirectory] = []
            for entry in try inventory(source) {
                let sourceURL = source.appendingPathComponent(entry.path)
                let targetURL = staging.appendingPathComponent("data/\(entry.path)")
                if entry.isDirectory {
                    try manager.createDirectory(at: targetURL, withIntermediateDirectories: true)
                    directories.append(.init(path: entry.path, permissions: entry.permissions))
                } else {
                    try manager.createDirectory(at: targetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
                    let (size, digest) = try copyAndHash(from: sourceURL, to: targetURL, onFileCreated: onFileCreated)
                    try manager.setAttributes([.posixPermissions: NSNumber(value: entry.permissions)], ofItemAtPath: targetURL.path)
                    files.append(.init(path: entry.path, bytes: size, sha256: digest, permissions: entry.permissions))
                }
            }
            guard try digestTree(source) == sourceDigestBefore else { throw ServiceDataBackupError.targetChanged }
            for directory in directories.sorted(by: { $0.path.split(separator: "/").count > $1.path.split(separator: "/").count }) {
                try manager.setAttributes([.posixPermissions: NSNumber(value: directory.permissions)], ofItemAtPath: staging.appendingPathComponent("data/\(directory.path)").path)
            }
            let manifest = ServiceDataBackupManifest(engine: engine, instance: instance, packageIdentifier: packageIdentifier, dataDirectoryPermissions: sourceRootInfo.permissions, files: files, directories: directories)
            try manager.setAttributes([.posixPermissions: NSNumber(value: sourceRootInfo.permissions)], ofItemAtPath: staging.appendingPathComponent("data").path)
            guard try digestTree(staging.appendingPathComponent("data", isDirectory: true)) == sourceDigestBefore else { throw ServiceDataBackupError.targetChanged }
            let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]; encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(manifest).write(to: staging.appendingPathComponent("manifest.json"), options: .atomic)
            _ = try verify(staging)
            try manager.moveItem(at: staging, to: target)
            return try inspect(target)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    public static func inspect(_ bundle: URL) throws -> ServiceDataBackupInspection {
        try verify(bundle)
    }

    @discardableResult public static func verify(_ bundle: URL) throws -> ServiceDataBackupInspection {
        let rootInfo = try fileInfo(bundle)
        guard rootInfo.isDirectory else { throw ServiceDataBackupError.invalidBundle("root is not a directory") }
        let manifestURL = bundle.appendingPathComponent("manifest.json")
        let dataTreeDigest = try digestTree(bundle.appendingPathComponent("data", isDirectory: true))
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let manifest: ServiceDataBackupManifest
        do { manifest = try decoder.decode(ServiceDataBackupManifest.self, from: Data(contentsOf: manifestURL)) }
        catch { throw ServiceDataBackupError.invalidBundle("manifest cannot be decoded") }
        guard manifest.formatVersion == 1 else { throw ServiceDataBackupError.unsupportedFormat(manifest.formatVersion) }
        guard !manifest.engine.isEmpty, !manifest.instance.isEmpty, !manifest.packageIdentifier.isEmpty else { throw ServiceDataBackupError.invalidBundle("identity fields are empty") }
        try validateUniquePaths(manifest.files.map(\.path) + manifest.directories.map(\.path))
        let expected = Set(manifest.files.map { "data/\($0.path)" } + manifest.directories.map { "data/\($0.path)" } + ["manifest.json", "data"])
        var actual: Set<String> = []
        for entry in try inventory(bundle) {
            if entry.path == "manifest.json" { actual.insert(entry.path) }
            else { actual.insert(entry.path) }
        }
        guard actual == expected else { throw ServiceDataBackupError.invalidBundle("content inventory differs from manifest") }
        let dataInfo = try fileInfo(bundle.appendingPathComponent("data", isDirectory: true))
            guard dataInfo.isDirectory, dataInfo.permissions == manifest.dataDirectoryPermissions else { throw ServiceDataBackupError.invalidBundle("data root permissions differ") }
            for directory in manifest.directories {
            let info = try fileInfo(bundle.appendingPathComponent("data/\(directory.path)"))
            guard info.isDirectory, info.permissions == directory.permissions else { throw ServiceDataBackupError.invalidBundle("directory metadata differs for \(directory.path)") }
        }
        for file in manifest.files {
            try validateRelativePath(file.path)
            let (size, digest) = try hashFile(bundle.appendingPathComponent("data/\(file.path)"))
            let info = try fileInfo(bundle.appendingPathComponent("data/\(file.path)"))
            guard size == file.bytes, digest == file.sha256.lowercased(), info.permissions == file.permissions else { throw ServiceDataBackupError.invalidBundle("file metadata differs for \(file.path)") }
        }
        return .init(manifest: manifest, bundleSHA256: try hashManifestAndInventory(manifestURL: manifestURL, entries: manifest.files), dataTreeSHA256: dataTreeDigest)
    }

    public static func restoreData(from bundle: URL, to staging: URL, expectedEngine: String, expectedInstance: String, expectedPackage: String) throws -> ServiceDataBackupInspection {
        try restoreData(from: bundle, to: staging, expectedEngine: expectedEngine, expectedInstance: expectedInstance, expectedPackage: expectedPackage, onFileCreated: nil)
    }

    static func restoreData(from bundle: URL, to staging: URL, expectedEngine: String, expectedInstance: String, expectedPackage: String, onFileCreated: ((URL) -> Void)?) throws -> ServiceDataBackupInspection {
        let inspection = try verify(bundle)
        let manifest = inspection.manifest
        let bundleDataPath = bundle.appendingPathComponent("data", isDirectory: true)
        let expectedDataDigest = inspection.dataTreeSHA256
        guard manifest.engine == expectedEngine, manifest.instance == expectedInstance, manifest.packageIdentifier == expectedPackage else { throw ServiceDataBackupError.identityMismatch }
        let resolvedBundle = bundle.resolvingSymlinksInPath().standardizedFileURL.path
        let resolvedStaging = staging.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(staging.lastPathComponent).standardizedFileURL.path
        guard !pathsOverlap(resolvedBundle, resolvedStaging) else { throw ServiceDataBackupError.invalidPath("bundle and restore staging overlap") }
        guard !manager.fileExists(atPath: staging.path) else { throw ServiceDataBackupError.existingDestination }
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: NSNumber(value: 0o700)])
        do {
            let dataInfo = try fileInfo(bundle.appendingPathComponent("data", isDirectory: true))
            guard dataInfo.isDirectory, dataInfo.permissions == manifest.dataDirectoryPermissions else { throw ServiceDataBackupError.invalidBundle("data root permissions differ") }
            for directory in manifest.directories {
                try manager.createDirectory(at: staging.appendingPathComponent(directory.path), withIntermediateDirectories: true)
            }
            for file in manifest.files {
                let target = staging.appendingPathComponent(file.path)
                try manager.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                _ = try copyAndHash(from: bundle.appendingPathComponent("data/\(file.path)"), to: target, onFileCreated: onFileCreated)
                try manager.setAttributes([.posixPermissions: NSNumber(value: file.permissions)], ofItemAtPath: target.path)
            }
            for directory in manifest.directories.sorted(by: { $0.path.split(separator: "/").count > $1.path.split(separator: "/").count }) {
                try manager.setAttributes([.posixPermissions: NSNumber(value: directory.permissions)], ofItemAtPath: staging.appendingPathComponent(directory.path).path)
            }
            try manager.setAttributes([.posixPermissions: NSNumber(value: manifest.dataDirectoryPermissions)], ofItemAtPath: staging.path)
            guard try digestTree(staging) == expectedDataDigest, try digestTree(bundleDataPath) == expectedDataDigest else { throw ServiceDataBackupError.invalidBundle("restore staging differs from verified bundle data") }
            return inspection
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    public static func digestTree(_ root: URL) throws -> String {
        let rootInfo = try fileInfo(root)
        guard rootInfo.isDirectory else { throw ServiceDataBackupError.invalidPath(root.path) }
        let entries = try inventory(root)
        var hasher = SHA256()
        hasher.update(data: Data(".".utf8)); hasher.update(data: withUnsafeBytes(of: rootInfo.permissions.bigEndian, Array.init))
        for item in entries {
            hasher.update(data: Data(item.path.utf8)); hasher.update(data: Data([0]))
            hasher.update(data: withUnsafeBytes(of: item.permissions.bigEndian, Array.init))
            if item.isDirectory { hasher.update(data: Data("d".utf8)) }
            else {
                let (_, digest) = try hashFile(root.appendingPathComponent(item.path))
                hasher.update(data: Data(digest.utf8))
            }
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func digestFile(_ file: URL) throws -> String {
        try hashFile(file).1
    }

    public static func copyFile(from source: URL, to destination: URL) throws -> String {
        _ = try fileInfo(source)
        _ = try fileInfo(destination.deletingLastPathComponent())
        let digest = try copyAndHash(from: source, to: destination).1
        let output = try FileHandle(forWritingTo: destination)
        try output.synchronize()
        try output.close()
        let directoryDescriptor = open(destination.deletingLastPathComponent().path, O_RDONLY)
        guard directoryDescriptor >= 0 else { throw ServiceDataBackupError.invalidPath(destination.deletingLastPathComponent().path) }
        let syncResult = fsync(directoryDescriptor)
        close(directoryDescriptor)
        guard syncResult == 0 else { throw ServiceDataBackupError.invalidPath(destination.deletingLastPathComponent().path) }
        return digest
    }

    private struct Entry { let path: String; let isDirectory: Bool; let permissions: UInt16 }
    private struct FileInfo { let isDirectory: Bool; let permissions: UInt16 }

    private static func inventory(_ root: URL) throws -> [Entry] {
        var result: [Entry] = []
        var enumerationError: Error?
        guard let enumerator = manager.enumerator(at: root, includingPropertiesForKeys: nil, options: [], errorHandler: { _, error in
            enumerationError = error
            return false
        }) else { throw ServiceDataBackupError.invalidPath(root.path) }
        let resolvedRoot = root.resolvingSymlinksInPath().standardizedFileURL.path
        while let url = enumerator.nextObject() as? URL {
            let info = try fileInfo(url)
            let resolvedPath = url.resolvingSymlinksInPath().standardizedFileURL.path
            guard resolvedPath.hasPrefix(resolvedRoot.hasSuffix("/") ? resolvedRoot : resolvedRoot + "/") else { throw ServiceDataBackupError.unsafeEntry(url.path) }
            let path = String(resolvedPath.dropFirst(resolvedRoot.count + 1))
            try validateRelativePath(path)
            result.append(Entry(path: path, isDirectory: info.isDirectory, permissions: info.permissions))
        }
        if let enumerationError { throw enumerationError }
        return result.sorted { $0.path < $1.path }
    }

    private static func pathsOverlap(_ left: String, _ right: String) -> Bool {
        left == right || left.hasPrefix(right.hasSuffix("/") ? right : right + "/") || right.hasPrefix(left.hasSuffix("/") ? left : left + "/")
    }

    private static func existsAtPathIncludingBrokenSymlink(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    private static func fileInfo(_ url: URL) throws -> FileInfo {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw ServiceDataBackupError.invalidPath(url.path) }
        let type = info.st_mode & S_IFMT
        guard type == S_IFDIR || type == S_IFREG else { throw ServiceDataBackupError.unsafeEntry(url.path) }
        return FileInfo(isDirectory: type == S_IFDIR, permissions: UInt16(info.st_mode & 0o7777))
    }

    private static func validateUniquePaths(_ paths: [String]) throws {
        var seen = Set<String>()
        for path in paths { try validateRelativePath(path); guard seen.insert(path).inserted else { throw ServiceDataBackupError.invalidBundle("duplicate path \(path)") } }
    }

    private static func validateRelativePath(_ path: String) throws {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !path.contains("\\"), !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains), !parts.contains("."), !parts.contains(".."), !parts.contains("") else { throw ServiceDataBackupError.unsafeEntry(path) }
    }

    private static func hashFile(_ source: URL) throws -> (UInt64, String) {
        let info = try fileInfo(source)
        guard !info.isDirectory else { throw ServiceDataBackupError.unsafeEntry(source.path) }
        let handle = try FileHandle(forReadingFrom: source); defer { try? handle.close() }
        var hasher = SHA256(); var size: UInt64 = 0
        while true { let data = try handle.read(upToCount: chunkSize) ?? Data(); if data.isEmpty { break }; size += UInt64(data.count); hasher.update(data: data) }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func copyAndHash(from source: URL, to destination: URL, onFileCreated: ((URL) -> Void)? = nil) throws -> (UInt64, String) {
        let input = try FileHandle(forReadingFrom: source); defer { try? input.close() }
        let descriptor = open(destination.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
        guard descriptor >= 0 else { throw ServiceDataBackupError.invalidPath(destination.path) }
        close(descriptor)
        onFileCreated?(destination)
        let output = try FileHandle(forWritingTo: destination); defer { try? output.close() }
        var hasher = SHA256(); var size: UInt64 = 0
        while true { let data = try input.read(upToCount: chunkSize) ?? Data(); if data.isEmpty { break }; try output.write(contentsOf: data); hasher.update(data: data); size += UInt64(data.count) }
        return (size, hasher.finalize().map { String(format: "%02x", $0) }.joined())
    }

    private static func hashManifestAndInventory(manifestURL: URL, entries: [ServiceDataBackupFile]) throws -> String {
        var hasher = SHA256(); hasher.update(data: try Data(contentsOf: manifestURL))
        for file in entries { hasher.update(data: Data(file.path.utf8)); hasher.update(data: Data(file.sha256.utf8)) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
