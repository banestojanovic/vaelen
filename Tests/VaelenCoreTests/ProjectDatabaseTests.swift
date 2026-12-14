import XCTest
@testable import VaelenCore

final class ProjectDatabaseTests: XCTestCase {
    func testDatabaseClientPolicyPrefersTablePlusAndRestrictsSequelAceToMySQL() {
        XCTAssertEqual(ProjectDatabaseClientPolicy.preferredClient(for: .mysql, installed: [.tablePlus, .sequelAce]), .tablePlus)
        XCTAssertEqual(ProjectDatabaseClientPolicy.preferredClient(for: .mysql, installed: [.sequelAce]), .sequelAce)
        XCTAssertNil(ProjectDatabaseClientPolicy.preferredClient(for: .postgresql, installed: [.sequelAce]))
        XCTAssertEqual(ProjectDatabaseClientPolicy.unavailableReason(for: .postgresql, installed: [.sequelAce]), "Install TablePlus to open PostgreSQL connections.")
        XCTAssertEqual(ProjectDatabaseClientPolicy.unavailableReason(for: .mysql, installed: []), "Install TablePlus or Sequel Ace to open MySQL connections.")
    }

    func testInspectParsesLocalMySQLConnectionWithoutReturningASecretInSnapshot() throws {
        let fixture = try Fixture(contents: "DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=vaelen_test\nDB_USERNAME=root\nDB_PASSWORD=\"secret value\"\n")
        defer { fixture.remove() }

        let result = try ProjectDatabaseEnvironmentFile().inspect(projectRoot: fixture.root)

        XCTAssertEqual(result.driver, .mysql)
        XCTAssertEqual(result.host, "127.0.0.1")
        XCTAssertEqual(result.port, 3306)
        XCTAssertEqual(result.database, "vaelen_test")
        XCTAssertEqual(result.username, "root")
        XCTAssertTrue(result.passwordConfigured)
        XCTAssertTrue(try XCTUnwrap(ProjectDatabaseEnvironmentFile().connectionURL(projectRoot: fixture.root)).contains("secret%20value"))
        XCTAssertNil(result.unavailableReason)
    }

    func testInspectRecognizesPostgreSQLAliasesAndExplainsRemoteTargets() throws {
        let fixture = try Fixture(contents: "DB_CONNECTION=pgsql\nDB_HOST=db.example.test\nDB_PORT=5432\nDB_DATABASE=vaelen_test\n")
        defer { fixture.remove() }

        let result = try ProjectDatabaseEnvironmentFile().inspect(projectRoot: fixture.root)

        XCTAssertEqual(result.driver, .postgresql)
        XCTAssertEqual(result.unavailableReason, "Vaelen-managed databases are available through 127.0.0.1.")
    }

    func testInspectRecognizesSQLiteWithLaravelDefaultPath() throws {
        let fixture = try Fixture(contents: "DB_CONNECTION=sqlite\n")
        defer { fixture.remove() }

        let file = ProjectDatabaseEnvironmentFile()
        let result = try file.inspect(projectRoot: fixture.root)

        XCTAssertEqual(result.driver, .sqlite)
        XCTAssertEqual(result.database, "database/database.sqlite")
        XCTAssertNil(result.host)
        XCTAssertNil(result.port)
        XCTAssertNil(result.username)
        XCTAssertNil(result.unavailableReason)
        XCTAssertNil(try file.connectionURL(projectRoot: fixture.root))
    }

    func testInspectRecognizesSQLiteExplicitPathAndRejectsInterpolation() throws {
        let fixture = try Fixture(contents: "DB_CONNECTION=sqlite\nDB_DATABASE=database/custom.sqlite\n")
        defer { fixture.remove() }
        let file = ProjectDatabaseEnvironmentFile()

        XCTAssertEqual(try file.inspect(projectRoot: fixture.root).database, "database/custom.sqlite")
        XCTAssertNil(try file.inspect(projectRoot: fixture.root).unavailableReason)

        try Data("DB_CONNECTION=sqlite\nDB_DATABASE=${DB_DATABASE:-database/database.sqlite}\n".utf8).write(to: fixture.env)
        XCTAssertEqual(try file.inspect(projectRoot: fixture.root).unavailableReason, "DB_DATABASE uses environment interpolation that Vaelen cannot resolve.")
    }

