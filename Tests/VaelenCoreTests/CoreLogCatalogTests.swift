import Foundation
import Darwin
import XCTest
@testable import VaelenCore

final class CoreLogCatalogTests: XCTestCase {
    func testCatalogDistinguishesMissingEmptyAndAvailableWithoutCreatingFiles() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("core-logs-\(UUID())", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.caddyLogsDirectoryURL, withIntermediateDirectories: true)
        try Data().write(to: layout.caddyLogsDirectoryURL.appendingPathComponent("caddy.log"))
        let before = try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted()
        let catalog = CoreLogCatalog(layout: layout)
        let results = Dictionary(uniqueKeysWithValues: catalog.list().map { ($0.id, $0) })
        XCTAssertEqual(results["caddy"]?.status, .empty)
        XCTAssertEqual(results["mysql"]?.status, .missing)
        XCTAssertEqual(results["mailpit"]?.status, .missing)
        XCTAssertEqual(results["postgresql-default"]?.status, .missing)
        XCTAssertEqual(results["valkey-default"]?.status, .missing)
        XCTAssertEqual(results["postgresql-default"]?.filePath, layout.postgresqlLogsDirectoryURL.appendingPathComponent("default.log").path)
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: root.path).sorted(), before)
        try FileManager.default.removeItem(at: root)
    }

    func testTailHonorsLineCountByteBoundAndReportsTruncation() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("core-logs-\(UUID())", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.caddyLogsDirectoryURL, withIntermediateDirectories: true)
        try Data("one\ntwo\nthree\n".utf8).write(to: layout.caddyLogsDirectoryURL.appendingPathComponent("caddy.log"))
        let catalog = CoreLogCatalog(layout: layout)
        let tail = try catalog.tail(id: "caddy", lines: 2)
        XCTAssertEqual(tail.text, "two\nthree")
        XCTAssertTrue(tail.truncated)
        XCTAssertEqual(tail.linesReturned, 2)
        XCTAssertThrowsError(try catalog.tail(id: "../../outside", lines: 1)) { XCTAssertEqual($0 as? CoreLogError, .unknownLog("../../outside")) }
        XCTAssertThrowsError(try catalog.tail(id: "caddy", lines: 0)) { XCTAssertEqual($0 as? CoreLogError, .invalidLineCount) }
        let large = String(repeating: "x", count: CoreLogCatalog.maxTailBytes + 500) + "\nlast\n"
        try Data(large.utf8).write(to: layout.caddyLogsDirectoryURL.appendingPathComponent("caddy.log"))
        let bounded = try catalog.tail(id: "caddy", lines: 20)
        XCTAssertLessThanOrEqual(bounded.text.utf8.count, CoreLogCatalog.maxTailBytes)
        XCTAssertTrue(bounded.truncated)
        try FileManager.default.removeItem(at: root)
    }

    func testTailRejectsSymlinkOutsideOwnedLogDirectory() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("core-logs-\(UUID())", isDirectory: true)
        let outside = root.appendingPathComponent("outside.log")
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.caddyLogsDirectoryURL, withIntermediateDirectories: true)
        try Data("secret\n".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: layout.caddyLogsDirectoryURL.appendingPathComponent("caddy.log"), withDestinationURL: outside)
        XCTAssertThrowsError(try CoreLogCatalog(layout: layout).tail(id: "caddy", lines: 1)) { XCTAssertEqual($0 as? CoreLogError, .unsafePath("caddy")) }
        try FileManager.default.removeItem(at: root)
    }

    func testNonRegularLogIsUnreadableWithoutBlocking() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("core-logs-\(UUID())", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.caddyLogsDirectoryURL, withIntermediateDirectories: true)
        let log = layout.caddyLogsDirectoryURL.appendingPathComponent("caddy.log")
        XCTAssertEqual(mkfifo(log.path, 0o600), 0)
        let catalog = CoreLogCatalog(layout: layout)
        XCTAssertEqual(catalog.list().first { $0.id == "caddy" }?.status, .unreadable)
        XCTAssertThrowsError(try catalog.tail(id: "caddy", lines: 1)) {
            XCTAssertEqual($0 as? CoreLogError, .unreadable("caddy"))
        }
        try FileManager.default.removeItem(at: root)
    }

    func testPHPLogIDsComeOnlyFromSafeInstalledVersionIdentifiers() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("core-logs-\(UUID().uuidString)", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.phpLogsDirectoryURL, withIntermediateDirectories: true)
        try Data("php-fpm\n".utf8).write(to: layout.phpLogsDirectoryURL.appendingPathComponent("8.4.23.log"))
        let catalog = CoreLogCatalog(layout: layout, phpVersions: ["8.4.23", "../../external"])
        let logs = catalog.list()
        XCTAssertTrue(logs.contains { $0.id == "php-8.4.23" })
        XCTAssertFalse(logs.contains { $0.id == "php-../../external" })
        XCTAssertEqual(try catalog.tail(id: "php-8.4.23", lines: 1).text, "php-fpm")
        try FileManager.default.removeItem(at: root)
    }

    func testPostgreSQLAndValkeyCatalogUsesNamedInstanceLogs() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("core-logs-\(UUID().uuidString)", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.postgresqlInstancesDirectoryURL.appendingPathComponent("appdb", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: layout.valkeyInstancesDirectoryURL.appendingPathComponent("cache", isDirectory: true), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: layout.postgresqlLogsDirectoryURL, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: layout.valkeyLogsDirectoryURL, withIntermediateDirectories: true)
        try Data("postgres ready\n".utf8).write(to: layout.postgresqlLogsDirectoryURL.appendingPathComponent("appdb.log"))
        try Data("valkey ready\n".utf8).write(to: layout.valkeyLogsDirectoryURL.appendingPathComponent("cache.log"))
        let catalog = CoreLogCatalog(layout: layout)
        XCTAssertEqual(try catalog.tail(id: "postgresql-appdb", lines: 5).text, "postgres ready")
        XCTAssertEqual(try catalog.tail(id: "valkey-cache", lines: 5).text, "valkey ready")
        try FileManager.default.removeItem(at: root)
    }

    func testLaravelSourcesAreProjectBoundAndTailedWithinBounds() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("core-project-logs-\(UUID().uuidString)", isDirectory: true)
        let logs = root.appendingPathComponent("storage/logs", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root.appendingPathComponent("support", isDirectory: true))
        try FileManager.default.createDirectory(at: logs, withIntermediateDirectories: true)
        try Data("[2026-10-31 10:20:30] local.ERROR: failure\n#0 /project/app.php(12): run()\n".utf8).write(to: logs.appendingPathComponent("laravel.log"))
        let catalog = CoreLogCatalog(layout: layout)
        let sources = try catalog.projectSources(projectPath: root.path, projectName: "Shop", laravel: true)
        XCTAssertEqual(sources.count, 1)
        XCTAssertEqual(sources[0].relativePath, "storage/logs/laravel.log")
        XCTAssertEqual(try catalog.projectTail(projectPath: root.path, relativePath: "storage/logs/laravel.log", lines: 10).text, "[2026-10-31 10:20:30] local.ERROR: failure\n#0 /project/app.php(12): run()")
        XCTAssertThrowsError(try catalog.projectTail(projectPath: root.path, relativePath: "../outside.log", lines: 10)) { XCTAssertEqual($0 as? CoreLogError, .unsafePath("../outside.log")) }
        XCTAssertTrue(try catalog.projectSources(projectPath: root.path, projectName: "Shop", laravel: false).isEmpty)
        try FileManager.default.removeItem(at: root)
    }

    func testFollowReadsOnlyNewBytesAndResetsWhenFileShrinks() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("core-follow-logs-\(UUID().uuidString)", isDirectory: true)
        let layout = VaelenFilesystemLayout(rootURL: root)
        try FileManager.default.createDirectory(at: layout.caddyLogsDirectoryURL, withIntermediateDirectories: true)
        let file = layout.caddyLogsDirectoryURL.appendingPathComponent("caddy.log")
        let prefix = String(repeating: "a", count: 300)
        try Data("\(prefix)\n".utf8).write(to: file)
        let catalog = CoreLogCatalog(layout: layout)
        let initial = try catalog.tail(id: "caddy", lines: 50)
        XCTAssertEqual(initial.text, prefix)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("second\n".utf8))
        try handle.close()
        let appended = try catalog.follow(id: "caddy", lines: 50, cursor: initial.cursor)
        XCTAssertEqual(appended.text, "second\n")
        XCTAssertFalse(appended.reset)
        XCTAssertEqual(try catalog.follow(id: "caddy", lines: 50, cursor: appended.cursor).text, "")

        try Data("new file\n".utf8).write(to: file)
        let rotated = try catalog.follow(id: "caddy", lines: 50, cursor: appended.cursor)
        XCTAssertTrue(rotated.reset)
        XCTAssertEqual(rotated.text, "new file")
        try FileManager.default.removeItem(at: root)
    }
}
