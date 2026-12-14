import XCTest
@testable import VaelenCore

final class LaravelEnvironmentTests: XCTestCase {
    func testMergedReplacesExistingKeysAndAppendsMissing() {
        let contents = "# comment\nAPP_NAME=Laravel\nSERVER_PORT=8000\nDATABASE_URL=postgres://a/b\n"
        let merged = LaravelEnvironmentEditor.merged(contents: contents, updates: [("SERVER_HOST", "127.0.0.1"), ("SERVER_PORT", "55123"), ("APP_URL", "https://app.test")])
        XCTAssertEqual(merged, "# comment\nAPP_NAME=Laravel\nSERVER_PORT=55123\nDATABASE_URL=postgres://a/b\nSERVER_HOST=127.0.0.1\nAPP_URL=https://app.test\n")
    }

    func testMergedPreservesMissingTrailingNewline() {
        let merged = LaravelEnvironmentEditor.merged(contents: "A=1", updates: [("B", "two words")])
        XCTAssertEqual(merged, "A=1\nB=\"two words\"")
    }

    func testMergedIgnoresCommentedKeys() {
        let merged = LaravelEnvironmentEditor.merged(contents: "#SERVER_PORT=1\n", updates: [("SERVER_PORT", "2")])
        XCTAssertEqual(merged, "#SERVER_PORT=1\nSERVER_PORT=2\n")
    }

    func testParseExistingReadsQuotedAndUnquoted() {
        let values = LaravelEnvironmentEditor.parseExisting(contents: "A=plain\nB=\"quoted value\"\n# C=ignored\nD=\n")
        XCTAssertEqual(values["A"], "plain")
        XCTAssertEqual(values["B"], "quoted value")
        XCTAssertNil(values["C"])
        XCTAssertEqual(values["D"], "")
    }

    func testServerUpdates() {
        let updates = LaravelEnvironmentEditor.serverUpdates(hostname: "app.test", port: 55123)
        XCTAssertEqual(updates.map { "\($0.key)=\($0.value)" }, ["SERVER_HOST=127.0.0.1", "SERVER_PORT=55123", "APP_URL=https://app.test"])
    }

    func testDatabaseNameSlugs() {
        XCTAssertEqual(LaravelEnvironmentEditor.databaseName(forProjectName: "My App!"), "my_app")
        XCTAssertEqual(LaravelEnvironmentEditor.databaseName(forProjectName: "123abc"), "app_123abc")
        XCTAssertEqual(LaravelEnvironmentEditor.databaseName(forProjectName: "---"), "laravel")
        XCTAssertEqual(LaravelEnvironmentEditor.databaseName(forProjectName: "laravelrustprobe"), "laravelrustprobe")
    }

    func testURLBuilders() {
        XCTAssertEqual(LaravelEnvironmentEditor.postgresURL(port: 65520, database: "my_app"), "postgres://\(ProcessInfo.processInfo.userName)@127.0.0.1:65520/my_app")
        XCTAssertEqual(LaravelEnvironmentEditor.mysqlURL(port: 3306, database: "my_app"), "mysql://root@127.0.0.1:3306/my_app")
        XCTAssertEqual(LaravelEnvironmentEditor.redisURL(port: 6379), "redis://127.0.0.1:6379")
        XCTAssertEqual(LaravelEnvironmentEditor.sqliteURL(absolutePath: "/tmp/app/database/database.sqlite"), "sqlite:///tmp/app/database/database.sqlite")
    }

    func testCommandListParse() {
        let text = """
        Laravel for Go

        Usage: app [OPTIONS] <COMMAND>

        Options:
          -q, --quiet           Show errors only
          -h, --help            Print help

        Commands:
          help                  Display help for a command
          migrate               Run the pending migrations
          serve                 Serve the application

         queue
          queue:work            Process jobs on the queue

         reverb
          reverb:start          Start the Reverb server

         route
          route:list            List registered routes
        """
        XCTAssertEqual(LaravelCommandList.parse(text), ["migrate", "serve", "queue:work", "reverb:start", "route:list"])
    }

    func testLaravelCLIPureHelpers() {
        XCTAssertEqual(LaravelCLIManager.sha256(fromSidecar: "b2acde98e9f6964cdc17ce6e8cfefe694418f7fd5afcb457431924f5610a799a *laravel-cli-aarch64-apple-darwin.tar.xz\n"), "b2acde98e9f6964cdc17ce6e8cfefe694418f7fd5afcb457431924f5610a799a")
        XCTAssertNil(LaravelCLIManager.sha256(fromSidecar: "not-a-checksum\n"))
        XCTAssertEqual(LaravelCLIManager.version(fromVersionOutput: "Laravel CLI 0.2.7\n"), "0.2.7")
        XCTAssertNil(LaravelCLIManager.version(fromVersionOutput: "hello"))
        XCTAssertTrue(LaravelCLIManager.assetName().hasSuffix("-apple-darwin.tar.xz"))
    }
}