    func testSQLiteClientPolicyUsesTablePlus() {
        XCTAssertEqual(ProjectDatabaseClientPolicy.preferredClient(for: .sqlite, installed: [.tablePlus]), .tablePlus)
        XCTAssertNil(ProjectDatabaseClientPolicy.preferredClient(for: .sqlite, installed: [.sequelAce]))
        XCTAssertEqual(ProjectDatabaseClientPolicy.unavailableReason(for: .sqlite, installed: []), "Install TablePlus to open SQLite files.")
    }

    func testInspectParsesEscapedCredentialsAndRejectsIPv6EndpointMismatch() throws {
        let fixture = try Fixture(contents: "DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=app\nDB_USERNAME=local\nDB_PASSWORD=\"pa\\\"ss\\\\word\"\n")
        defer { fixture.remove() }
        let file = ProjectDatabaseEnvironmentFile()
        let environment = try file.inspect(projectRoot: fixture.root)
        XCTAssertNil(environment.unavailableReason)
        XCTAssertEqual(try file.connectionURL(projectRoot: fixture.root), "mysql://local:pa%22ss%5Cword@127.0.0.1:3306/app")

        try Data("DB_CONNECTION=mysql\nDB_HOST=::1\nDB_PORT=3306\nDB_DATABASE=app\n".utf8).write(to: fixture.env)
        XCTAssertEqual(try file.inspect(projectRoot: fixture.root).unavailableReason, "Vaelen-managed databases are available through 127.0.0.1.")
    }

    func testUpdatePreservesOrderCommentsLineEndingsAndPermissions() throws {
        let contents = "APP_NAME=Demo\r\n# database\r\nDB_DATABASE = old # keep this note\r\nLAST=value"
        let fixture = try Fixture(contents: contents)
        defer { fixture.remove() }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fixture.env.path)
        let revision = try XCTUnwrap(ProjectDatabaseEnvironmentFile().inspect(projectRoot: fixture.root).revision)

        _ = try ProjectDatabaseEnvironmentFile().updateDatabase(projectRoot: fixture.root, database: "next_database", expectedRevision: revision)

        XCTAssertEqual(try String(contentsOf: fixture.env, encoding: .utf8), "APP_NAME=Demo\r\n# database\r\nDB_DATABASE = next_database # keep this note\r\nLAST=value")
        let permissions = try FileManager.default.attributesOfItem(atPath: fixture.env.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
    }

    func testUpdateAppendsMissingDatabaseKeyAndRejectsStaleRevision() throws {
        let fixture = try Fixture(contents: "APP_NAME=Demo")
        defer { fixture.remove() }
        let file = ProjectDatabaseEnvironmentFile()
        let revision = try XCTUnwrap(file.inspect(projectRoot: fixture.root).revision)
        try Data("APP_NAME=Changed\n".utf8).write(to: fixture.env)

        XCTAssertThrowsError(try file.updateDatabase(projectRoot: fixture.root, database: "next_database", expectedRevision: revision)) {
            XCTAssertEqual($0 as? ProjectDatabaseEnvironmentError, .changedSinceInspection)
        }
        let currentRevision = try XCTUnwrap(file.inspect(projectRoot: fixture.root).revision)
        _ = try file.updateDatabase(projectRoot: fixture.root, database: "next_database", expectedRevision: currentRevision)

        XCTAssertEqual(try String(contentsOf: fixture.env, encoding: .utf8), "APP_NAME=Changed\nDB_DATABASE=next_database")
    }

    func testUpdatePreservesUncoordinatedEditorSaveDuringReplacementPreparation() throws {
        let fixture = try Fixture(contents: "DB_DATABASE=original\n")
        defer { fixture.remove() }
        let envFile = fixture.env
        let file = ProjectDatabaseEnvironmentFile { coordinatedFile in
            try Data("DB_DATABASE=editor_save\n".utf8).write(to: coordinatedFile)
        }
        let revision = try XCTUnwrap(ProjectDatabaseEnvironmentFile().inspect(projectRoot: fixture.root).revision)

        XCTAssertThrowsError(try file.updateDatabase(projectRoot: fixture.root, database: "selected", expectedRevision: revision)) {
            XCTAssertEqual($0 as? ProjectDatabaseEnvironmentError, .changedSinceInspection)
        }
        XCTAssertEqual(try String(contentsOf: envFile, encoding: .utf8), "DB_DATABASE=editor_save\n")
    }

    func testUpdateAllowsDriverSpecificDatabaseNameLengths() throws {
        let mysql = try Fixture(contents: "DB_CONNECTION=mysql\nDB_DATABASE=old\n")
        defer { mysql.remove() }
        let file = ProjectDatabaseEnvironmentFile()
        let mysqlRevision = try XCTUnwrap(file.inspect(projectRoot: mysql.root).revision)
        _ = try file.updateDatabase(projectRoot: mysql.root, database: String(repeating: "m", count: 64), expectedRevision: mysqlRevision)

        let postgresql = try Fixture(contents: "DB_CONNECTION=pgsql\nDB_DATABASE=old\n")
        defer { postgresql.remove() }
        let postgresqlRevision = try XCTUnwrap(file.inspect(projectRoot: postgresql.root).revision)
        XCTAssertThrowsError(try file.updateDatabase(projectRoot: postgresql.root, database: String(repeating: "p", count: 64), expectedRevision: postgresqlRevision)) {
            XCTAssertEqual($0 as? ProjectDatabaseEnvironmentError, .invalidDatabaseName)
        }
    }

    func testUpdateRejectsDuplicateKeysInvalidNamesAndSymlinks() throws {
        let duplicate = try Fixture(contents: "DB_DATABASE=one\nDB_DATABASE=two\n")
        defer { duplicate.remove() }
        let file = ProjectDatabaseEnvironmentFile()
        let duplicateRevision = try XCTUnwrap(file.inspect(projectRoot: duplicate.root).revision)
        XCTAssertThrowsError(try file.updateDatabase(projectRoot: duplicate.root, database: "next", expectedRevision: duplicateRevision)) {
            XCTAssertEqual($0 as? ProjectDatabaseEnvironmentError, .duplicateDatabaseKey)
        }
        XCTAssertThrowsError(try file.updateDatabase(projectRoot: duplicate.root, database: "bad/name", expectedRevision: duplicateRevision)) {
            XCTAssertEqual($0 as? ProjectDatabaseEnvironmentError, .invalidDatabaseName)
        }

        let linked = try Fixture(contents: "")
        defer { linked.remove() }
        try FileManager.default.removeItem(at: linked.env)
        let external = linked.root.deletingLastPathComponent().appendingPathComponent("external-env-\(UUID().uuidString)")
        try Data("DB_DATABASE=outside\n".utf8).write(to: external)
        defer { try? FileManager.default.removeItem(at: external) }
        try FileManager.default.createSymbolicLink(at: linked.env, withDestinationURL: external)
        XCTAssertThrowsError(try file.inspect(projectRoot: linked.root))
    }

    private struct Fixture {
        let root: URL
        let env: URL

        init(contents: String) throws {
            root = FileManager.default.temporaryDirectory.appendingPathComponent("project-database-env-\(UUID().uuidString)", isDirectory: true)
            env = root.appendingPathComponent(".env")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            try Data(contents.utf8).write(to: env)
        }

        func remove() { try? FileManager.default.removeItem(at: root) }
    }
}
